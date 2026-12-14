# Start-Strata.ps1 - builds the engine config from settings.ini and starts the Strata server (and optionally the app).
# Run it through Start-Strata.bat. Close the window to stop the model.
# -DryRun: only build and write the config, start nothing.
param([switch]$DryRun)
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = (Resolve-Path (Join-Path $Here "..\..\..\..\..")).Path      # engine\sycl\windows\arc140t\launcher -> repository root
$Ini  = Join-Path $Here "settings.ini"
$App  = "$env:LOCALAPPDATA\Programs\Strata\strata-desktop.exe"

function Fail($msg) { Write-Host ""; Write-Host "PROBLEM: $msg" -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }

# ---- read settings.ini (name = value; ; starts a comment) ----
$cfg = @{}
foreach ($line in Get-Content $Ini) {
    $l = ($line -replace ';.*$', '').Trim()
    if ($l -eq '' -or $l.StartsWith('[')) { continue }
    $kv = $l -split '=', 2
    if ($kv.Count -eq 2) { $cfg[$kv[0].Trim().ToLower()] = $kv[1].Trim() }
}
function Get-Opt($name, $default) { if ($cfg.ContainsKey($name) -and $cfg[$name] -ne '') { return $cfg[$name] } return $default }
function On($name, $default) { return (Get-Opt $name $default) -match '^(on|yes|true|1)$' }

# ---- paths ----
$Tpl = Get-Opt 'run_config' ''
if (-not $Tpl -or -not (Test-Path $Tpl)) { Fail "run_config in settings.ini must point to the run config igpu_qwen4.py wrote (got '$Tpl')" }
$Tpl = (Resolve-Path $Tpl).Path
$Out = [IO.Path]::ChangeExtension($Tpl, ".launcher.json")
$exe = Get-Opt 'engine_exe' (Join-Path $Repo "engine\build-sycl-win\strata.exe")
if (-not (Test-Path $exe)) { Fail "the engine is missing: $exe (set engine_exe in settings.ini)" }
$py = Get-Opt 'python' (Join-Path $Repo ".venv\Scripts\python.exe")
if (-not (Test-Path $py)) { Fail "Python is missing: $py (set python in settings.ini)" }

$port = [int](Get-Opt 'port' '8095')
$reserve = Get-Opt 'windows_reserve_gb' '1'
if ($reserve -notmatch '^\d+$') { Fail "windows_reserve_gb must be a whole number (got $reserve)" }

# ---- check values the engine would refuse, with a clear message ----
$kvOk = @('fp16', 'int8', 'q4_0', 'k8v4')
$kvSet = (Get-Opt 'kv' 'int8').ToLower()
if ($kvOk -notcontains $kvSet) { Fail "kv = $kvSet is not valid. Use one of: $($kvOk -join ', ')" }
$ctxSet = Get-Opt 'context' '32768'
if ($ctxSet -notmatch '^\d+$' -or [int]$ctxSet -lt 2048 -or [int]$ctxSet -gt 131072) { Fail "context = $ctxSet must be a whole number from 2048 to 131072" }
foreach ($n in 'spec', 'top_k', 'prefill_chunk') { if ((Get-Opt $n '1') -notmatch '^\d+$') { Fail "$n must be a whole number" } }
$thinkOk = @('none', 'off', 'low', 'high', 'xhigh')
if ($thinkOk -notcontains (Get-Opt 'thinking' 'none').ToLower()) { Fail "thinking must be one of: $($thinkOk -join ', ')" }

$j = Get-Content $Tpl -Raw | ConvertFrom-Json
$j.exe  = $exe
$j.port = $port

# ---- network: this PC only, unless an API key protects the server ----
$apiKey = if ($j.api_key) { [string]$j.api_key } elseif ($env:STRATA_API_KEY) { $env:STRATA_API_KEY } else { '' }
$hostSet = if ($j.host) { [string]$j.host } else { '127.0.0.1' }
if ($hostSet -notin @('127.0.0.1', 'localhost', '::1') -and -not $apiKey) {
    Fail "the run config sets host = $hostSet (reachable from other devices) but no api_key. Set an api_key in the run config, or host = 127.0.0.1."
}

# ---- arguments ----
$a = [System.Collections.ArrayList]@($j.args)
function Set-Arg($name, $value) {
    $i = $a.IndexOf($name)
    if ($i -ge 0) { $a[$i + 1] = $value } else { [void]$a.Add($name); [void]$a.Add($value) }
}
function Remove-Arg($name) { $i = $a.IndexOf($name); if ($i -ge 0) { $a.RemoveRange($i, 2) } }
Set-Arg '--max-context' $ctxSet
Set-Arg '--kv' $kvSet
Set-Arg '--prefill' (Get-Opt 'prefill_chunk' '512')
$lists = @{ en = Join-Path $Repo "terminal\data\draft_vocab_en.bin"; cjk = Join-Path $Repo "terminal\data\draft_vocab.bin" }
$wl = (Get-Opt 'word_list' 'en').ToLower()
Remove-Arg '--mtp-draft-vocab'
if ($lists.ContainsKey($wl)) { Set-Arg '--mtp-draft-vocab' $lists[$wl] }
elseif ($wl -ne 'full') { Fail "word_list = $wl is not one of: en, cjk, full" }

