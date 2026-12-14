# Community benchmark on Intel(R) Arc(TM) 140T GPU (16GB)

Measured on 2026-12 with `tools/strata_bench.py` (suite 1, 3 runs per test, medians with ranges). Speeds are the engine's own timings; first-token times are measured by the client over HTTP. Speed only: no correctness check was run.

## Hardware and software

- GPU and VRAM: Intel(R) Arc(TM) 140T GPU (16GB), 22 GiB VRAM
- CPU: Intel(R) Core(TM) Ultra 7 255H (16 cores, 16 threads); installed RAM: 31.4 GiB; storage: NVMe SSD
- OS: Windows 11; GPU driver: not read; CUDA (driver supports up to): not read
- Strata: project 0.1.78, commit not a git checkout; engine 0.1.78
- Background workloads: not recorded (GPU power limit/draw read above)

## Model and configuration

- Model and quantization: qwen4-35b-a3b-ud-iq3_xxs
- Context: 32768 tokens; parallel slots: 1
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
| short chat | 57 (54-62) | 0 | 100 (100-100) | 9 | not measured | 19.3 (18.1-23.5) | 1.42 (1.31-1.54) |
| 4K prompt, fresh | 4020 (4020-4020) | 0 (0-0) | 24 cap | 3 | 193.6 (191.9-193.9) | not measured | 20.86 (20.83-21.04) |
| 16K prompt, fresh | 16058 (16058-16058) | 0 (0-0) | 24 cap | 3 | 196.7 (195.8-198.0) | not measured | 81.74 (81.19-82.11) |
| agent session, follow-up turns | 15951 (15933-15965) at the last turn | see below | up to 64 | 3 | see below | 19.7 (18.0-23.1) | 19.73 (10.59-35.63) |

Ranges are the lowest and highest of the runs; `Runs` counts requests that returned a token.

### Agent session (conversation cache)

Cache hit over the follow-up turns: 71.6 % (71.6-71.6); earlier-turn tokens read again per session: 1 (0-3) (earlier turns that the cache did not hold; the 15149 (15149-15151) new tokens of the files are read once); first turn (nothing cached) first token: 4.39 s (4.37-4.46). Corpus: `repo_docs` (4f4c1930c691) [README.md, docs/HOW_IT_WORKS.md, docs/DETAILS.md, docs/INSTALL.md, docs/MODELS.md].

| Turn (run 1) | Prompt tokens | Reused | Read | Prompt tok/s | First token (s) | Decode tok/s |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 546 | 0 | 546 | 127.5 | 4.374 | 18.3 |
| 1 | 6015 | 558 | 5457 | 160.9 | 34.005 | 20.7 |
| 2 | 7549 | 6079 | 1470 | 134.0 | 11.071 | 18.0 |
| 3 | 10842 | 7612 | 3230 | 154.0 | 21.057 | 19.5 |
| 4 | 12966 | 10899 | 2067 | 147.0 | 14.164 | 20.9 |
| 5 | 15951 | 13026 | 2925 | 146.5 | 20.06 | 22.0 |

Per-request data: `results.json`. Engine log lines from the start: `engine-log-excerpt.txt` (when this run started the server).

## Correctness and limitations

Not measured: this is a speed suite. The conversation uses the model's own replies, so token counts differ a little between runs. Machine details come from the server, `nvidia-smi`/`rocm-smi` and the OS; background load is not recorded. Total time of the suite: 752 s.
