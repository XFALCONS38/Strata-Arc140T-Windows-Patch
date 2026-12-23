# Strata on an integrated Intel Arc 140T (Windows): Qwen4-35B-A3B only

This page describes an unofficial patch on top of [Strata](https://github.com/Niko1221/Strata), the work of its maker Niko1221.
The patch adds Windows support for the integrated Intel Arc 140T GPU for one model only, Qwen4-35B-A3B in the UD-IQ3_XXS
quantization; everything else is upstream Strata. It is not part of the
official project. The changes were written by Claude, an AI model made by Anthropic.

Everything on this page was done and measured on one laptop (Core Ultra 7 255H, 32 GB) in December 2026. The patch was
developed and first measured on Intel graphics driver 32.0.101.8860; the install guide and the main speed results were then
repeated in a fresh install on driver 32.0.101.9150 (see "Results on driver 32.0.101.9150"). Every number here comes from that laptop. Nothing on this page is copied from upstream Strata's measurements.
The section "Built on upstream Strata" at the end lists what this patch uses from the original project.
**Maintenance:** none is promised. This is a snapshot provided as is (MIT, no warranty). Problems can be reported privately through this
repository's **Security** tab; reports may or may not be acted on.


The engine changes are the commits listed below; this folder adds the launcher, the test scripts and this report.
GitHub's compare view of this repository at `compare/7db50583baa0cb355bcb156cd51651260c771546...arc-140t` (the Strata version the
patch is based on against this branch) shows every changed line.

## Contents

| Path | What it is |
| --- | --- |
| `INSTALL.md` | Step-by-step install and run: downloads, folders, the ready-made engine from **Releases**, troubleshooting |
| `launcher/` | `Start-Strata.bat` / `Start-Strata.ps1` and `settings.ini`: builds the engine run config from the settings and starts the server |
| `bench/bench_helpers.py` | Sends fixed prompts to a running server (greedy decoding) and records timings and a hash of the output text |
| `bench/run_case.ps1` | Starts a private server on port 8097 with extra engine flags, runs a suite, stops the server |
| `bench/results.jsonl` | Raw results of every end-to-end run reported below |
| `bench/kbench/` | Stand-alone SYCL micro-benchmark of the IQ3_XXS expert-row read patterns |
| `bench/strata-bench/` | Strata's own benchmark (`terminal/tools/strata_bench.py`) of the setup INSTALL.md produces, driver 32.0.101.9150 |

## Test system

| Item | Value |
| --- | --- |
| CPU / GPU | Core Ultra 7 255H, integrated Arc 140T (8086:7D51); driver 32.0.101.8860 (development), 32.0.101.9150 (repeat) |
| RAM | 32 GB LPDDR5X-7467 (31.4 GB usable), shared by CPU and GPU; 119 GB/s theoretical, 86-93 GB/s measured |
| OS | Windows 11 |
| Toolchain | Visual Studio 2022 Build Tools, Intel oneAPI DPC++ 2026.2, JIT build (no AOT target), engine shape `q4_lite` |
| Model | Qwen4-35B-A3B UD-IQ3_XXS (Unsloth), both of its files: file 1 the model, file 2 the PLE table. The draft layer is made from file 1. Nothing else is downloaded. (The development runs on driver 8860 used a draft layer made from a separate file; see "Results on driver 32.0.101.9150".) |
| Memory setting | Intel Graphics Software "Shared GPU Memory Override" at about 24 GB (the 77% position on 32 GB; see Setup, step 3) |

Expert formats in this model file: layers 0-23 gate/up IQ3_XXS, down IQ3_S; layers 24-31 IQ4_XS / Q4_K; layers 32-39 IQ3_S / IQ4_XS.
Shapes: hidden size 2048, expert size 512, 256 experts per layer, 8 active per token.

## Setup

To install and run it, follow [INSTALL.md](INSTALL.md). This section is the technical summary of the same steps.

