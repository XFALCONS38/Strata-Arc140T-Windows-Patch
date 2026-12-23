# Release r3 (engine 0.1.89 + Arc 140T patch, DFlash2 drafting): results against every earlier build

All runs on one laptop: Core Ultra 7 255H, Arc 140T, 32 GB, Windows 11, with as few other apps open as possible. Single
runs unless a range is given. **Bold** = the best value in the row (fastest speed, shortest time). Percentages compare
r3 with r2 (the previous release) and with 0.1.78 (the release before it); for times, negative is better.

The builds compared:

| Name | What it is |
| --- | --- |
| 0.1.78 | the 0.1.78 release package, its own launcher defaults |
| r2 | the previous release (engine 0.1.78 + Arc 140T patch: NIB4, 4096-token chunks), MTP drafting |
| Port + MTP | upstream engine 0.1.89 with the Arc 140T patch ported onto it, MTP drafting |
| DFlash2, no fix | the port with the DFlash2 drafter, upstream's drafter updates (prompt reading slows down after the first answer) |
| **r3** | the port with DFlash2 and the fix (`STRATA_DF2_SKIP_AT=7`, the new default), 16-bit drafter K/V ring |

Intermediate fix stages (`SKIP=4`, `SKIP_AT=4`, `SKIP_AT=6`) are listed where they were measured, to show what each step changed.

## 1. Three tasks in the browser chat (thinking high)

The same three prompts as in the r2 results: a 320-record shipment ledger with 5 questions (17,957-token prompt), a logic
puzzle, and a Python cache class checked with a 16-case unit test. Speeds and times from the engine log; "reading" is the
prompt read, "writing" is thinking + answer. How long the model thinks varies 2-3x between runs of the same prompt, so the
end-to-end time mostly follows the token count; section 1d compares the builds at equal length.

### 1a. Ledger (5 questions)

| Build | Reading | Writing speed | Tokens written | Total wait | Correct |
| --- | ---: | ---: | ---: | ---: | :---: |
| 0.1.78 | 109.8 s | 21.0 tok/s | 11,131 | 640 s | 3/5 |
| r2 | 77.8 s | 23.5 tok/s | 6,981 | 374 s | 5/5 |
| Port + MTP | 69.5 s | 24.1 tok/s | 9,790 | 475 s | not recorded |
| DFlash2, no fix (2nd message of a chat) | 123.2 s | 32.7 tok/s | 7,546 | 354 s | not recorded |
| DFlash2, no fix (3rd message of a chat) | 124.7 s | 31.8 tok/s | 10,455 | 454 s | 5/5 |
| `SKIP=4` (run 1 / run 2) | **68.1 s** / 69.1 s | 32.4 / 32.9 tok/s | 9,782 / 10,430 | 370 / 386 s | 4/5 / 5/5 |
| `SKIP_AT=4` | 75.0 s | **33.0 tok/s** | 9,183 | 354 s | 5/5 |
| `SKIP_AT=6` | 75.4 s | 31.0 tok/s | 10,820 | 424 s | 5/5 |
| **r3** (3rd message of a chat) | 70.3 s | 31.6 tok/s | 8,204 | **330 s** | **5/5** |
| r3 vs r2 | -9.6% | **+34.5%** | | -11.9% | |
| r3 vs 0.1.78 | -36.0% | **+50.5%** | | -48.5% | |

### 1b. Logic puzzle

| Build | Reading | Writing speed | Tokens written | Total wait | Correct |
| --- | ---: | ---: | ---: | ---: | :---: |
| 0.1.78 | 2.3 s | 20.7 tok/s | 3,019 | 148 s | yes |
| r2 | 2.5 s | 22.4 tok/s | 4,903 | 221 s | yes |
| Port + MTP | 2.7 s | 16.9 tok/s | 4,766 | 286 s | not recorded |
| DFlash2, no fix (two runs) | 5.0 / 4.7 s | 25.7 / 24.5 tok/s | 7,164 / 9,525 | 284 / 393 s | not recorded / yes |
| `SKIP=4` (three runs) | **2.2** / 2.3 / 2.4 s | 21.1 / **26.2** / 25.9 tok/s | 8,972 / 5,527 / 6,181 | 428 / 214 / 241 s | no / no / yes |
| `SKIP_AT=4` | 2.5 s | 24.7 tok/s | 6,133 | 251 s | yes |
| `SKIP_AT=6` | 2.7 s | 26.0 tok/s | 3,426 | **134 s** | yes |
| **r3** | 2.5 s | 25.7 tok/s | 3,783 | 150 s | **yes** |
| r3 vs r2 | 0% | **+14.7%** | | -32.3% | |
| r3 vs 0.1.78 | +8.7% | **+24.2%** | | +1.4% | |

