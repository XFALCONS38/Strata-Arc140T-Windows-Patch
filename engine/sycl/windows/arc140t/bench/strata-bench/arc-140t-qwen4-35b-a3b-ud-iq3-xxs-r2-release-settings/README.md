# Community benchmark on Intel(R) Arc(TM) 140T GPU (16GB)

Measured on 2026-12-22 with `tools/strata_bench.py` (suite 1, 3 runs per test, medians with ranges). Speeds are the engine's own timings; first-token times are measured by the client over HTTP. Speed only: no correctness check was run.

## Hardware and software

- GPU and VRAM: Intel(R) Arc(TM) 140T GPU (16GB), 24 GiB VRAM
- CPU: Intel(R) Core(TM) Ultra 7 255H (16 cores, 16 threads); installed RAM: 31.4 GiB; storage: NVMe WD PC SN5000S SDEQNSJ-512G-1002 SSD/NVMe
- OS: Windows 11 (10.0.26300); GPU driver: not read; CUDA (driver supports up to): not read
- Strata: project 0.1.78, commit not a git checkout; engine 0.1.78
- Background workloads: not recorded (GPU power limit/draw read above)

## Model and configuration

- Model and quantization: qwen4-35b-a3b-ud-iq3_xxs
- Context: 65536 tokens; parallel slots: 1
- Settings: the install's own configuration, unchanged; thinking off for the suite; temperature 0

## Method

Run by `python tools/strata_bench.py` against the HTTP API of a Strata server (already running); model loading is not timed. One warm-up chat and a 1K prompt are discarded first. Every prompt starts with a unique tag, so the conversation cache cannot help the fresh-prompt tests.

- short chat: the three questions of `tools/ab_engine.py`, up to 100 new tokens, 3 runs
- 4K / 16K prompts: generated word lists sized by a calibration request, 24 new tokens, 3 fresh prompts each
- agent session: system prompt and four tools, then 5 turns that each add about 1500 words of a project file and continue from the model's own earlier answers (the way agent clients resend a conversation), 64 new tokens per turn, 3 sessions; the cache numbers come from the answer's usage (`cached_tokens`) and timings (`prompt_n`)
- concurrency (when run): N requests sent at the same moment, total tokens over the wall time of the burst, latency over all requests

## Results

| Configuration | Actual prompt tokens | Reused tokens | Generated tokens | Runs | Prompt tok/s median and range | Decode tok/s median and range | TTFT seconds median and range |
| --- | ---: | ---: | ---: | ---: | --- | --- | --- |
| short chat | 57 (54-62) | 0 | 100 (100-100) | 9 | not measured | 20.0 (18.5-24.4) | 1.51 (1.40-1.65) |
| 4K prompt, fresh | 4020 (4020-4020) | 0 (0-0) | 24 cap | 3 | 248.4 (243.2-249.5) | not measured | 16.27 (16.19-16.62) |
| 16K prompt, fresh | 16058 (16058-16058) | 0 (0-0) | 24 cap | 3 | 257.9 (256.6-259.8) | not measured | 62.35 (61.91-62.70) |
| agent session, follow-up turns | 15175 (15157-15192) at the last turn | see below | up to 64 | 3 | see below | 20.7 (17.2-23.3) | 14.06 (7.44-21.72) |

Ranges are the lowest and highest of the runs; `Runs` counts requests that returned a token.

### Agent session (conversation cache)

Cache hit over the follow-up turns: 70.9 % (70.8-70.9); earlier-turn tokens read again per session: 2 (1-70) (earlier turns that the cache did not hold; the 14381 (14381-14382) new tokens of the files are read once); first turn (nothing cached) first token: 4.20 s (4.18-4.29). Corpus: `repo_docs` (0cd95d851493) [README.md, docs/HOW_IT_WORKS.md, docs/DETAILS.md, docs/INSTALL.md, docs/MODELS.md].

| Turn (run 1) | Prompt tokens | Reused | Read | Prompt tok/s | First token (s) | Decode tok/s |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 546 | 0 | 546 | 133.4 | 4.184 | 19.6 |
| 1 | 5247 | 558 | 4689 | 223.7 | 21.068 | 23.0 |
| 2 | 6781 | 5311 | 1470 | 199.6 | 7.443 | 21.3 |
| 3 | 10069 | 6839 | 3230 | 208.8 | 15.552 | 19.9 |
| 4 | 12190 | 10123 | 2067 | 210.2 | 9.916 | 21.4 |
| 5 | 15175 | 12249 | 2926 | 212.9 | 13.841 | 23.3 |

Per-request data: `results.json`. Engine log lines from the start: `engine-log-excerpt.txt` (when this run started the server).

## Correctness and limitations

Not measured: this is a speed suite. The conversation uses the model's own replies, so token counts differ a little between runs. Machine details come from the server, `nvidia-smi`/`rocm-smi` and the OS; background load is not recorded. Total time of the suite: 583 s.

## Release arc140t-engine-0.1.78-r2 against the previous release

Run on the r2 release package (`strata-engine-arc140t-windows-x86_64-sycl.zip`, SHA-256 `45c6d7eb...db5a3`) with the launcher defaults it ships (`launcher\settings.ini`: hc_q8 on, gu_lanes 16, cache_vmm on, NIB4 on, context 65536, int8 KV, vram_reserve_mib 0). Same tool and suite as the 0.1.78 results in `../arc-140t-qwen4-35b-a3b-ud-iq3-xxs-install-md-setup/`, with `--compare` on that folder.

| | 0.1.78 | r2 | change |
| --- | ---: | ---: | ---: |
| chat decode tok/s | 19.30 | 20.00 | +3.6% |
| chat first token (s) | 1.42 | 1.51 | +6.4% |
| 4K prompt tok/s | 193.60 | 248.40 | +28.3% |
| 4K first token (s) | 20.86 | 16.27 | -22.0% |
| 16K prompt tok/s | 196.70 | 257.90 | +31.1% |
| 16K first token (s) | 81.74 | 62.35 | -23.7% |
| agent cache hit % | 71.59 | 70.92 | -0.9% |
| agent turn first token (s) | 19.73 | 14.06 | -28.8% |
| agent decode tok/s | 19.70 | 20.70 | +5.1% |

Differences between the two runs: context 32768 (0.1.78 defaults) vs 65536 (r2 defaults); the agent corpus of the bench tool changed between the runs, so the agent rows are not directly comparable. In this run about 21 GB of RAM was free at start, so the 4-bit expert layout (NIB4) converted only 6 of its 56 parts; with more free RAM it converts more. Speed only: answers are not checked by this suite.

