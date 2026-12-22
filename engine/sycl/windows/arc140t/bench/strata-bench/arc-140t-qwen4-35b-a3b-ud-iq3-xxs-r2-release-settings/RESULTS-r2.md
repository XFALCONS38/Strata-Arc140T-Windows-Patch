# Release arc140t-engine-0.1.78-r2: results with the release defaults

All runs on one laptop: Core Ultra 7 255H, Arc 140T, 32 GB, Windows 11. Engine: the r2 release package. Settings: the
release's `launcher\settings.ini` (hc_q8 on, gu_lanes 16, cache_vmm on, NIB4 on, context 65536, int8 KV, prefill_chunk
4096, vram_reserve_mib 768, thinking high, temperature 0.05). Single runs, with as few other apps open as possible to
keep conditions close to ideal (the browser chat itself stays open); the laptop was warm from earlier runs.

## 1. Three tasks in the browser chat (thinking high)

Each in a fresh chat at `http://127.0.0.1:8095/` after a one-line "hi" warm-up. Prompts: a 320-record shipment ledger
with 5 questions (17,957 tokens), a logic puzzle, and a Python cache class checked with a 16-case unit test.

| Task | 0.1.78 release | r2 | Writing speed, 0.1.78 -> r2 |
| --- | --- | --- | ---: |
| 320-record ledger, 5 questions (17,957-token prompt) | 3/5 correct, 11,191 tokens, prompt read in 110 s (163 tok/s) | 5/5 correct, 6,981 tokens, prompt read in 78 s (230 tok/s), thinking 295 s | 21.0 -> 23.5 tok/s (+12%) |
| Logic puzzle | correct, 3,019 tokens | correct, 4,903 tokens, thinking 166 s | 20.7 -> 22.4 tok/s (+8%) |
| Python cache class | 16 of 16 unit tests pass, 7,629 tokens | 16 of 16 unit tests pass, 5,602 tokens, thinking 218 s | 20.9 -> 22.0 tok/s (+5%) |

The 0.1.78 column: the same three prompts on the 0.1.78 release package the same day, each in a fresh chat with thinking high, sent by a test script through the API, with 0.1.78's own launcher defaults (temperature 0.3, repetition penalty 1.05, context 32768, 512-token prompt chunks); speeds from the engine log. Single runs: which answers come out right and how many tokens the model thinks vary a lot between runs of the same prompt (in an earlier r2 round the same day the code task failed 6 of 16 tests), so compare the speeds; the writing speed stays at 21-23.5 tok/s on r2.

How long the model thinks varies a lot between runs of the same prompt, and so does the total time. In an earlier round
the same day (a start that read prompts in 1024-token chunks, see `vram_reserve_mib` in settings.ini): ledger 5/5 (6,669
tokens, 23.3 tok/s, prompt read in 91 s), puzzle correct (3,354 tokens, 20.8 tok/s), code 10 of 16 tests (3,428 tokens,
21.6 tok/s: its eviction loop counted the new entry's weight twice).

## 2. Summary / code rewrite / story, greedy (the same method as the 0.1.78 numbers in ../../../README.md)

Temperature 0, top_k 1, thinking off, the same inputs (`bench_helpers.py --suite lookup` as of commit 0d4513943).

| Test | 0.1.78 | r2 | Change | Output |
| --- | ---: | ---: | ---: | --- |
| Summary (4,110-token prompt, 400 written) | 19.61 tok/s | 25.43 tok/s | +30% | |
| Code rewrite (1,773-token prompt, 700 written) | 32.28 tok/s | 36.53 tok/s | +13% | byte-identical to 0.1.78 (hash 41afbdf827) |
| Story (39-token prompt, 347 written) | 15.51 tok/s | 18.74 tok/s | +21% | |

The summary and story texts differ from 0.1.78's because hc_q8 (on by default in r2) changes the arithmetic slightly;
r2 gives the same texts on every run (hashes 676389339e / 0e87d8edc3 in two separate runs).

## 3. The same three inputs with the release's own settings (thinking on)

No sampling or thinking fields in the requests, so the server's defaults apply. Not the same text as section 2: most of
what is written is thinking, so these speeds are the engine's writing speed over thinking and answer together.

| Test | Tokens written | Writing speed | Time |
| --- | ---: | ---: | ---: |
| Summary | 1,517 | 25.85 tok/s | 78 s |
| Code rewrite | 1,919 | 34.84 tok/s | 65 s |
| Story | 2,919 | 23.62 tok/s | 125 s |

## 4. Strata's own benchmark

`tools/strata_bench.py` suite 1 against the 0.1.78 results: see `README.md` in this folder (prompt reading 4K 193.6 ->
254.9 tok/s, 16K 196.7 -> 259.8 tok/s; chat writing 19.3 -> 20.1 tok/s; agent writing 19.7 -> 21.0 tok/s).

## Prompt chunk size

`vram_reserve_mib = 768` leaves GPU memory for 4096-token prompt chunks on most starts. When it is not enough (more free
RAM at start means more experts converted to 4 bits, and those take GPU memory too), the engine picks a smaller chunk by
itself and logs it; the answers are the same and only prompt reading is slower (about 230 tok/s with 4096 chunks, about
200 with 1024, on the 18K-token ledger prompt). In these runs: section 1 read with 4096-token chunks; sections 2 and 3
with 1024 (their speeds are writing speeds, which the chunk size does not change).
