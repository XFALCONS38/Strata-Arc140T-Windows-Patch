# Make-DFlash2-Pack.ps1 - downloads the DFlash2 drafter for Qwen4-35B-A3B (Apache-2.0) and packs it for the engine, once.
# Run it through Make-DFlash2-Pack.bat. It writes dflash2\qwen4-35b-a3b-dflash2.q4_0.pack next to the run config in settings.ini,
# which is where Start-Strata.ps1 looks when dflash2 = on and dflash2_pack is empty. Needs about 1.2 GB of disk while it runs.
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = (Resolve-Path (Join-Path $Here "..\..\..\..\..")).Path
function Fail($msg) { Write-Host ""; Write-Host "PROBLEM: $msg" -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }

$cfg = @{}
foreach ($line in Get-Content (Join-Path $Here "settings.ini")) {
    $l = ($line -replace ';.*$', '').Trim()
    if ($l -eq '' -or $l.StartsWith('[')) { continue }
    $kv = $l -split '=', 2
    if ($kv.Count -eq 2) { $cfg[$kv[0].Trim().ToLower()] = $kv[1].Trim() }
}
function Get-Opt($name, $default) { if ($cfg.ContainsKey($name) -and $cfg[$name] -ne '') { return $cfg[$name] } return $default }

$Tpl = Get-Opt 'run_config' ''
if (-not $Tpl -or -not (Test-Path $Tpl)) { Fail "run_config in settings.ini must point to the run config igpu_qwen4.py wrote (got '$Tpl')" }
$py = Get-Opt 'python' (Join-Path $Repo ".venv\Scripts\python.exe")
if (-not (Test-Path $py)) { Fail "Python is missing: $py (set python in settings.ini)" }
$pack = Get-Opt 'dflash2_pack' (Join-Path (Split-Path (Resolve-Path $Tpl).Path) "dflash2\qwen4-35b-a3b-dflash2.q4_0.pack")
if (Test-Path $pack) { Write-Host "The pack is already there: $pack" -ForegroundColor Green; Read-Host "Press Enter to close"; exit 0 }

# The drafter: RadixArk/Qwen4-35B-A3B-Dflash2, pinned to the revision this release was tested with.
$rev = "e2d573467f835d61d460885e34eb2b0fdd52f187"
$files = [ordered]@{
    "config.json"       = @{ sha = "62812584D0CB5A1824A8141D7996CD546A97DF952FE785A8E6E0C07E96A0801F"; bytes = 2072 }
    "model.safetensors" = @{ sha = "50DD263ECEE4E8E8EC26C1A7C3D3B9630450305483C35CAD2F4B60CB7AD3DC9D"; bytes = 790326352 }
}
$src = Join-Path (Split-Path $pack) "src"
New-Item -ItemType Directory $src -Force | Out-Null
foreach ($name in $files.Keys) {
    $dst = Join-Path $src $name
    $want = $files[$name]
    # A full-size file with the wrong content is downloaded again from the start; a shorter one (an interrupted download) is resumed.
    if ((Test-Path $dst) -and (Get-Item $dst).Length -ge $want.bytes -and (Get-FileHash $dst).Hash -ne $want.sha) { Remove-Item $dst }
    if (-not (Test-Path $dst) -or (Get-Item $dst).Length -lt $want.bytes) {
        Write-Host "Downloading $name ..." -ForegroundColor Cyan
        & curl.exe -L --fail -C - --retry 20 --retry-delay 5 -o $dst "https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2/resolve/$rev/$name"
        if ($LASTEXITCODE -ne 0) { Fail "the download of $name stopped (curl exit $LASTEXITCODE). Run this again: it continues where it stopped." }
    }
    if ((Get-Item $dst).Length -ne $want.bytes -or (Get-FileHash $dst).Hash -ne $want.sha) { Fail "$name does not match the tested file (size or SHA-256). Run this again: it downloads it once more." }
    Write-Host "$name OK" -ForegroundColor Green
}

# Q4_0 matrices with 16-bit selector codebooks (the faster pack; --q4_0-selector would save ~180 MB but drafts worse).
Write-Host "Packing (a few minutes) ..." -ForegroundColor Cyan
& $py (Join-Path $Repo "terminal\tools\dflash2_pack.py") (Join-Path $src "model.safetensors") (Join-Path $src "config.json") $pack --q4_0
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $pack)) { Fail "packing failed (see above)" }
Write-Host ""
Write-Host "Done: $pack" -ForegroundColor Green
Write-Host "You can delete the folder $src now (about 0.8 GB). Start the model with Start-Strata.bat." -ForegroundColor Green
Read-Host "Press Enter to close"