# ---- memory: the processed system prompt saved to disk and loaded back at start ----
$Pots = Join-Path (Split-Path -Parent $Tpl) "pots"
$pot = On 'stock_pot' 'off'
Remove-Arg '--conversation-cache-min-free-mib'
if ($pot) {
    New-Item -ItemType Directory -Force $Pots | Out-Null
    # the saved session holds the text of a conversation: make the folder readable by this Windows account (and SYSTEM) only
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    & icacls $Pots /inheritance:r /grant:r "*${me}:(OI)(CI)F" "*S-1-5-18:(OI)(CI)F" | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "could not limit access to $Pots to your account (icacls exit $LASTEXITCODE); set stock_pot = off or fix the folder's permissions" }
    $j | Add-Member -NotePropertyName slot_save_path -NotePropertyValue $Pots -Force
    Set-Arg '--conversation-cache-min-free-mib' ([string]([int]$reserve * 1024))   # the engine's own floor is 2560 MiB
} else {
    $j.PSObject.Properties.Remove('slot_save_path')
}
$j.args = @($a)

# ---- MTP, thinking, sampling ----
# igpu_qwen4.py --mtp on puts the draft layer into the engine arguments (--mtp <folder>); the server wants it as qwen4_mtp instead
$mi = $a.IndexOf('--mtp')
if ($mi -ge 0) {
    if (-not $j.qwen4_mtp) { $j | Add-Member -NotePropertyName qwen4_mtp -NotePropertyValue $a[$mi + 1] -Force }
    $a.RemoveRange($mi, 2)
    Remove-Arg '--spec'; Remove-Arg '--spec-min-p'      # the server adds both with the draft layer (qwen4_mtp_spec, default cutoff 0.5)
    $j.args = @($a)
}
if (On 'mtp' 'on') {
    if (-not $j.qwen4_mtp) { Fail "mtp = on, but the run config has no draft layer. Run igpu_qwen4.py again with --mtp on, or set mtp = off." }
    $j | Add-Member -NotePropertyName qwen4_mtp_mode -NotePropertyValue "on" -Force
    $j | Add-Member -NotePropertyName qwen4_mtp_spec -NotePropertyValue ([int](Get-Opt 'spec' '3')) -Force
} else {
    foreach ($k in 'qwen4_mtp', 'qwen4_mtp_mode', 'qwen4_mtp_spec') { $j.PSObject.Properties.Remove($k) }
}
$j | Add-Member -NotePropertyName reasoning_effort -NotePropertyValue (Get-Opt 'thinking' 'none') -Force
if (-not $j.sampling) { $j | Add-Member -NotePropertyName sampling -NotePropertyValue ([pscustomobject]@{}) -Force }
$j.sampling | Add-Member -NotePropertyName temperature        -NotePropertyValue ([double](Get-Opt 'temperature' '0.3')) -Force
$j.sampling | Add-Member -NotePropertyName top_p              -NotePropertyValue ([double](Get-Opt 'top_p' '0.95')) -Force
$j.sampling | Add-Member -NotePropertyName top_k              -NotePropertyValue ([int](Get-Opt 'top_k' '40')) -Force
$j.sampling | Add-Member -NotePropertyName repetition_penalty -NotePropertyValue ([double](Get-Opt 'repetition_penalty' '1.05')) -Force
if (-not $j.env) { $j | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{}) -Force }

