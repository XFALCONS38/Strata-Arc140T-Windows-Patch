# Community benchmark on Intel(R) Arc(TM) 140T GPU (16GB)

Measured on 2026-12-23 with `tools/strata_bench.py` (suite 1, 3 runs per test, medians with ranges). Speeds are the engine's own timings; first-token times are measured by the client over HTTP. Speed only: no correctness check was run.

## Hardware and software

- GPU and VRAM: Intel(R) Arc(TM) 140T GPU (16GB), 24 GiB VRAM
- CPU: Intel(R) Core(TM) Ultra 7 255H (16 cores, 16 threads); installed RAM: 31.4 GiB; storage: NVMe WD PC SN5000S SDEQNSJ-512G-1002 SSD/NVMe
- OS: Windows 11 (10.0.26300); GPU driver: not read; CUDA (driver supports up to): not read
- Strata: project 0.1.78, commit not a git checkout; engine 0.1.89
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
| short chat | 57 (54-62) | 0 | 100 (100-100) | 9 | not measured | 19.7 (18.3-37.2) | 1.31 (1.25-1.43) |
| 4K prompt, fresh | 4020 (4020-4020) | 0 (0-0) | 24 cap | 3 | 260.6 (260.0-260.8) | not measured | 15.52 (15.50-15.55) |
| 16K prompt, fresh | 16058 (16058-16058) | 0 (0-0) | 24 cap | 3 | 263.2 (256.9-263.3) | not measured | 61.12 (61.10-62.58) |
| agent session, follow-up turns | 15160 (15150-15180) at the last turn | see below | up to 64 | 3 | see below | 19.2 (16.2-21.6) | 12.88 (7.63-19.47) |

Ranges are the lowest and highest of the runs; `Runs` counts requests that returned a token.

### Agent session (conversation cache)

Cache hit over the follow-up turns: 70.9 % (70.8-70.9); earlier-turn tokens read again per session: 1 (1-69) (earlier turns that the cache did not hold; the 14377 (14377-14379) new tokens of the files are read once); first turn (nothing cached) first token: 4.33 s (4.29-4.36). Corpus: `repo_docs` (0cd95d851493) [README.md, docs/HOW_IT_WORKS.md, docs/DETAILS.md, docs/INSTALL.md, docs/MODELS.md].

| Turn (run 1) | Prompt tokens | Reused | Read | Prompt tok/s | First token (s) | Decode tok/s |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 546 | 0 | 546 | 130.4 | 4.293 | 21.6 |
| 1 | 5247 | 559 | 4688 | 242.3 | 19.472 | 19.8 |
| 2 | 6781 | 5310 | 1471 | 194.6 | 7.675 | 16.9 |
| 3 | 10067 | 6838 | 3229 | 238.2 | 13.668 | 20.3 |
| 4 | 12187 | 10121 | 2066 | 213.9 | 9.765 | 18.0 |
| 5 | 15160 | 12236 | 2924 | 228.5 | 12.898 | 19.2 |

Per-request data: `results.json`. Engine log lines from the start: `engine-log-excerpt.txt` (when this run started the server).

## Correctness and limitations

Not measured: this is a speed suite. The conversation uses the model's own replies, so token counts differ a little between runs. Machine details come from the server, `nvidia-smi`/`rocm-smi` and the OS; background load is not recorded. Total time of the suite: 558 s.
