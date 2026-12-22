# One test case: start a private Strata server on port 8097 with extra engine flags, run a benchmark suite, stop it.
#   .\run_case.ps1 -RunConfig <cfg.json> -Name base -Suite lookup
#   .\run_case.ps1 -RunConfig <cfg.json> -Name chain3 -Suite lookup -Extra "--lookup-chain;3"
#   .\run_case.ps1 -RunConfig <cfg.json> -Name s6m3 -Suite lookup -Spec 6 -Extra "--mtp-max-t;3"
#   .\run_case.ps1 -RunConfig <cfg.json> -Name pot -Suite stockpot -SavePot              (3 chats, then save the session)
#   .\run_case.ps1 -RunConfig <cfg.json> -Name pot_cold -Suite stockpot -Phase cold -RestorePot
# -RunConfig: a run config (e.g. the <name>.launcher.json that ..\launcher\Start-Strata.ps1 -DryRun writes).
# -Exe: another strata.exe than the one in the run config.  Extra engine arguments are separated by ';'.
param([Parameter(Mandatory)][string]$RunConfig, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Suite,
      [string]$Extra = "", [string]$Phase = "warm", [switch]$SavePot, [switch]$RestorePot, [int]$Port = 8097, [int]$Spec = 0,
      [string]$Exe = "", [string]$Python = "")
$ErrorActionPreference = "Stop"
$H = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = (Resolve-Path (Join-Path $H "..\..\..\..\..")).Path
if (-not $Python) { $Python = Join-Path $Repo ".venv\Scripts\python.exe" }
$Out = Join-Path $H "out"
New-Item -ItemType Directory -Force $Out, (Join-Path $H "pots") | Out-Null

$j = Get-Content $RunConfig -Raw | ConvertFrom-Json
$j.port = $Port
$j | Add-Member -NotePropertyName host -NotePropertyValue "127.0.0.1" -Force   # test server: this PC only, whatever the run config says
if ($Spec -gt 0) { $j.qwen4_mtp_spec = $Spec }
if ($Exe) { $j.exe = $Exe }
$j.log = Join-Path $Out "engine-$Name.log"
$args2 = @($j.args)
if ($Extra) { $args2 += $Extra.Split(";") }
$j.args = $args2
$j | Add-Member -NotePropertyName slot_save_path -NotePropertyValue (Join-Path $H "pots") -Force
$cfg = Join-Path $Out "cfg-$Name.json"
[IO.File]::WriteAllText($cfg, ($j | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))

function Post($url, $body) {
    $r = Invoke-WebRequest $url -Method Post -Body $body -ContentType "application/json" -UseBasicParsing -TimeoutSec 600
    return $r.Content
}

$t0 = Get-Date
$p = Start-Process $Python -ArgumentList @((Join-Path $Repo "terminal\serve\server.py"), "--engine", "strata", "--config", $cfg, "--port", $Port) `
     -WorkingDirectory (Join-Path $Repo "terminal") -RedirectStandardOutput (Join-Path $Out "server-$Name.out") `
     -RedirectStandardError (Join-Path $Out "server-$Name.err") -PassThru -WindowStyle Hidden
"[$Name] server pid $($p.Id)"
try {
    $ok = $false
    for ($i = 0; $i -lt 160; $i++) {
        Start-Sleep 5
        if ($p.HasExited) { break }
        try { $hr = Invoke-WebRequest "http://127.0.0.1:$Port/health" -UseBasicParsing -TimeoutSec 3
              if ($hr.Content -match '"loaded": true') { $ok = $true; break } } catch {}
    }
    if (-not $ok) { "[$Name] NOT LOADED"; Get-Content (Join-Path $Out "server-$Name.out") -Tail 15; exit 3 }
    "[$Name] loaded in $([int]((Get-Date) - $t0).TotalSeconds) s"
    if ($RestorePot) {
        $t1 = Get-Date
        "[$Name] restore: " + (Post "http://127.0.0.1:$Port/slots/0?action=restore" '{"filename":"stockpot.bin"}')
        "[$Name] restore took $([math]::Round(((Get-Date) - $t1).TotalSeconds, 1)) s"
    }
    & $Python (Join-Path $H "bench_helpers.py") --port $Port --label $Name --suite $Suite --phase $Phase
    if ($SavePot) {
        "[$Name] save: " + (Post "http://127.0.0.1:$Port/slots/0?action=save" '{"filename":"stockpot.bin"}')
    }
} finally {
    $kids = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" -ErrorAction SilentlyContinue
    foreach ($k in $kids) { Stop-Process -Id $k.ProcessId -Force -ErrorAction SilentlyContinue }
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep 3
    "[$Name] stopped"
}