# ---- environment switches ----
$env_ = $j.env
function Set-Env($name, $value) { $env_ | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
function Drop-Env($name) { $env_.PSObject.Properties.Remove($name) }
Set-Env 'STRATA_UMA_HEADROOM_GIB' $reserve
$speed = @{
    ple_prelaunch    = @('STRATA_EXP_PLE_PRELAUNCH')
    host_cached_data = @('STRATA_EXP_HOST_CACHED_DATA')
    cache_vmm        = @('STRATA_EXP_CACHE_VMM')
    kernel_combo     = @('STRATA_IQ3XXS_GU_ROW_REUSE', 'STRATA_EXPERT_ROW_E3', 'STRATA_GR_LO_REUSE', 'STRATA_GR_CACHED_NORM',
                         'STRATA_RESIDENT_PLAN_COMPACT', 'STRATA_Q6_SHAPE_GRF', 'STRATA_MMVQ_SHAPE_RPW', 'STRATA_QSA_SCORES_TRANSPOSED')
}
$defaults = @{ ple_prelaunch = 'on'; host_cached_data = 'on'; kernel_combo = 'on'; cache_vmm = 'off' }
foreach ($k in $speed.Keys) {
    foreach ($e in $speed[$k]) { if (On $k $defaults[$k]) { Set-Env $e '1' } else { Drop-Env $e } }
}
Set-Env 'STRATA_EXP_ROOT_SYSTEM' $(if (On 'reuse_system_prompt' 'on') { '1' } else { '0' })
Set-Env 'STRATA_EXP_SESSION_ROOT' $(if ($pot) { '1' } else { '0' })

# ---- write the config ----
[IO.File]::WriteAllText($Out, ($j | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
if ($DryRun) { Write-Host "Dry run: config written to $Out"; exit 0 }

# ---- checks before starting ----
if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
    Fail "port $port is already in use - close the other server first (or change port in settings.ini)."
}
$freeGB = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 1)
Write-Host ""
Write-Host "Strata (Arc 140T)  port=$port  context=$ctxSet  kv=$kvSet  MTP=$(Get-Opt 'mtp' 'on') spec=$(Get-Opt 'spec' '3') words=$wl" -ForegroundColor Cyan
Write-Host "Windows reserve $reserve GB, $freeGB GB of RAM free now (the UD-IQ3_XXS model needs about 17 GB + the reserve)." -ForegroundColor Cyan
if ($freeGB -lt (17 + [int]$reserve)) {
    Write-Host "WARNING: that may be too little free RAM - close large applications if the engine refuses to start." -ForegroundColor Yellow
}

# ---- once the model is loaded (background): load the saved system prompt, open the app, save one after the first long chat ----
$openApp = (On 'open_app' 'no') -and (Test-Path $App)
if ($openApp -or $pot) {
    Start-Job -ArgumentList $port, $App, $openApp, $pot, $Pots, $apiKey -ScriptBlock {
        param($port, $App, $openApp, $pot, $Pots, $apiKey)
        $base = "http://127.0.0.1:$port"
        $hdr = @{}; if ($apiKey) { $hdr['Authorization'] = "Bearer $apiKey" }   # the server asks for the key on /slots and every POST
        $file = Join-Path $Pots "stockpot.bin"
        $log = Join-Path $Pots "stockpot.log"
        function Note($m) { Add-Content $log ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) }
        function Slot($action) {
            try { $r = Invoke-WebRequest "$base/slots/0?action=$action" -Method Post -Body '{"filename":"stockpot.bin"}' `
                       -ContentType 'application/json' -Headers $hdr -UseBasicParsing -TimeoutSec 600
                  return @($true, $r.Content) }
            catch { $m = $_.ErrorDetails.Message; if (-not $m) { $m = $_.Exception.Message }; return @($false, $m) }
        }
        $loaded = $false
        for ($i = 0; $i -lt 240 -and -not $loaded; $i++) {
            Start-Sleep 5
            try { $loaded = (Invoke-WebRequest "$base/health" -UseBasicParsing -TimeoutSec 3).Content -match '"loaded": true' } catch {}
        }
        if (-not $loaded) { return }
        $have = $false
        if ($pot -and (Test-Path $file)) {
            $r = Slot 'restore'
            if ($r[0]) { $have = $true; Note "loaded: $($r[1])" }
            elseif ($r[1] -match 'RAM|memory') { $have = $true; Note "kept, not loaded (not enough free RAM): $($r[1])" }
            elseif ($r[1] -match 'fingerprint|another model|version|header|not a Strata session') {
                Move-Item $file "$file.old" -Force; Note "did not match this engine or these settings, moved to stockpot.bin.old: $($r[1])" }
            else { Note "not loaded, file kept: $($r[1])"; return }
        }
        if ($openApp) { Start-Process $App }
        if (-not $pot -or $have) { return }
        while ($true) {   # no saved prompt yet: save one after the first finished request with a prompt of 2048+ tokens
            Start-Sleep 15
            try { $s = (Invoke-WebRequest "$base/slots" -Headers $hdr -UseBasicParsing -TimeoutSec 5).Content | ConvertFrom-Json } catch { return }
            if ($s -and -not $s[0].is_processing -and $s[0].n_prompt_tokens -ge 2048) {
                Start-Sleep 5
                $r = Slot 'save'
                Note ("saved: " + $r[1])
                return
            }
        }
    } | Out-Null
    if ($openApp) { Write-Host "The Strata app opens once the model is loaded." -ForegroundColor Cyan }
    if ($pot) { Write-Host "Saved system prompt: $Pots (log: stockpot.log)" -ForegroundColor Cyan }
}
Write-Host "Browser chat: http://127.0.0.1:$port/   Close this window to stop the model." -ForegroundColor Cyan
Write-Host ""

# ---- start the server in this window ----
Set-Location (Join-Path $Repo "terminal")
& $py (Join-Path $Repo "terminal\serve\server.py") --engine strata --config $Out --port $port
Write-Host ""
Read-Host "The server stopped. Press Enter to close"