The two `SKIP=4` misses had the right reasoning and then copied it into the final table wrongly; the drafter cannot cause
that (see "Answers" below), and the same kind of slip happens on every build (0.1.78's ledger 3/5, an r2 code run at 10/16).

### 1c. Python cache class (16 unit tests)

| Build | Reading | Writing speed | Tokens written | Total wait | Tests passed |
| --- | ---: | ---: | ---: | ---: | :---: |
| 0.1.78 | **2.8 s** | 20.9 tok/s | 7,629 | 367 s | 16/16 |
| r2 | 3.2 s | 22.0 tok/s | 5,602 | 258 s | 16/16 |
| Port + MTP | 2.9 s | 20.5 tok/s | 3,443 | **171 s** | not recorded |
| DFlash2, no fix | 5.7 s | 24.6 tok/s | 4,508 | 189 s | not recorded |
| `SKIP=4` | **2.8 s** | 24.4 tok/s | 5,666 | 235 s | 16/16 |
| `SKIP_AT=4` / `SKIP_AT=6` | 3.2 / 3.3 s | **25.9** / **25.9** tok/s | 5,842 / 5,418 | 229 / 213 s | 16/16 / 16/16 |
| **r3** | 3.1 s | 24.4 tok/s | 7,562 | 313 s | **16/16** |
| r3 vs r2 | -3.1% | **+10.9%** | | +21.3% (wrote 35% more) | |
| r3 vs 0.1.78 | +10.7% | **+16.7%** | | -14.8% | |

### 1d. The same tasks at equal thinking length

Total wait = measured reading time + a fixed number of tokens at the measured writing speed. This removes the run-to-run
difference in how long the model thinks and shows what the engine itself changes.

| Build | Ledger, 8,000 tokens | Puzzle, 5,000 tokens | Code, 5,600 tokens |
| --- | ---: | ---: | ---: |
| 0.1.78 | 490.8 s | 243.9 s | 270.7 s |
| r2 | 418.2 s | 225.7 s | 257.8 s |
| Port + MTP | 401.5 s | 298.6 s | 276.1 s |
| DFlash2, no fix (3rd message) | 376.3 s | 199.6 s | 233.3 s |
| **r3** | **323.5 s** | **197.1 s** | **232.6 s** |
| r3 vs r2 | **-22.7%** | **-12.7%** | **-9.8%** |
| r3 vs 0.1.78 | **-34.1%** | **-19.2%** | **-14.1%** |

## 2. Strata's own benchmark (`tools/strata_bench.py`, suite 1)

Full r3 report: `README.md` in this folder. Short chat and agent turns write only 64-100 tokens, too few for the drafter to
make a difference; their writing speeds are within run-to-run noise of each other.

| Test | 0.1.78 | r2 | Port + MTP | DFlash2, no fix | **r3** | r3 vs r2 | r3 vs 0.1.78 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Short chat, writing | 19.3 tok/s | 20.1 | **21.0** | 20.0 | 19.7 | -2.0% | +2.1% |
| Short chat, first token | 1.42 s | 1.45 | 1.46 | **1.30** | 1.31 | -9.7% | -7.7% |
| 4K prompt, reading | 193.6 tok/s | 254.9 | 259.7 | 140.7 | **260.6** | +2.2% | **+34.6%** |
| 4K prompt, first token | 20.86 s | 15.85 | 15.57 | 28.65 | **15.52** | -2.1% | **-25.6%** |
| 16K prompt, reading | 196.7 tok/s | 259.8 | **266.4** | 149.3 | 263.2 | +1.3% | **+33.8%** |
| 16K prompt, first token | 81.74 s | 61.92 | **60.37** | 107.67 | 61.12 | -1.3% | **-25.2%** |
| Agent, first token per follow-up turn (median) | 19.73 s | 14.14 | **12.80** | 23.33 | 12.88 | **-8.9%** | **-34.7%** |
| Agent, first turn (546 tokens), first token | - | **4.32 s** | 4.36 | 9.21 | 4.33 | +0.2% | - |
| Agent, writing | 19.7 tok/s | **21.0** | 20.6 | 20.0 | 19.2 | -8.6% | -2.5% |

### Agent session turn by turn (reading speed of the new tokens)

This is where the fix shows most: before it, every prompt after the first answer was read about 45% slower.

| Turn (new tokens) | r2 | Port + MTP | DFlash2, no fix | `SKIP_AT=4` | **r3** | r3 vs r2 | r3 vs no fix |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 (546) | 128.5 | 128.7 | 59.8 | 83.4 | **130.4** | +1.5% | +118% |
| 1 (4,688) | 212.6 | 242.2 | 130.3 | 211.9 | **242.3** | +14.0% | +86% |
| 2 (1,471) | 190.7 | **196.1** | 98.5 | 118.7 | 194.6 | +2.0% | +98% |
| 3 (3,229) | 211.5 | **240.3** | 130.9 | 233.8 | 238.2 | +12.6% | +82% |
| 4 (2,066) | 209.9 | **218.7** | 114.0 | 132.3 | 213.9 | +1.9% | +88% |
| 5 (2,924) | 212.2 | 228.1 | 125.9 | **228.7** | 228.5 | +7.7% | +81% |

## 3. Summary / code rewrite / story

The same inputs as the r2 results (`bench_helpers.py --suite lookup`, commit 0d4513943). r3: mean of two runs.

### 3a. Greedy (temperature 0, thinking off)

| Test | 0.1.78 | r2 | Port + MTP | DFlash2, no fix | **r3** | r3 vs r2 | r3 vs 0.1.78 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Summary (4,110-token prompt, 400 written) | 19.61 tok/s | 25.43 | **26.81** | 26.29 | 25.65 | +0.9% | **+30.8%** |
| Code rewrite (1,773-token prompt, 700 written) | 32.28 tok/s | 36.53 | 34.85 | 38.29 | **41.05** | **+12.4%** | **+27.2%** |
| Story (39-token prompt, about 300 written) | 15.51 tok/s | **18.74** | 17.58 | 16.62 | 16.75 | -10.6% | +8.0% |

### 3b. The release's own settings (thinking on)

| Test | r2 | DFlash2, no fix | **r3** | r3 vs r2 |
| --- | ---: | ---: | ---: | ---: |
| Summary | 25.85 tok/s | **27.25** | 26.10 | +1.0% |
| Code rewrite | 34.84 tok/s | **39.62** | 39.45 | **+13.2%** |
| Story | 23.62 tok/s | 27.46 | **28.25** | **+19.6%** |

Short prompts with short answers (the greedy story) gain least: the drafter needs a few rounds to warm up, and 302 tokens
is only a few dozen rounds. Long answers, which are most of real use with thinking on, gain most.

## 4. The drafter fix, step by step

Same 4K prompt sent three times in a row (reading tok/s), and the 1,773-token code-rewrite prompt:

| Build | 4K, 1st | 4K, 2nd | 4K, 3rd | 1,773-token prompt |
| --- | ---: | ---: | ---: | ---: |
| Port + MTP | 225 | 241 | 246 | - |
| DFlash2, no fix | 252 | 135 | 135 | - |
| `SKIP_AT=2` (prompt tail) | 185 | 123 | 119 | - |
| `SKIP_AT=8` (lookup round) | 193 | 130 | 133 | - |
| `SKIP_AT=4` (end of answer) | 246 | 259 | 262 | 133 |
| `SKIP_AT=6` (+ prompt tail) | - | - | - | 132 |
| **r3** (`SKIP_AT=7`, + prompt chunks) | - | - | - | **224-230** |

- The request-end update (bit 4) is what slowed every later prompt read: after it, all prompt-reading GPU kernels ran about
  1.5x slower (VTune: they fetched from memory instead of cache and stalled), until the engine restarted.
- The prompt-chunk update (bit 1) cost about 5.5 s on prompts of 0.5-2K new tokens.
- With all three skipped, the drafter learns only from its own draft rounds. Its acceptance stayed the same
  (r3: 88% / 84% / 83% on ledger / puzzle / code; with the updates on: 85-90%).

## Answers

The drafter never changes the answers. After every check window the main model picks each token itself (sampled with
a seed tied to the token's position, or greedy), and a drafted token is kept only when it is exactly that token; the
drafter decides only how many tokens get checked at once. In greedy tests DFlash2's output was byte-identical to MTP's.
Across all DFlash2 runs of the three browser tasks: ledger fully correct in 5 of 6, puzzle in 5 of 7, code 4 of 4; r3's
own round: 3 of 3.
