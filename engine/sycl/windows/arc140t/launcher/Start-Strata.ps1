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
Set-Arg '--prefill' (Get-Opt 'prefill_chunk' '2048')
$vr = Get-Opt 'vram_reserve_mib' ''
if ($vr) {
    if ($vr -notmatch '^\d+$') { Fail "vram_reserve_mib must be a whole number of MiB, or empty (got $vr)" }
    Set-Arg '--vram-reserve-mib' $vr
}
$cm = Get-Opt 'copy_match' '2'
if ($cm -notmatch '^\d+$' -or [int]$cm -lt 1) { Fail "copy_match must be a whole number of 1 or more" }
Set-Arg '--suffix-draft' $cm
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
# ---- DFlash2 drafter: replaces the MTP draft layer (writes faster; the answers are the same) ----
# dflash2 = on uses dflash2_pack (empty = dflash2\qwen4-35b-a3b-dflash2.q4_0.pack next to the run config). Make the pack once with
# Make-DFlash2-Pack.bat. dflash2 = off keeps MTP. draft_cap = N sets the window (empty = the server's default, up to 8 tokens).
if (On 'dflash2' 'off') {
    $dfp = Get-Opt 'dflash2_pack' (Join-Path (Split-Path $Tpl) "dflash2\qwen4-35b-a3b-dflash2.q4_0.pack")
    if (-not (Test-Path $dfp)) { Fail "dflash2 = on, but the drafter pack is missing: $dfp`nRun Make-DFlash2-Pack.bat once (it downloads the drafter and packs it), or set dflash2 = off in settings.ini to use MTP." }
    foreach ($k in 'qwen4_mtp', 'qwen4_mtp_mode', 'qwen4_mtp_spec') { $j.PSObject.Properties.Remove($k) }
    $j | Add-Member -NotePropertyName drafting -NotePropertyValue 'dflash2' -Force
    $j | Add-Member -NotePropertyName dflash2 -NotePropertyValue ([pscustomobject]@{ pack = $dfp; family = 'qwen4'; tap = 'block-input' }) -Force
    Write-Host "DFlash2 drafter: $dfp" -ForegroundColor Cyan
    $dc = Get-Opt 'draft_cap' ''
    if ($dc) { $j | Add-Member -NotePropertyName user_args -NotePropertyValue @('--spec', [string]$dc) -Force; Write-Host "DFlash2 window: --spec $dc" -ForegroundColor Cyan }
}
$j | Add-Member -NotePropertyName reasoning_effort -NotePropertyValue (Get-Opt 'thinking' 'none') -Force
$tb = (Get-Opt 'thinking_budget' 'off').ToLower()
if ($tb -eq 'off' -or $tb -eq '0') { $j.PSObject.Properties.Remove('reasoning_budget_tokens') }
elseif ($tb -match '^\d+$') { $j | Add-Member -NotePropertyName reasoning_budget_tokens -NotePropertyValue ([int]$tb) -Force }
else { Fail "thinking_budget must be off or a whole number of tokens" }
if (-not $j.sampling) { $j | Add-Member -NotePropertyName sampling -NotePropertyValue ([pscustomobject]@{}) -Force }
$j.sampling | Add-Member -NotePropertyName temperature        -NotePropertyValue ([double](Get-Opt 'temperature' '0.3')) -Force
$j.sampling | Add-Member -NotePropertyName top_p              -NotePropertyValue ([double](Get-Opt 'top_p' '0.95')) -Force
$j.sampling | Add-Member -NotePropertyName top_k              -NotePropertyValue ([int](Get-Opt 'top_k' '40')) -Force
$j.sampling | Add-Member -NotePropertyName repetition_penalty -NotePropertyValue ([double](Get-Opt 'repetition_penalty' '1.0')) -Force
if (-not $j.env) { $j | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{}) -Force }

