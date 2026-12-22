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
| short chat | 57 (54-62) | 0 | 100 (100-100) | 9 | not measured | 20.1 (19.1-23.9) | 1.45 (1.35-1.75) |
| 4K prompt, fresh | 4020 (4020-4020) | 0 (0-0) | 24 cap | 3 | 254.9 (254.5-258.6) | not measured | 15.85 (15.64-15.87) |
| 16K prompt, fresh | 16058 (16058-16058) | 0 (0-0) | 24 cap | 3 | 259.8 (259.4-262.1) | not measured | 61.92 (61.37-62.02) |
| agent session, follow-up turns | 15162 (15148-15184) at the last turn | see below | up to 64 | 3 | see below | 21.0 (18.3-24.6) | 14.14 (7.67-22.16) |

Ranges are the lowest and highest of the runs; `Runs` counts requests that returned a token.

### Agent session (conversation cache)

Cache hit over the follow-up turns: 70.9 % (70.9-70.9); earlier-turn tokens read again per session: 0 (0-2) (earlier turns that the cache did not hold; the 14381 (14381-14381) new tokens of the files are read once); first turn (nothing cached) first token: 4.32 s (4.16-4.34). Corpus: `repo_docs` (0cd95d851493) [README.md, docs/HOW_IT_WORKS.md, docs/DETAILS.md, docs/INSTALL.md, docs/MODELS.md].

| Turn (run 1) | Prompt tokens | Reused | Read | Prompt tok/s | First token (s) | Decode tok/s |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 546 | 0 | 546 | 128.5 | 4.322 | 16.6 |
| 1 | 5247 | 558 | 4689 | 212.6 | 22.164 | 22.2 |
| 2 | 6781 | 5311 | 1470 | 190.7 | 7.804 | 18.4 |
| 3 | 10065 | 6835 | 3230 | 211.5 | 15.37 | 20.3 |
| 4 | 12180 | 10113 | 2067 | 209.9 | 9.947 | 20.8 |
| 5 | 15148 | 12223 | 2925 | 212.2 | 13.881 | 22.2 |

Per-request data: `results.json`. Engine log lines from the start: `engine-log-excerpt.txt` (when this run started the server).

## Correctness and limitations

Not measured: this is a speed suite. The conversation uses the model's own replies, so token counts differ a little between runs. Machine details come from the server, `nvidia-smi`/`rocm-smi` and the OS; background load is not recorded. Total time of the suite: 579 s.

## Release arc140t-engine-0.1.78-r2 against the previous release

Run on the r2 release package (`strata-engine-arc140t-windows-x86_64-sycl.zip`, SHA-256 `45c6d7eb...db5a3`) with the launcher defaults it ships (`launcher\settings.ini`: hc_q8 on, gu_lanes 16, cache_vmm on, NIB4 on, context 65536, int8 KV, prefill_chunk 4096, vram_reserve_mib 768; this start read prompts in 4096-token chunks), with as few other apps open as possible. Same tool and suite as the 0.1.78 results in `../arc-140t-qwen4-35b-a3b-ud-iq3-xxs-install-md-setup/`.

| | 0.1.78 | r2 | change |
| --- | ---: | ---: | ---: |
| chat decode tok/s | 19.30 | 20.10 | +4.1% |
| chat first token (s) | 1.42 | 1.45 | +2.1% |
| 4K prompt tok/s | 193.60 | 254.90 | +31.7% |
| 4K first token (s) | 20.86 | 15.85 | -24.0% |
| 16K prompt tok/s | 196.70 | 259.80 | +32.1% |
| 16K first token (s) | 81.74 | 61.92 | -24.2% |
| agent cache hit % | 71.59 | 70.90 | -1.0% |
| agent turn first token (s) | 19.73 | 14.14 | -28.3% |
| agent decode tok/s | 19.70 | 21.00 | +6.6% |

Differences between the two runs: context 32768 (0.1.78 defaults) vs 65536 (r2 defaults); the agent corpus of the bench tool changed between the runs, so the agent rows are not directly comparable. Speed only: answers are not checked by this suite. An earlier r2 run the same day (warmer laptop, less free RAM, 1024-token chunks) gave 20.0 / 248.4 / 257.9 / 20.7 tok/s for chat / 4K / 16K / agent.