The Arc 130T / 140T of a Core Ultra 200H processor is Xe-LPG+: the only Xe-LPG GPU with XMX units, and they are Alchemist's
(8-lane sub-groups, `joint_matrix` 8x8x16). Commit 6670762b3 makes the engine treat it as an Alchemist card (`intel_gpu_gen` in
`engine/sycl/include/strata/sycl_queue.hpp`, by the architecture id `intel_gpu_arl_h`, the PCI id 0x7D51 / 0x7DD1, or the name
"Arc(TM) 140T"; `STRATA_INTEL_GEN=unknown` takes it back off those kernels). Meteor Lake and Arrow Lake-U / -S have no XMX and
keep the plain kernels.

1. **Build** (Visual Studio 2022 Build Tools with the Windows SDK, Intel oneAPI DPC++ 2026.1 or newer, CMake, Ninja), the
   q4_lite shape, JIT:
   `SHAPE=q4_lite python tools/packaging/build_sycl_windows.py --oneapi <oneAPI> --vcvars <vcvars64.bat> --aot jit`.
   `--aot arl-h` is the AOT build (SG8 XMX only, no int8 ESIMD kernels); `jit` compiles the device code at the first use of
   each kernel and keeps it (`SYCL_CACHE_PERSISTENT=1`).
2. **Model and run config**: `python engine/sycl/windows/igpu_qwen4.py --shard1 <...-00001-of-00002.gguf> --shard2
   <...-00002-of-00002.gguf> --exe <strata.exe> --oneapi <oneAPI> --work <folder>` prepares the GGUF files already on the PC
   (trunk view, pack, the GSQ-RCO draft layer from blk.40, a uniform expert profile) and writes the run config and
   `run-<model>-igpu.bat`. `--check` writes nothing.
3. **Shared GPU memory.** Windows lets an integrated GPU use about half of the RAM (the driver names it "Arc(TM) 140T GPU (16GB)"
   on 32 GB). The fast decode (`STRATA_VERIFY_NO_HOST=1`) needs every expert in the GPU's pool, and Windows counts the cache and
   the pinned mirror against that cap, so at the default ~16 GB the 17 GB IQ3_XXS model does not fit (wrong text or a lost
   device). Set Intel Graphics Software's "Shared GPU Memory Override" to about 24 GB (on a 32 GB laptop: the slider's 77% position, 24.2 GB) and restart; then all 10,240
   experts are resident (13.2 GiB of expert cache). With the setting at about 24 GB, SYCL reports 20.20 GiB of global memory
   (driver 32.0.101.9150).
   **Check this setting after every Intel graphics driver update.** On the test laptop, the update to driver 32.0.101.9150
   brought the memory SYCL reports back to 14.31 GiB, and the engine then refused to start ("experts ... have no room").
   Setting it again fixed it.
4. **Launcher**: set `run_config` in `launcher/settings.ini` to the run config from step 2 and start
   `launcher/Start-Strata.bat`. `Start-Strata.ps1 -DryRun` only writes `<run config>.launcher.json`. Every option in
   `settings.ini` is commented, and all speed switches it sets are exact: the output text is unchanged.
   Since r3 the launcher drafts with DFlash2 (`dflash2 = on`): run `launcher/Make-DFlash2-Pack.bat` once before the first start
   (it downloads and packs the drafter; INSTALL.md step 9), or set `dflash2 = off` and `vram_reserve_mib = 768` to use the MTP layer.

The run config sets `STRATA_ONE_TOKEN_COMMIT=0` (see "Kept" below). During development on driver 32.0.101.8860 the device
was also lost at start unless `STRATA_WIN_L0_DIRECT_COPY=0` was set; the run config from `igpu_qwen4.py` does not set it,
and on driver 32.0.101.9150 it ran without it.

## Engine changes (commits on top of upstream Strata)