# ---- environment switches ----
$env_ = $j.env
function Set-Env($name, $value) { $env_ | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
function Drop-Env($name) { $env_.PSObject.Properties.Remove($name) }
Set-Env 'STRATA_UMA_HEADROOM_GIB' $reserve
# GPU memory (MiB) that must stay free after the prompt chunk's buffers; a chunk that does not leave it steps down a size
$pfHead = Get-Opt 'prefill_headroom_mib' '512'
if ($pfHead -notmatch '^\d+$' -or [int]$pfHead -gt 8192) { Fail "prefill_headroom_mib must be a whole number 0-8192 (got $pfHead)" }
Set-Env 'STRATA_PREFILL_HEADROOM_MIB' $pfHead
# ---- Engine switches: one settings.ini line per switch -------------------------------------------------------
# flag  = on / off       (on sets NAME=1, off leaves the engine's own default)
# value = default / VALUE (default leaves the engine's own default; anything else is passed as NAME=VALUE)
# The old group lines still work when present: kernel_combo = on/off sets the default of its 8 flags,
# extra_switches = on sets its 8 values. A line of its own always wins.
$switches = @(
    # key                       env name                         kind     old group       old group value
    @('ple_prelaunch',          'STRATA_EXP_PLE_PRELAUNCH',      'flag',  '',             'on'),
    @('host_cached_data',       'STRATA_EXP_HOST_CACHED_DATA',   'flag',  '',             'on'),
    @('cache_vmm',              'STRATA_EXP_CACHE_VMM',          'flag',  '',             'off'),
    @('iq3xxs_gu_row_reuse',    'STRATA_IQ3XXS_GU_ROW_REUSE',    'flag',  'kernel_combo', 'on'),
    @('expert_row_e3',          'STRATA_EXPERT_ROW_E3',          'flag',  'kernel_combo', 'on'),
    @('gr_lo_reuse',            'STRATA_GR_LO_REUSE',            'flag',  'kernel_combo', 'on'),
    @('gr_cached_norm',         'STRATA_GR_CACHED_NORM',         'flag',  'kernel_combo', 'on'),
    @('resident_plan_compact',  'STRATA_RESIDENT_PLAN_COMPACT',  'flag',  'kernel_combo', 'on'),
    @('q6_shape_grf',           'STRATA_Q6_SHAPE_GRF',           'flag',  'kernel_combo', 'on'),
    @('mmvq_shape_rpw',         'STRATA_MMVQ_SHAPE_RPW',         'flag',  'kernel_combo', 'on'),
    @('qsa_scores_transposed',  'STRATA_QSA_SCORES_TRANSPOSED',  'flag',  'kernel_combo', 'on'),
    @('private_gr_lo_vec4',     'STRATA_PRIVATE_GR_LO_VEC4',     'value', 'extra_switches', '1'),
    @('norm_rope',              'STRATA_NORM_ROPE',              'value', 'extra_switches', '1'),
    @('mmvq_rpw',               'STRATA_MMVQ_RPW',               'value', 'extra_switches', '2'),
    @('down_lanes',             'STRATA_DOWN_LANES',             'value', 'extra_switches', '16'),
    @('kq_gu_lanes',            'STRATA_KQ_GU_LANES',            'value', 'extra_switches', '16'),
    @('mtp_priority',           'STRATA_MTP_PRIORITY',           'value', 'extra_switches', '0'),
    @('gr_down_max4',           'STRATA_GR_DOWN_MAX4',           'value', 'extra_switches', '1'),
    @('mmvq_wide_k',            'STRATA_MMVQ_WIDE_K',            'value', 'extra_switches', '0'),
    @('gu_lanes',               'STRATA_GU_LANES',               'value', '',             ''),
    @('mmvq_il',                'STRATA_MMVQ_IL',                'value', '',             ''),
    @('lfuse_gate',             'STRATA_LFUSE_GATE',             'value', '',             ''),
    @('qfuse_hc',               'STRATA_QFUSE_HC',               'value', '',             ''),
    @('exp_bm_paths',           'STRATA_EXP_BM_PATHS',           'value', '',             ''),
    @('iq_stage_grid',          'STRATA_IQ_STAGE_GRID',          'value', '',             ''),
    @('gr_norm_bounds',         'STRATA_SYCL_GR_NORM_BOUNDS',    'value', '',             ''),
    @('gdn_qk_reg',             'STRATA_GDN_QK_REG',             'value', '',             ''),
    @('attn_rs',                'STRATA_ATTN_RS',                'value', '',             ''),
    @('mtp_top2',               'STRATA_MTP_TOP2',               'value', '',             ''),
    @('gr_down_direct',         'STRATA_GR_DOWN_DIRECT',         'value', '',             '')
)
foreach ($s in $switches) {
    $key, $envName, $kind, $group, $groupVal = $s
    if ($kind -eq 'flag') {
        $def = if ($group -and $cfg.ContainsKey($group)) { $cfg[$group] } else { $groupVal }
        if (On $key $def) { Set-Env $envName '1' } else { Drop-Env $envName }
    } else {
        $v = Get-Opt $key ''
        if ($v -eq '' -and $group -and (On $group 'off')) { $v = $groupVal }
        if ($v -eq '' -or $v.ToLower() -eq 'default') { Drop-Env $envName } else { Set-Env $envName $v }
    }
}
if (On 'hc_more_groups' 'off') { Set-Env 'STRATA_GR_MORE_GROUPS' '1' } else { Set-Env 'STRATA_GR_MORE_GROUPS' '0' }
# Hyper-connection variants (each changes the arithmetic slightly, so the text can differ): Q8_0 projections / two-kernel read
if (On 'hc_q8' 'off') { Set-Env 'STRATA_HC_Q8' '1'; Write-Host 'hc_q8 on: STRATA_HC_Q8=1' -ForegroundColor Yellow } else { Drop-Env 'STRATA_HC_Q8' }
if (On 'gr_fused' 'off') { Set-Env 'STRATA_GR_FUSED' '1'; Write-Host 'gr_fused on: STRATA_GR_FUSED=1' -ForegroundColor Yellow } else { Drop-Env 'STRATA_GR_FUSED' }
$gp = (Get-Opt 'gu_persist' '128').ToLower()
if ($gp -eq 'off' -or $gp -eq '0') { Drop-Env 'STRATA_EXP_GU_PERSIST' }
elseif ($gp -match '^\d+$' -and [int]$gp -le 4096) { Set-Env 'STRATA_EXP_GU_PERSIST' $gp }
else { Fail "gu_persist must be off or a whole number up to 4096" }
# INT8 K/V through a Walsh-Hadamard rotation (less rounding error at the same size); it only acts with kv = int8
if (On 'kv_rotate' 'off') {
    if ($kvSet -ne 'int8') { Write-Host "Note: kv_rotate only acts with kv = int8 (kv is $kvSet); it is ignored." -ForegroundColor Yellow }
    Set-Env 'STRATA_KV_ROT' '1'
} else { Drop-Env 'STRATA_KV_ROT' }

# ---- Thinking switches (read by the server, not the engine). Their insides: thinking-control.ini ----------------
$thinking = [ordered]@{ early_wrap = 'STRATA_EARLY_WRAP'; final_check = 'STRATA_FINAL_CHECK'; thinking_rules = 'STRATA_THINK_RULES';
                        rep_watch = 'STRATA_REP_WATCH'; stuck_watch = 'STRATA_STUCK_WATCH'; data_watch = 'STRATA_DATA_WATCH'; rewind = 'STRATA_REWIND' }
foreach ($k in $thinking.Keys) {
    if (On $k 'off') { Set-Item "env:$($thinking[$k])" '1'; Write-Host "$k on" -ForegroundColor Yellow } else { Set-Item "env:$($thinking[$k])" '0' }
}
$tc = Get-Opt 'thinking_control' (Join-Path $PSScriptRoot 'thinking-control.ini')
if (-not [IO.Path]::IsPathRooted($tc)) { $tc = Join-Path $PSScriptRoot $tc }
if (Test-Path $tc) { $env:STRATA_THINKING_CONTROL = $tc } else { $env:STRATA_THINKING_CONTROL = ''; Write-Host "thinking control file not found ($tc): built-in values" -ForegroundColor Yellow }

# ---- One-off test: test_switch = NAME=VALUE[,NAME=VALUE] (STRATA_ is added when missing), or off. Applied last. ----
$ts = Get-Opt 'test_switch' 'off'
if ($ts -and $ts.ToLower() -ne 'off') {
    # split only at a comma that starts the next NAME=, so a value may hold commas (EXP_BM_PATHS=grreuse,grf32)
    foreach ($pair in [regex]::Split($ts, ',(?=\s*[A-Za-z_][A-Za-z0-9_]*\s*=)')) {
        $kvp = $pair.Trim().Split('=', 2)
        if ($kvp.Count -ne 2 -or $kvp[0].Trim() -eq '') { Fail "test_switch must be off or NAME=VALUE[,NAME=VALUE] (got '$ts')" }
        $n = $kvp[0].Trim().ToUpper(); if (-not $n.StartsWith('STRATA_')) { $n = 'STRATA_' + $n }
        Set-Env $n $kvp[1].Trim()
        Write-Host "Test switch on: $n=$($kvp[1].Trim())" -ForegroundColor Yellow
    }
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
# Measured: with 22.8 GB free before start all 10,240 experts fit (512-token chunk); with 18.5 GB free the engine refused.
# The prompt chunk's buffers add about 0.3 GB at 1024 and 1 GB at 2048.
$chunk = [int](Get-Opt 'prefill_chunk' '2048')
$needGB = 21 + [int]$reserve + $(if ($chunk -ge 2048) { 1 } elseif ($chunk -ge 1024) { 0.3 } else { 0 })
# K/V of the 10 attention layers: int8 1,056 B per cell (about 0.35 GB per 32,768 cells, the first 32,768 counted in
# the 21 GB above); fp16 2,048 B per cell (about 0.67 GB per 32,768 cells)
$kvPer32k = if ($kvSet -eq 'fp16') { 0.67 } else { 0.35 }
$needGB = [math]::Round($needGB + $kvPer32k * ([int]$ctxSet / 32768) - 0.35, 1)
Write-Host "Windows reserve $reserve GB, $freeGB GB of RAM free now (this setup needs about $needGB GB free before it starts)." -ForegroundColor Cyan
if ($freeGB -lt $needGB) {
    Write-Host "WARNING: that may be too little free RAM - close large applications (browsers, the Strata app) first, or the engine may refuse to start." -ForegroundColor Yellow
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