| Commit(s) | Change | Default |
| --- | --- | --- |
| 6670762b3 | Windows SYCL route for the integrated Arc 140T (Arrow Lake-H): device detection, `igpu_qwen4.py` | - |
| a7f92ccfe, c777abfe1, 34d121408 | `STRATA_ONE_TOKEN_COMMIT=0`: a one-token window's GDN recurrence no longer stores the state itself; `STRATA_GDN_SG16` opt-in | split on |
| 8bebe9a96 | `qwen4_mtp_min_p` run-config key (sets or drops `--spec-min-p`) | - |
| 315a50ddc ... f37c78fcf | Measurement tools (`--qwen4bench`, `STRATA_EXP_EXPERT_REPEAT`, `STRATA_EXP_EXPERT_REPLAY`, `STRATA_EXP_LAYER_PROFILE`) and `STRATA_EXP_FUSED` | off |
| 824d6baa2 | `STRATA_EXP_HOST_CACHED_DATA` (window data in cached host memory), `STRATA_EXP_PLE_PRELAUNCH` (PLE rows set before launch) | on (launcher) |
| 537052e63, a8b75ced3 | `STRATA_EXP_MTP_CACHED`, `STRATA_EXP_MTP_EAGER` (the latter makes `STRATA_KPROF` time the draft kernels) | off |
| c0fae7f78 | `STRATA_EXP_CACHE_VMM` (expert cache in Level Zero VMM 2 MiB chunks) | off |
| 1c4bd6e96 | `STRATA_EXP_WG_GU` / `STRATA_EXP_WG_DOWN` (64/128-thread expert work-groups) | off |
| 703a84bcc | `STRATA_EXP_ROOT_SYSTEM`, `STRATA_EXP_SESSION_ROOT` (system prompt reuse, see below) | off (the launcher sets them) |

## How the patch works, from start to finish

1. **Build.** `build_sycl_windows.py` builds upstream's SYCL engine with Visual Studio and oneAPI for one model shape (`q4_lite`,
   the shape of Qwen4-35B-A3B). The patch adds no new kernels; it changes which existing ones the engine picks on this GPU.
2. **Device.** At start the engine identifies the Arc 140T (architecture id, PCI id or name) and uses the kernels upstream wrote
   for Alchemist cards, which have the same matrix units. On this GPU the one-token decode path is also switched to the split
   commit (`STRATA_ONE_TOKEN_COMMIT=0`), worth 1-6% on driver 32.0.101.9150 (see "Kept").
3. **Model.** `igpu_qwen4.py` uses only GGUF files already on the PC: it makes the views and packs upstream's tools expect,
   extracts the draft layer, and writes a run config that listens on `127.0.0.1`. It downloads nothing.
4. **Memory.** With the shared-memory override, all 10,240 experts stay in the memory the GPU shares with the system, so decoding
   never waits on the CPU (`STRATA_VERIFY_NO_HOST=1`).
5. **Launcher.** `Start-Strata.ps1` reads `settings.ini`, checks every value, writes `<run config>.launcher.json` and starts
   upstream's server (`terminal/serve/server.py`) with it. It never changes the run config itself.
6. **Prompt reuse.** `STRATA_EXP_ROOT_SYSTEM` (engine, off by default; the launcher turns it on) moves upstream's in-memory system-prompt checkpoint past
   Qwen4's own leading system turn, so a new chat with the same system prompt reuses it instead of reading it again.
7. **Saved session (optional).** `STRATA_EXP_SESSION_ROOT` (engine, off by default) makes upstream's session save (the
   `/slots/0?action=save` endpoint) also keep that system-prompt checkpoint. The launcher uses it only when `stock_pot = on`.

Everything else (the server, the app, the drafters, the formats, the prompt cache, the session files, the update mechanism) is
upstream Strata, unchanged.

## How the measurements were made

- **Exactness.** End-to-end runs use greedy decoding (temperature 0, top_k 1, thinking off) through the server's
  `/v1/chat/completions`. The output text is hashed (SHA-256, first 10 hex digits). A change counts as exact when the hash is
  identical to the reference run.
- **End-to-end speed.** `bench/run_case.ps1` starts a fresh server per configuration and `bench/bench_helpers.py` sends three
  prompts: a summary of 12,000 characters of `README.md` (4,234 prompt tokens, 381 generated), a full-file rewrite of 6,000
  characters of `hy4_kind.py` (1,773 prompt tokens, 700 generated) and a 250-word story (39 prompt tokens, 341 generated).
  tok/s is the server's `predicted_n / predicted_ms`.
- **Kernel times.** `STRATA_KPROF` in eager mode (kernel-by-kernel timing), per 2-token verify window.
- **Driver.** The development runs used Intel graphics driver 32.0.101.8860. Windows Update then installed 32.0.101.9150; the
  section "Results on driver 32.0.101.9150" repeats the main results on it. Results outside that section are from 8860.
- **Conditions.** Fans set to maximum performance. Run-to-run variation was ±5-12%. The first run after a rebuild is about 10%
  slower (JIT compile), so it was not used.

## Results

**Releases.** The measurements of each engine release, against the releases before it:
[r3 (engine 0.1.89, DFlash2)](bench/strata-bench/arc-140t-qwen4-35b-a3b-ud-iq3-xxs-r3-release-settings/RESULTS-r3.md),
[r2 (engine 0.1.78, NIB4)](bench/strata-bench/arc-140t-qwen4-35b-a3b-ud-iq3-xxs-r2-release-settings/RESULTS-r2.md).
The sections below are the development measurements of the first release (engine 0.1.78).

### Where the time goes (kernel profile, one 2-token window, 91.4 ms total, driver 8860)

| Kernel group | ms |
| --- | --- |
| Expert gate/up | 21.9 |
| Hyper-connection mix (gr_up/down) | 15.3 |
| Expert down | 12.3 |
| Dense matrix kernels (wide32) | 11.7 |
| Dense matrix kernels (q6k_wide) | 11.4 |
| Head | 5.6 |
| Other (attention, norms, router, ...) | ~13 |

Sustained decode without the draft layer: about 100 ms per token.

### Kept

| Change | Result | Exact |
| --- | --- | --- |
| One-token GDN commit split (`STRATA_ONE_TOKEN_COMMIT=0`) | Driver 32.0.101.9150, no draft layer, the three prompts: 15.09 / 26.84 / 12.56 tok/s with it, 14.18 / 26.50 / 11.82 without (+1% to +6%). The development notes recorded a much larger gain on driver 8860 (7.9 -> 11.3 tok/s, in commit a7f92ccfe's message); that raw log was not kept and the gain was not reproduced on 9150. | yes |
| MTP draft layer, window 3 | best of 2-5 (4 about equal, 5 slower) | yes |
| English draft vocabulary for the MTP drafter (`word_list = en`) | draft time 18.5 -> 9.4 ms per round, about 7-12% end to end | yes |
| 8-switch kernel combination (`STRATA_IQ3XXS_GU_ROW_REUSE`, `STRATA_EXPERT_ROW_E3`, `STRATA_GR_LO_REUSE`, `STRATA_GR_CACHED_NORM`, `STRATA_RESIDENT_PLAN_COMPACT`, `STRATA_Q6_SHAPE_GRF`, `STRATA_MMVQ_SHAPE_RPW`, `STRATA_QSA_SCORES_TRANSPOSED`) | decode time -1.7%, prompt speed +1.5% | yes |
| System prompt reuse and saved session (below) | new chat 94.3 s -> 0.62 s prompt time | yes |

### Measured and not kept

| Change | Result |
| --- | --- |
| Experts split between CPU and GPU per layer | hand-off about 0.8 ms per layer against about 0.95 ms of GPU expert time; CPU expert throughput about 18 GB/s |
| `STRATA_IQ_DECODE_FAST` | exact, slower |
| Expert lanes: `GU_LANES=16`, `DOWN_LANES=8` | not exact |
| Expert lanes: `DOWN_LANES=32` | exact, slower |
| `STRATA_EXP_WG_GU` / `WG_DOWN` 64 or 128 threads | exact, no gain |
| `STRATA_EXP_CACHE_VMM` | about 1% (within run-to-run variation) |
| Graph vs eager execution | same speed |
| `STRATA_EXP_MTP_CACHED` | no gain |
| Planar repack of IQ3_XXS expert rows | no gain (micro-benchmark below) |
| Larger suffix-draft windows, chained lookup drafts | equal or slower (table below) |

### Expert-row micro-benchmark (`bench/kbench`)

600,000 IQ3_XXS rows of 8 blocks (470 MB, larger than the caches), two tokens per row, the same decode and dot-product math
in every mode. All modes gave bit-identical results.

| Mode | GB/s (run 1 / 2 / 3) |
| --- | --- |
| Plain streaming read (reference) | 86.4 |
| F: no table lookups (upper bound, not a real decode) | 46.0 / 44.4 / 46.3 |
| E: lookup table in shared local memory, persistent work-groups | 33.5 / 31.7 / 34.5 |
| B: planar repacked rows | 31.3 / 26.0 / 30.6 |
| D: aligned 4-byte loads + shift (what the engine does) | 30.4 / 28.7 / 29.7 |
| A: 2-byte loads | 19.7 / 19.3 / 19.8 |

These runs were made while a Strata server was loaded on the same GPU.

The expert kernels are limited by decode work (table lookups and sign handling), not by memory bandwidth.

### End-to-end speed and draft settings (`bench/results.jsonl`, driver 8860)

These runs used the development run config, which differs from what INSTALL.md produces: its draft layer was made from a
separate file (`mtp-Qwen4-35B-A3B-Q8_0.gguf`, the published MTP sidecar for this model, converted to IQ4_NL), the KV cache was `k8v4`, and a few limits
differed. The next section measures it again beside the INSTALL.md setup.

Each row is one fresh server; the same three prompts; all rows produced identical text (hashes 6be8e05d78 / 41afbdf827 / c05d001989).
The suffix (copy-ahead) drafter is on in every row (engine default `--suffix-draft 3`).

| Configuration | Summary tok/s | Code rewrite tok/s | Story tok/s |
| --- | --- | --- | --- |
| spec 3 (default) | 19.37 | 30.87 | 14.71 |
| spec 3, `--lookup-chain 3` | 19.07 | 30.46 | 14.40 |
| spec 6, `--mtp-max-t 3` | 18.94 | 31.68 | 14.18 |
| spec 8, `--mtp-max-t 3` | 18.93 | 29.70 | 10.72 |
| spec 6, `--mtp-max-t 4` | 14.92 | 26.47 | 10.63 |

Engine counters for the code rewrite at spec 3: 548 of 548 suffix drafts accepted; with `--lookup-chain 3` the chain
was used in 3 of 146 windows.

Engine before and after commit 703a84bcc, run back to back: 18.31 / 29.42 / 13.87 tok/s before, 18.49 / 28.97 / 13.60 tok/s after,
identical text.

### Results on driver 32.0.101.9150

Repeated after Windows Update installed driver 32.0.101.9150, in a fresh install made by following [INSTALL.md](INSTALL.md)
step by step: clone, Python packages, the engine from the release, the two model files (checked against the SHA-256 in the
guide; the download links were checked to resolve to the listed sizes, not downloaded again), `igpu_qwen4.py`, the launcher.
Preparing the model took about 2 minutes; the server was ready about 35 seconds after start. After preparation, file 1 is not
used: the server ran with it hidden. It is needed only to prepare again. The laptop's fan setting was not changed for these runs.

The same three prompts and method as above, one fresh server per row (`bench/run_case.ps1`):

| Configuration | Summary tok/s | Code rewrite tok/s | Story tok/s | Text |
| --- | --- | --- | --- | --- |
| INSTALL.md setup (draft layer from file 1) | 19.61 | 32.28 | 15.51 | reference |
| INSTALL.md setup, draft layer from the separate Q8_0 file | 20.02 | 31.58 | 15.90 | same as reference |
| INSTALL.md setup, no draft layer (`--spec 2`) | 15.09 | 26.84 | 12.56 | same as reference |
| INSTALL.md setup, no draft layer, `STRATA_ONE_TOKEN_COMMIT=1` | 14.18 | 26.50 | 11.82 | same as reference |
| Development run config (the "spec 3" row above) | 21.50 | 31.91 | 15.05 | code and story identical to its driver 8860 run |

Hashes: INSTALL.md setup cd646b1195 / 41afbdf827 / f0c0bb9729; development config 8ae71c5a86 / 41afbdf827 / c05d001989. The
summary prompt is built from the repository's `README.md`, which has changed since the driver 8860 runs, so its hash cannot match
theirs; these runs used `README.md` as of commit 0d4513943. The story text of the two configs differs because their KV cache formats differ (`int8` and `k8v4`); each is reproducible.

Where the draft layer comes from makes no difference beyond run-to-run variation, so the INSTALL.md setup needs only the two
IQ3_XXS files.

Strata's own benchmark (`terminal/tools/strata_bench.py`, community format, temperature 0, thinking off) of the INSTALL.md
setup; the full report is in `bench/strata-bench/`:

| Test | Median (range of runs) |
| --- | --- |
| Short chat: decode | 19.3 tok/s (18.1-23.5) |
| Short chat: first token | 1.42 s (1.31-1.54) |
| 4K-token prompt: reading / first token | 193.6 tok/s / 20.9 s |
| 16K-token prompt: reading / first token | 196.7 tok/s / 81.7 s |
| Agent session (6 turns, up to about 16K tokens): decode | 19.7 tok/s (18.0-23.1) |
| Agent session: first token per follow-up turn | 19.7 s (10.6-35.6) |
| Agent session: prompt tokens reused from the cache | 71.6% |

With the draft layer from the separate file, the same benchmark gave 18.4 tok/s short-chat decode and a 1.61 s first token; the
prompt and agent results were within 3%.

Launcher checks on this driver: a run config set to listen on the network without an `api_key` is refused. With a key, requests
without it or with a wrong key get HTTP 401. With `stock_pot = on`, the launcher saved the session through the key-protected
endpoint (2,214 tokens, 227 MB, in a folder limited to the user's account and SYSTEM) and restored it after a restart in 0.22 s;
the first new chat then reused 2,154 tokens of its system prompt (2.4 s instead of about 16 s).

### System prompt reuse and saved session

Qwen4's chat template starts every prompt with its own 13-token system turn ("Reasoning effort is set to ..."). The engine's
system-prompt checkpoint is placed at the first turn boundary when it is at least `--prompt-cache-root` (2,048) tokens in, so with
this template no checkpoint was kept and every new chat read the whole system prompt again. `STRATA_EXP_ROOT_SYSTEM` skips leading
turns of the same role, so the checkpoint lands after the whole system part. `STRATA_EXP_SESSION_ROOT` makes a saved session file
keep that checkpoint as well as the deepest one, so a session restored after a restart serves new chats. With `stock_pot = on`
in `settings.ini` (off by default; read "Security and privacy" first) the launcher saves the session after the first request with
a prompt of 2,048 tokens or more and restores it at start.

Test: a 12,901-token system prompt (built from repository files) and short questions, greedy decoding.

| Test | Before | After | Same text |
| --- | --- | --- | --- |
| New chat, same system prompt, same server: prompt time | 94.3 s (12,901 tokens read) | 0.62 s (20 read, 12,881 reused) | yes |
| First chat after a server restart: prompt time (before) / whole request (after, session restored) | 90.6 s | 1.35 s | yes |
| Saving the session | - | 0.54 s, 334,469,944 bytes | - |
| Restoring the session | - | 0.32 s | - |

With the engine's default free-RAM floor (2,560 MiB) the restore was refused on this laptop (2,695 MiB free); the launcher sets
`--conversation-cache-min-free-mib` to the Windows reserve (1,024 MiB by default).

## Security and privacy

Upstream's [SECURITY.md](../../../../.github/SECURITY.md) describes upstream Strata. This section covers only what the patch adds or
changes. Report a problem with the patch privately through this repository's **Security** tab ("Report a vulnerability"), not to
upstream.

| Area | What the patch does | How it is handled |
| --- | --- | --- |
| Saved session (`stock_pot`) | When on, writes a session file to disk. The file holds the full text (as token ids) of the system prompt and of the whole first conversation whose prompt has 2,048+ tokens, plus the model's state for it. It stays until deleted. | **Off by default.** When turned on, the launcher limits the `pots` folder to your Windows account and SYSTEM (inherited permissions removed) and refuses to start if it cannot. `settings.ini` says what the file contains. Delete the `pots` folder to remove it. |
| Loading a saved session | The engine reads a file from disk at start. | Only from the `pots` folder above. Upstream's server rejects unsafe file names, and the engine checks the file's format, checksum and model fingerprint before using it. A file that does not match is renamed `stockpot.bin.old`, not loaded. |
| Network | The run config from `igpu_qwen4.py` listens on `127.0.0.1` (this PC only). | The launcher refuses to start if a run config is changed to listen on the network without an `api_key`. With a key, the launcher sends it on its own calls. The test scripts always use `127.0.0.1`. |
| Save/load endpoint | `/slots/0?action=save` and `?action=restore` exist only when a save folder is set, i.e. only with `stock_pot = on` or in the test scripts. | On this PC only by default; with a network host it requires the API key (upstream's rule for every `POST`). |
| In-memory prompt reuse (`STRATA_EXP_ROOT_SYSTEM`) | Keeps the processed system prompt in memory between chats. Nothing is written to disk. | Same as upstream's prompt cache: gone when the server stops. If the server is shared with other people over the network, one client could tell from the response time whether a system prompt is already cached. `reuse_system_prompt = off` in `settings.ini` turns it off. |
| Downloads | None. The launcher, `igpu_qwen4.py`, the test scripts and the benchmark make no internet connection. | - |
| Scripts | `Start-Strata.bat` runs `Start-Strata.ps1` with PowerShell's script policy bypassed for that one script. | Read the script before running it; it is short and commented. |
| Logs | `pots/stockpot.log` records when a session was saved or loaded, with the server's reply (token counts, file name). | No conversation text is logged. |

## Which devices can run this

Tested only on the system above. From the engine's device handling and memory needs:

| Device | Expected |
| --- | --- |
| Core Ultra 200H with Arc 140T graphics and 32 GB RAM | Same GPU as tested; should behave the same |
| Core Ultra 200H with Arc 130T graphics (fewer Xe cores) and 32 GB RAM | Same architecture and kernels; slower |
| Any of the above with 16 GB RAM | No: the model alone is about 17 GB |
| Meteor Lake (Core Ultra 100H), Arrow Lake-U / -S | No XMX units: the engine uses its plain kernels; untested |
| Lunar Lake (Arc 130V / 140V, Xe2) with 32 GB, Panther Lake | Different GPU generation, different kernel path; untested on Windows |
| Discrete Arc with less than ~17 GB of VRAM | The all-resident fast mode does not fit; untested |

Requirements: Windows 11, 32 GB RAM, the shared GPU memory raised to about 24 GB, a recent Intel graphics driver and the oneAPI
DPC++ runtime (the ready-made engine carries it; the JIT build compiles the kernels on first use).

**Models:** only Qwen4-35B-A3B UD-IQ3_XXS. The engine is built for this model's shape (`q4_lite`), `igpu_qwen4.py` prepares only
this model, and the launcher expects its run config. Other Strata models, and other quantizations of this model, are not
supported by this patch and were not tested on this GPU.

## Built on upstream Strata

This patch changes and measures upstream Strata; it does not replace it. From the original project
([Niko1221/Strata](https://github.com/Niko1221/Strata), MIT) it uses, unchanged, the SYCL engine and its kernels, the Qwen4 model
support, the pack and model-preparation tools, the server (`terminal/`), the MTP and suffix drafters, the prompt cache and session
files, and the build scripts this work extends. Defaults quoted above (for example the 2,560 MiB free-RAM floor and
`--prompt-cache-root` 2,048) are upstream's. The fork is based on upstream as of 9 December 2026.

## License

MIT, as the rest of Strata (see `LICENSE` at the repository root). Model weights keep their own licenses.
