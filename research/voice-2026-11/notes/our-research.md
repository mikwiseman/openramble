# Speech model training plan: what our earlier research measured, and what training can and cannot fix

I only read files. Nothing was built, run as a benchmark, or changed. I did run small Python scripts that only read files: they parsed GGUF headers, opened the committed `.observations.jsonl.gz` archives, counted Cyrillic decodes in `~/.openramble/lang-bug`, and ran the existing read-only `~/.openramble/hebrew/fleurs/score.py`. Every number below that I computed this way is marked **[computed now]**. Everything else is quoted from the file and line given.

## Before the answers: missing files and wrong paths

- **Two memory notes are missing.** `transcription-stall-root-causes.md` and `openramble-language-flip.md` do not exist in `/Users/mikwiseman/.claude/projects/-Users-mikwiseman-Documents-Code-openramble/memory/`, although `MEMORY.md` lines 6 and 13 link to them. I rebuilt the language-flip findings from the commit, the code and the release notes listed in section 1.
- **There is no `tools/` folder at the repository root.** `row8_convert.py`, `parity.py`, `gguf_ls.py` and `cmp_dumps.py` are in `/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/tools/`.
- **`/Users/mikwiseman/Documents/Code/openramble/research/hebrew-2026-11/` holds only 13 PNG screenshots.** It has no text.
- **The term-biasing write-up is only on a branch.** On main, `/Users/mikwiseman/Documents/Code/openramble/research/term-biasing-2026-10/` holds only `corpus.json`, `fixtures.json` and `vocabulary.txt`. `PREREGISTRATION.md`, `REPORT.md`, `tune.py` and the tuning JSONs exist only on branch `claude/term-biasing`. I read them with `git show`.
- **The scorecard's default input folder is gone.** `~/Library/Caches/OpenRambleScorecard` does not exist on this Mac. A new one was prepared today at `/Users/mikwiseman/.openramble/voice/scorecard-root` (details in section 8).

---

## 1. Mixed Russian and English

### What the "alternating hour" file is

- It is built by `/Users/mikwiseman/Documents/Code/openramble/research/product-benchmark-2026-10/scripts/prepare-handy-benchmark.py`, lines 61-76.
- It strings together whole FLEURS test utterances, one Russian then one English, each from a different speaker. Between them is 0.5 s of digital silence (`b'\0'*16000`). Three lengths exist: 60 s, 600 s and 3,540 s.
- So each language switch happens between sentences. It is not a switch inside a sentence.
- The October 9 benchmark explicitly did not diagnose the cause. `/Users/mikwiseman/Documents/Code/openramble/research/product-benchmark-2026-10/README.md` lines 65-69: "does not identify whether the cause is the model, segmentation, word timing, or joining".

### The numbers: the 39% in the plan is the old figure; the app now gets 22%

WER and deleted-word rate on `mixed-3540s`, from `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/results/<candidate>.json`, key `metrics.hour`:

| Setup | WER | Deleted |
|---|---:|---:|
| v3, 0.32.0, whole file | 39.07% | 33.80% |
| Ultra Q8, runtime 0.4.0 | 39.79% | 35.82% |
| 0.34.0 (Ultra Q4_K_M on runtime 0.2.0, 30 s chunks plus 2 s context) | 39.43% | 34.46% |
| 0.35.0 (runtime 0.4.1, 25 s chunks) | 39.44% | 35.53% |
| No overlap, 29 s chunks | 28.48% | 23.33% |
| Fork, 60 s chunks, no overlap | 27.57% | 22.40% |
| **Shipped today: the server's planner, 20 s pieces, no overlap** (`fork-plan20-shipped.json`) | **22.09%** | **16.66%** |
| Whisper Turbo | 64.68% | 29.25% |
| Nemotron 3.5 | 46.80% | 37.36% |

- The shipped setup on the shorter mixed files: 600 s gives 17.59% WER (13.34% deleted); 60 s gives 13.97% (11.76% deleted).
- `PLAN.md` lines 83-84 quote 39%. That is the pre-planner number. The configuration the app ships measures **22.09%** (`/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/HYPOTHESES.md` lines 988-1012).

### What has been diagnosed

**The model picks one language for each decode.**
- `/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Sources/LocalASR/TranscribeCppAdapter.swift` lines 241-245: English inside a Russian-dominant take is written in Cyrillic, and Russian inside an English-dominant take "is dropped without a trace".
- `/Users/mikwiseman/Documents/Code/openramble/docs/release-notes/0.24.4.md` lines 9-13 says "Two seconds of the other language is enough to tip it". I found no measurement behind that sentence.

**Where the audio is cut matters a lot, through the model.**
- `HYPOTHESES.md` lines 490-495 (H16d): the mixed files' losses moved by up to 75 of about 2,200 words "with no change in the seams, since the model drops one of the two languages".
- Lines 906-908 (H16c): "every setup loses about two thousand words of the minority language".
- Lines 939-941 (H16d result): with no overlap, the mixed files improve by about 11 points, because "2 s of the neighbouring utterance … pulled its single language toward the neighbour's".
- Lines 1005-1007 (H16f): "20 s pieces without context are short enough that the model keeps each speaker's language."

**Joining pieces is a separate fault.** Overlap seams lost English words (lines 914-918). The losses on the mixed files are language drops, not seam losses (lines 490-495).

**There is no language detection to fix.**
- The model has no language input or output. Setting `language` to `en`, `ru` or automatic gives byte-identical transcripts, and an unknown code fails the run (adapter lines 233-239; `/Users/mikwiseman/Documents/Code/openramble/docs/release-notes/0.24.4.md` line 7).
- `transcribe_detected_language` returned an empty string on runtime 0.2.0 (adapter lines 265-270).
- NVIDIA closed NeMo issue #14799 with "parakeet-v3 model doesn't receive or output language id" (adapter lines 259-260).

**Which language is lost: English. [computed now]** I counted Cyrillic and Latin words in the committed transcripts of `mixed-3540s`. The reference has 3,064 Cyrillic and 3,461 Latin words.

| Setup | Cyrillic words out | Latin words out | Share of English kept |
|---|---:|---:|---:|
| Ultra Q8, whole file | 3,103 | 1,101 | 32% |
| v3, 0.32.0 | 2,685 | 1,670 | 48% |
| Shipped planner | 3,131 | 2,328 | 67% |
| Whisper | 4,396 | 316 | English written in Cyrillic rather than dropped |

Russian survives intact. FLEURS utterances are about 10 s long, so most 20 s pieces still contain both languages, and in each one the model keeps Russian and drops English.

**Short pieces have a cost in Russian.**
- `HYPOTHESES.md` lines 1007-1012: the Russian hour is 0.65 points worse, and the 72 s and 120 s Russian takes are 2.5 and 1.7 points worse.
- `/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Tests/DictationEndToEndTests/FileQualityTests.swift` lines 25-28: Russian pieces that short write English terms in Cyrillic ("гетхаб", "пулл реквест"), 32 errors against 30.

**Not found:** any experiment that separates the encoder from the decoder or predictor as the source of the one-language choice. The plan's free decoder-only experiment would be the first such test.

### Wrong-language and wrong-script findings

The memory note is missing, so here are the sources it summarised.

**Commit `95beeb46`** (v0.25.1, 28 August 2026):
- A 10.9 s English dictation came back in Cyrillic.
- Across 79 end points of that recording, 17 flip, while the whole recording decodes correctly. Streaming had cut it at 8.4 s, inside a flip cluster.
- Handy, given the same GGUF at the same quantization, returns the identical Cyrillic.
- "an F16 build flips at 18 of the same 79 boundaries against Q8's 17".
- The fix was to raise the segment floor from 4 s to 15 s.

**The adapter** (`TranscribeCppAdapter.swift` lines 247-263):
- Smaller decodes make a flip more likely.
- Run parameters, KV cache type, thread count, timestamp mode and backend were all tried, and none moved it.
- The same story is told to users in `/Users/mikwiseman/Documents/Code/openramble/docs/release-notes/0.25.1.md` lines 7-15.

**A remedy that was never adopted. [computed now]** Counts of Cyrillic-majority decodes in `/Users/mikwiseman/.openramble/lang-bug/`:

| Folder | Without padding | With padding |
|---|---:|---:|
| `fine/` (the 79-point sweep) | 17 of 79 (`raw.txt`) | 0 of 79 (`pad.txt`; `fixed.txt` also 0) |
| `fine/f16.txt` (F16 model, no padding) | 18 of 79 | — |
| `rate/` | 1 of 90 | 0 of 90 |
| `padtest/` | 1 of 17 | 0 of 17 |

- `/Users/mikwiseman/.openramble/lang-bug/adapter.padded` adds 0.25 s of silence at both ends (`requiredSampleRate / 4`) and says "With this padding, none of the 79 did".
- It was never committed: `git log --all -S edgePaddingSamples` finds nothing.
- Why it was not adopted: not found.

**On the scorecard:**
- v3 writes 20 of 199 private clips in Cyrillic (sweep 17, varied 1, perturb 1, pieces 1) and 0 of 200 FLEURS clips (`/Users/mikwiseman/Documents/Code/openramble/research/scorecard/BASELINE.md` lines 55-60).
- Ultra writes 0 of 199, at every quantization and on every runtime.
- v3's 199 transcripts contain 738 Cyrillic letters; Ultra's contain none (`HYPOTHESES.md` lines 72-74).
- Q4_K_M on x86 wrote one Ukrainian sentence in Latin letters (`HYPOTHESES.md` lines 1086-1089).

### Is there any measurement of mixing inside one short take?

Only with synthetic macOS voices. No human recording exists.

- **The term corpus.** It has 30 Russian sentences in which English developer terms are said the Russian way (Milena voice). Russian terms found in the test half:
  - v3: 0 of 34 (branch `claude/term-biasing`, `research/term-biasing-2026-10/REPORT.md`, results table)
  - Ultra: 1 of 34 (`/Users/mikwiseman/Documents/Code/openramble/research/polish-loop-2026-11/LEDGER.md` line 152)
  - Our engine: 3 of 34 (`/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/LEDGER.md` line 468)
- **`/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Tests/DictationEndToEndTests/TermDictionaryEndToEndTests.swift`.** Eleven Russian phrases with English terms. After the text dictionary, 22 of 24 terms arrive in Latin (`/Users/mikwiseman/Documents/Code/openramble/docs/benchmarks.md` lines 361-366). The model writes "Дакары" for Docker, "Кюберниц" for Kubernetes and "центре" for Sentry (test lines 60-75).
- **`FileQualityTests.swift` lines 9-28.** A Russian phrase containing GitHub, pull request, deploy and production, repeated four times: 30 errors whole-file against 32 in 20 s pieces. An earlier run with v3 gave 37 against 39 errors on a 109-word mixed reference (`/Users/mikwiseman/Documents/Code/openramble/docs/long-dictation-0.31.2.md` lines 52-55).
- **The scorecard's `code-switch` hook has no data.** `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/README.md` line 133 defines it; every result reports `no-data`; `~/.openramble/scorecard/suites` does not exist.

---

## 2. Per-language and per-model accuracy

### How it is scored

- **Normalization:** NFC, lower case, ё becomes е, runs of letters and digits only, punctuation removed, numerals not expanded. jiwer 4.0.0 aligns the words. Sources: `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/README.md` line 29 and `/Users/mikwiseman/Documents/Code/openramble/scripts/scorecard/scorecard.py` lines 58-63.
- **Confidence intervals:** paired bootstrap over utterances, 10,000 resamples, seed 20261019 (`/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/PREREGISTRATION.md` lines 66-69).
- **Two different scorers are in use.** The own-engine, polish-loop and iOS numbers use `parity.py` (NFKC, apostrophes kept). It counts 14,481 English and 15,105 Russian words, where the scorecard counts 14,573 and 15,098. Do not mix the two.
- **Upstream numbers are not comparable.** "only the differences here are comparable" (`/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/README.md` lines 89-92).

### Scorecard table

Source: `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/results/*.json`. "Frozen" means the 100 English plus 100 Russian files. "Full" means all 1,422 FLEURS English and Russian test utterances. The six takes are pooled over 896 reference words [computed now].

**v3 Q8_0, OpenRamble 0.32.0 (runtime 0.2.3); identical on runtime 0.4.0 except where noted**
- Frozen EN / RU: 5.57% / 5.95%
- Full EN / RU: 5.45% / 5.57%, pooled 5.51% (runtime 0.4.0: 5.45% / 5.56%)
- Punctuation micro F1, full EN / RU: 80.89% / 90.77% (frozen: 84.67% / 89.58%)
- Capitalization F1, full EN / RU: 91.42% / 90.88% (frozen: 93.26% / 93.14%)
- Six takes: 6.03% WER, 1.45% deleted
- Hour, English: 9.76% WER, 4.80% deleted. Hour, Russian: 6.49% WER, 1.71% deleted
- Invented words on noise: 0. Wrong script, private clips: 20 of 199
- Warm short takes, p50 / p95: 73 / 122 ms on 0.32.0; 78 / 132 ms on 0.4.0
- Model file: 739,508,576 bytes

**Ultra Q8_0, runtime 0.4.0**
- Frozen EN / RU: 5.05% / 5.37%
- Full EN / RU: 4.91% / 4.64%, pooled 4.78%
- Punctuation, full: 83.28% / 92.62% (frozen: 87.66% / 91.20%)
- Capitalization, full: 92.85% / 92.83% (frozen: 94.35% / 94.61%)
- Six takes: 5.02% WER, 0.78% deleted
- Hour, English: 7.44% WER, 2.97% deleted. Hour, Russian: 5.24%, 0.79% deleted
- Invented words: 0. Wrong script: 0
- Warm short takes: 75 / 125 ms
- Model file: 740,363,168 bytes

**Ultra Q5_K_M, runtime 0.4.0**
- Full EN / RU: 4.82% / 4.72%, pooled 4.77%
- Punctuation, full: 83.05% / 92.70%. Capitalization, full: 92.82% / 92.92%
- Hour, English: 7.43%, 2.97% deleted. Hour, Russian: 5.28%, 0.79% deleted
- Invented words: 0. Wrong script: 0
- Model file: 549,800,864 bytes

**Ultra Q4_K_M, runtime 0.4.0**
- Full EN / RU: 4.86% / 4.84%, pooled 4.85%
- Punctuation, full: 82.81% / 92.12%. Capitalization, full: 92.68% / 92.76%
- Hour, English: 7.27%, 2.71% deleted. Hour, Russian: 5.58%, 0.85% deleted
- Invented words: 0. Wrong script: 0
- Model file: 486,280,096 bytes

**Ultra Q4_K_M, runtime 0.4.1** (gives the same text as upstream main `db678a03`)
- Frozen EN / RU: 4.82% / 5.31%
- Full EN / RU: 4.86% / 4.84%, pooled 4.85%
- Punctuation, frozen: 87.66% / 91.40%. Capitalization, frozen: 94.55% / 95.10%
- Six takes: 5.13% WER, 0.67% deleted
- Hour, English: 7.27%, 2.71% deleted. Hour, Russian: 5.58%, 0.85% deleted
- Invented words: 0. Wrong script: 0
- Warm short takes: 80 / 134 ms. Peak memory: 346 MB

**Ultra Q4_K_M as the 0.34.0 app ran it** (runtime 0.2.0)
- Frozen EN / RU: 5.05% / 6.06%
- Full EN / RU: 5.06% / 5.54%, pooled 5.31%
- Punctuation, full: 82.76% / 91.73%
- Six takes: 5.36% WER, 0.78% deleted
- Hour, English: 5.34%, 0.88% deleted. Hour, Russian: 6.40%, 0.85% deleted
- Invented words: 0. Wrong script: 0

**Shipped today: the fork with the server's 20 s planner** (`fork-plan20-shipped`)
- FLEURS is not re-run. Every FLEURS clip is under 20 s, so the text equals runtime 0.4.1's (`HYPOTHESES.md` lines 1025-1027).
- Six takes: 5.69% WER, 0.89% deleted
- Hour, English: 5.43%, 0.88% deleted. Hour, Russian: 6.14%, 1.04% deleted

**Nemotron 3.5 streaming, 0.6B, Q8**
- Frozen EN / RU: 10.29% / 14.08%
- Full EN / RU: 11.42% / 12.39%, pooled 11.91%
- Punctuation, full: 77.95% / 85.33%. Capitalization, full: 89.03% / 88.40%
- Six takes: 12.83% WER, 5.02% deleted
- Hour, English: 10.59%, 3.21% deleted. Hour, Russian: 13.39%, 1.08% deleted
- Invented words: 0. Wrong script: 0
- Warm short takes: 144 / 242 ms
- Model file: 751,094,240 bytes

**Whisper large-v3-turbo, F16** (whisper.cpp 1.9.5, beam 5, automatic language)
- Frozen EN / RU: 5.10% / 5.15%. Full FLEURS: not run
- Punctuation, frozen: 84.73% / 89.71%. Capitalization, frozen: 93.88% / 92.80%
- Six takes: 13.50% WER, 6.03% deleted. The 37 s English take alone: 65.79% WER with 46 deleted words
- Hour, English: 24.05%, 4.13% deleted. Hour, Russian: 6.47%, 1.52% deleted
- Invented words: 19, on 6 of the 11 noise clips. Wrong script: 0
- Warm latency: not measurable (no persistent mode). Whole process, p50 / p95: 1.666 / 2.135 s
- Model file: 1,624,555,275 bytes

The individual long takes for each candidate are in the same JSON files under `metrics.long_takes`.

### Other numbers

- **v3, joint output layer in F32, F16 and Q8:** full FLEURS pooled 5.51%, 5.50% and 5.49% (results `v3-joint-*.json`).
- **Handy 0.9.8 with the same v3 Q8 file:** identical 5.57% / 5.95%. All 12 hour-file attempts failed with a Metal allocation error. Mixed 1 minute: 42.65%; mixed 10 minutes: 72.96% (`/Users/mikwiseman/Documents/Code/openramble/research/product-benchmark-2026-10/README.md` lines 29-35 and 59-67).
- **Superwhisper (local Whisper Turbo):** Russian 5.42%, English 5.94% (same README, lines 29-34).
- **Runtime spike** (`/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/RESULTS.md` lines 75-104). Sets: fleurs200 (the frozen 200) and long30 (15 English plus 15 Russian clips of 25.5 to 29.4 s). "Lost" means reference words in deleted runs of three or more.

  | Runtime | fleurs200 EN / RU | long30 EN / RU | Lost, fleurs200 / long30 | Median per file, fleurs200 |
  |---|---|---|---|---:|
  | transcribe.cpp Metal, Q4_K_M | 5.47 / 5.53 | 5.53 / 5.11 | 0 / 0 | 0.112 s |
  | transcribe.cpp CPU | 5.57 / 5.42 | 5.87 / 4.96 | 0 / 0 | 0.470 s |
  | sherpa-onnx, third-party int8 Ultra | 7.72 / 7.86 | 10.38 / 6.72 | 11 / 19 | 0.225 s |
  | parakeet-mlx, fp16 (Ultra's exact weights) | 5.47 / 6.75 | 9.48 / 5.11 | 0 / 3 | 0.150 s |
  | FluidAudio, Neural Engine, int8 encoder | 5.19 / 6.32 | 7.56 / 4.82 | 0 / 13 | 0.056 s |

  The Metal row is the same model as the scorecard's 4.82% English, yet scores 5.47%. I found no explanation for the gap.
- **Polish loop, fork, Ultra Q4_K_M, `parity.py` scoring:** first 200 clips per language: English 4.79% (203 of 4,238 words), Russian 5.01% (190 of 3,791) (`LEDGER.md` lines 50-53). All 1,422 clips: English 5.08% (735 of 14,481), Russian 4.87% (735 of 15,105) (lines 127-130).
- **Our engine, all 1,422 clips, 29,586 words** (`/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/LEDGER.md`):
  - P1 (lines 428-432): transcribe.cpp CPU 1,473 errors (4.98%); our engine 1,472 (English 4.99%, Russian 4.96%); transcribe.cpp Metal 1,470.
  - P3 on x86 (lines 829-834): transcribe.cpp Q8 1,440 (4.87%); engine Q8 1,437 (4.86%); engine Q4 1,472 (4.98%); transcribe.cpp Q4 1,489 (5.03%).
  - The iPhone build gives the Mac's 1,472, byte-identical (`/Users/mikwiseman/Documents/Code/openramble/research/ios-2026-11/README.md` lines 13-16).
- **H17, hosted x86 machines, scorecard scoring** (`HYPOTHESES.md` lines 1048-1060). Q8_0 against Q4_K_M:
  - Linux English 4.89% / 4.83%; Linux Russian 4.65% / 4.85%
  - Windows English 4.89% / 4.92%; Windows Russian 4.66% / 4.91%
  - German 4.47% / 4.47%; Spanish 3.04% / 3.04%; French 4.62% / 4.89%; Ukrainian 5.57% / 5.94%
  - All six languages pooled: 4.41% / 4.53%
- **Long synthetic takes from the 0.31.2 era (v3):** 3.40 to 3.86% WER with the Milena voice and 0 to 0.07% with Samantha, on takes of 241 to 909 s (`/Users/mikwiseman/Documents/Code/openramble/docs/long-dictation-0.31.2.md` lines 32-41).
- **Older Core ML era:** a static 7.5 s encoder took product-name audio from 16.04% to 30.19% WER. Nemotron on Core ML made 10 errors in 49 words against 4 for what shipped then (`/Users/mikwiseman/Documents/Code/openramble/research/asr-performance-2026-08/EXPERIMENTS.md` lines 156-158 and 458-460).
- **Upstream's published numbers** (different normalizer, CUDA; `/Users/mikwiseman/Documents/Code/transcribe.cpp/docs/models/parakeet-ultra.md`):
  - LibriSpeech test-clean (lines 58-65): F32, F16 and Q8_0 all 1.80%; Q6_K 1.81%; Q5_K_M 1.81%; Q4_K_M 1.82%. Moondream's own card reports 1.41% (line 77).
  - FLEURS with Q8_0 (lines 85-114): English 4.26%, Russian 5.63%, Ukrainian 5.71%.

### Confidence intervals that were reported

All are in `HYPOTHESES.md`; differences are in percentage points.

| Comparison | Difference | 95% interval | Lines |
|---|---:|---|---|
| Runtime 0.4.0 against 0.2.3 | −0.003 | −0.01 to 0.00 | 15-20 |
| Ultra against v3 | −0.74 | −0.91 to −0.56 | 58-68 |
| Nemotron against v3 | +6.40 | +5.80 to +7.02 | 58-68 |
| Joint layer in Q8_0 against F32 | −0.013 | −0.034 to +0.003 | 659-660 |
| Joint layer in F16 against F32 | −0.003 | no interval given | 660 |
| Phrase boosting, H4 | +0.071 | +0.010 to +0.137 | 102 |
| Phrase boosting, H4b | +0.044 | −0.007 to +0.097 | 122 |
| Phrase boosting, H4c | +0.047 | +0.014 to +0.091 | 133 |
| Ultra Q5_K_M against Q8_0 | −0.007 | −0.087 to +0.072 | 684-686 |
| Ultra Q4_K_M against Q8_0 | +0.071 | −0.040 to +0.183 | 684-686 |
| The 0.34.0 app's runtime 0.2.0 against 0.4.1 | −0.46 | −0.59 to −0.35 | 814 |

- For Q4_K_M against Q8_0, English is −0.06 and Russian +0.19 (lines 684-686).
- For runtime 0.2.0 against 0.4.1, English is −0.21 and Russian −0.71, both intervals below zero; 95 utterances got better and 6 worse (lines 814-815).
- The H17 table, lines 1050-1060, adds intervals per language and system.

### How punctuation and capitalization are scored

From `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/README.md` lines 56-67:
- The reference is the FLEURS raw transcription.
- Only commas, periods and question marks count. An exclamation mark and an ellipsis count as a period. A period or comma between two digits is part of a number.
- A reference word the output deleted counts its mark as missed. An inserted output word with a mark counts as a false alarm.
- Capitalization is compared only on words both sides recognized identically, and means the first letter is uppercase.

Caveats in the data:
- The frozen English 100 contains no question marks, so that F1 is empty.
- The comma is the weak mark. On full FLEURS English, comma F1 is 71.93% for Ultra Q8 and 70.85% for Q4_K_M; period F1 is about 94%.
- Punctuation and capitalization are gate 7 in model decisions (`PREREGISTRATION.md` lines 85-86) but are not gated in H17.
- FLEURS is read speech, not spontaneous dictation (scorecard README lines 154-161).

---

## 3. Quantization

### Metal (Apple silicon, what ships)
- H11 (`HYPOTHESES.md` lines 682-692):
  - Q5_K_M against Q8_0: −0.007 points (−0.087 to +0.072)
  - Q4_K_M against Q8_0: +0.071 points (−0.040 to +0.183)
  - Hour-file deleted words stay within 0.2 points
  - Warm p95 stays within 3% in every bucket
  - Decision: the Mac ships Q4_K_M
- Upstream on an M4 Max, Metal, an 11 s clip: Q8_0 53 ms, Q4_K_M 54 ms. On the CPU: 283 against 311 ms (`/Users/mikwiseman/Documents/Code/transcribe.cpp/docs/models/parakeet-ultra.md` lines 147-151).
- The voice-activity head stays F32 in every quantization, yet Q4_K_M produced 12 segments where F32 produced 11 on a 306 s file (same doc, lines 117-121).

### CPU on Arm (the M4's processor)
- H13 (lines 694-705): Ultra Q4_K_M took 1,705 ms against v3 Q8's 1,327 ms idle (1.29 times slower), and 2,998 against 2,305 ms under load.
- H13b (lines 707-716): Ultra Q8 took 1,305 against v3 Q8's 1,276 ms, 1.02 times. So Q4_K_M is the slow part on that processor, not Ultra.

### CPU on x86 (Windows and Linux)
- H17 (lines 1048-1125):
  - Q4_K_M is 14 to 21% faster on Linux and 25 to 27% faster on Windows.
  - It is less accurate: +0.074 points on Linux English and Russian (−0.037 to +0.191); +0.148 on Windows (+0.034 to +0.266); +0.118 over six languages (+0.055 to +0.182).
  - Per language: Russian +0.205, French +0.267, Ukrainian +0.362.
  - Of 123 extra errors, 99 are substitutions, mostly word endings and names.
  - It holds about 240 MB less memory.
  - Decision: Windows and Linux stay on Q8_0.
- H17b (Q5_K_M on x86, lines 626-639) was preregistered. **Its result was not found.**
- In our engine, Q4_K_M is 10 to 20% faster than Q8_0 on x86 and within 4% on Linux arm64 (`/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/LEDGER.md` lines 781-783).
- transcribe.cpp runs Q8 slower than Q4 on every x86 machine: for example 2,200 against 1,816 ms on Linux (same ledger, lines 718-727).

### F32 and F16
- Joint output layer (H8, `HYPOTHESES.md` lines 652-666): decoder time per file is 40.4 ms in F32, 30.0 ms in Q8_0 and 32.3 ms in F16. Q8_0 changes 11 of 1,422 transcripts; F16 changes 1.
- Half-precision weights barely speed up the decoder's per-step products (polish loop `LEDGER.md` lines 66-67).
- An F16 build of v3 flips language at 18 of 79 boundaries against Q8's 17 (commit `95beeb46`).
- **Not found:** an F32 or F16 Ultra GGUF scored on our scorecard.
- The closest data point is parakeet-mlx running Ultra's exact fp16 weights: 5.47% / 6.75% on fleurs200, but that mixes in another runtime.

### The 8-bit format with one scale per row (own-engine `LEDGER.md`)

**K8, lines 313-355 (speed of the multiply units on the M4 Pro):**
- The matrix unit (SME `smopa`) does 1,786 billion 8-bit multiply-adds a second on one thread.
- A NEON thread does 114 billion.
- The 8-bit matrix extension (`smmla`) does 98 billion, so it gives nothing here.
- Accelerate's single-precision `sgemm` does 1,146 billion.
- Keeping ggml's Q4_K arithmetic bit for bit on the matrix unit loses the gain, so the fast path needs 8-bit weights with one scale per row.

**E1, lines 885-925 (does the model keep its words in that layout?):**
- `row8_convert.py` rewrote every Q4_K and Q8_0 matrix of the Q4_K_M file. The weights moved by 0.74 to 2.87% of their size, 0.86% for the middle tensor.
- The result: 1,479 errors (5.00%), with English 740 and Russian 739, against 1,472 for the engine on Q4_K_M and 1,470 for Metal.
- English leans worse: of the 31 English clips whose error count changed, 23 got worse (about 0.1 point).
- The file was made from the 4-bit weights and carries their rounding too: "Made from full-precision weights it would likely do better." That was not tried, because no full-precision Ultra is on this Mac.
- The file is 740 MB, as large as Q8_0. Built when the model opens instead, it needs no download but about 250 MB more memory.

**K9, lines 927-977 (the kernel on the matrix unit):**
- It packs the weights into tiles of 16 rows by 4 columns.
- For an 8 s clip on eight threads of a busy Mac: NEON took 122 ms wall (107 ms encoder); the unit with one activation scale per 256 columns took 337 ms; the unit with one scale per frame took 93 ms (78 ms encoder).
- On a quieter Mac earlier, the first variant took 87 ms against NEON's 95 ms.

**E2 and E3, lines 979-1035 (words with the matrix unit):**
- One activation scale per 256 columns: 1,473 errors, only one more than NEON.
- One scale per frame: 1,489 errors (+0.06 points).
- One scale per 1,024 columns: 1,483 errors.

**The ceiling (lines 1008-1019).** The unit's share of an 8 s clip is 25 to 37 ms, and the rest of the encoder is about 40 ms, so the best case is about 65 to 80 ms. That is about Metal's 80 ms, not much faster. The Mac on Apple silicon keeps Metal.

### Would training with 8-bit weights in the loop help, and what would it have to match?

**What has been measured:**
- The row-scaled layout costs 7 errors in 29,586 words.
- The fast one-scale-per-frame activations cost 17.
- Q4_K_M against Q8_0 costs +0.07 to +0.15 points in English and Russian, and +0.2 to +0.36 points in Russian, French and Ukrainian.

**My inference, not a measurement:** quantization-aware training can recover at most these fractions of a point. Its main value would be making Q4 or the per-frame variant lossless. It would also not make the file smaller than what ships: the row-scaled file is 740 MB, while the Q4_K_M file the Mac ships is 486 MB. That contradicts the plan's "so the file gets smaller" (`PLAN.md` lines 85-86) unless a smaller packing is designed.

**The exact formats a trained model would have to match:**

1. **The shipped Q4_K_M file.** 703 tensors (`/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/candidates.md` lines 265-267, and confirmed [computed now] by reading the GGUF):

   | Type | Count | Used for |
   |---|---:|---|
   | Q4_K | 194 | the encoder's linear layers: 256-weight blocks, 8 groups of 32 with 6-bit scale and minimum, fp16 `d` and `dmin` |
   | Q8_0 | 31 | attention output and the decoder: 32-weight blocks with one fp16 scale |
   | F16 | 48 | the 1x1 pointwise convolutions |
   | F32 | 430 | everything else |

   The quantize presets are in `/Users/mikwiseman/Documents/Code/transcribe.cpp/tools/transcribe-quantize/policy.cpp` lines 256-293.
2. **Metal.** It converts both operands to half precision and accumulates in float (`candidates.md` lines 362-367).
3. **CPU** (our engine, and transcribe.cpp's CPU backend).
   - Weights stay as the integers they are stored as.
   - Activations are rounded to 8 bits the way ggml rounds them: Q8_K blocks of 256 for Q4_K weights, Q8_0 blocks of 32 for Q8_0 weights.
   - Attention, norms and convolutions run in single precision.
   - The decoder's weights are expanded to F32.
   - Sources: `/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/DESIGN.md` lines 72-84; `/Users/mikwiseman/Documents/Code/openramble/engine/src/ore_model.c` lines 331-381.
4. **The M4 matrix-unit research path** (`ore_r8.c` at commit `ea1dfdf5` on branch `claude/engine-notes-m4`).
   - Weights: symmetric int8, one scale per output row equal to the row's largest magnitude over 127. The scale is stored as fp16 in the E1 file and as f32 in `ore_r8.c`. Values are rounded with `lrintf` and clipped to ±127.
   - Activations: symmetric int8, largest magnitude over 127, per block of 256 columns per frame (the accurate variant) or per whole frame (the fast variant).
   - It applies to the encoder matrices stored as Q4_K or F16, including `conv.pointwise1` and `conv.pointwise2`. The decoder is left as it is.

---

## 4. Taught words (term biasing)

### Method
- Aho-Corasick phrase boosting inside the Parakeet greedy decoders, honoring `transcribe_run_params.vocabulary` (`HYPOTHESES.md` lines 86-91).
- Three designs were each preregistered before their code existed:
  - **H4:** a bonus on every matched piece.
  - **H4b:** the model alone decides between blank and a token; only an emitted token is re-ranked.
  - **H4c:** H4b, plus no bonus on a term's first piece. This one was adopted. The default weight is 8.0 (fork commit `dacdba09`).

### The corpus
- 70 synthetic sentences: 40 English with rare product and tool names, and 30 Russian in which English developer terms are said the Russian way.
- Voices: Samantha, Daniel, Karen and Moira for English, Milena for Russian.
- 60 terms in `/Users/mikwiseman/Documents/Code/openramble/research/term-biasing-2026-10/vocabulary.txt`.
- Even rows are the dev half, odd rows the test half. `fixtures.json` pins the audio hashes for macOS 27.0.1.
- Today's macOS voices produce different audio, so the scorecard's terms suite is disabled (`/Users/mikwiseman/.openramble/voice/prepare.log`).

### Terms found, test half

| Setup | English | Russian | Source |
|---|---|---|---|
| v3, no terms | 22 of 37 | 0 of 34 | branch REPORT |
| v3, H4 or H4b, weight 3.0 | 32 of 37 | 2 of 34 | branch REPORT |
| v3, H4c, weight 8.0 | 31 of 37 | 0 of 34 | branch REPORT |
| Ultra, no terms / with terms | 23 of 37 / 32 of 37 | 1 of 34 / 1 of 34 | polish `LEDGER.md` lines 148-155 |
| Our engine and transcribe.cpp, with terms | 32 of 37 | 3 of 34 (engine), 1 of 34 (transcribe.cpp) | own-engine `LEDGER.md` lines 464-469 |

- Pooled over both languages with v3: 31.0% without terms, 47.9% with H4b, 43.7% with H4c (`HYPOTHESES.md` lines 100 and 132).
- On the dev half, Ultra goes from 26 of 41 to 33 of 41 English terms.

### Costs
- Warm p50 +0.5% idle and +1.5% under load (`HYPOTHESES.md` lines 149-151).
- Decoder time for the 70 sentences: 681 ms without terms, 688 ms with them.
- With all 60 terms on, FLEURS English first 200: 203 errors becomes 206 (4.79% to 4.86%). Russian is unchanged.
- H4c changed 16 FLEURS utterances, each toward a term ("sintra" became "sentry"). On Ultra, "Sintra" became "Sentry" twice, "Giza" became "Ghost" and "Festicella" became "Figicella" (polish `LEDGER.md` lines 157-160).

### What failed
- **H4:** a bonus on a term's first piece could outscore blank. It wrote "Postgres." on 2 s of digital silence, 18 invented words in all, and FLEURS got +0.071 points worse (upper bound +0.137, above the +0.10 limit). Lines 98-112.
- **H4b** rewrote ordinary names in 62 utterances ("christina" became "cristina", "brides" became "hrides"). Lines 142-146.
- **Weight 4.0 under H4** reached 90% English recall but cost +0.37 points of FLEURS English. Lines 93-96.
- **Russian speech that says English terms the Russian way is not helped at all.** The model writes them in Cyrillic and never begins the Latin spelling, so there is nothing to complete (polish `LEDGER.md` lines 167-169).
- **The Core ML era had a second acoustic model** (CTC 110M) that brought Docker and Kubernetes out in Latin. It left with Core ML (`TermDictionaryEndToEndTests.swift` lines 62-67).

### Status
- It ships in the fork release `v0.4.1-dacdba09` (`/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Package.swift` lines 29-33). Our engine implements it identically (own-engine `LEDGER.md` lines 458-479).
- No committed scorecard result contains a term-recall metric. I checked all 30.

---

## 5. Hebrew

### Which model ships, and where it comes from
- The manifest is `/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Sources/LocalASR/Resources/hebrew-model-manifest.json`:
  - repository `vladkens/parakeet-tdt-0.6b-v3-he-gguf`, revision `f8392f9c…`
  - file `parakeet-tdt-0.6b-v3-he-Q8_0.gguf`, 740,915,360 bytes, SHA-256 `25fec567…`
  - license CC-BY-4.0
- It has no GitHub mirror.
- `/Users/mikwiseman/.openramble/hebrew/model/NOTICE`: the file comes from `thewh1teagle/parakeet-tdt-0.6b-v3-he` (commit `003720491…`, by Yakov Kolani), a fine-tune of NVIDIA's v3 trained on ivrit.ai audio. vladkens converted the `.nemo` file with transcribe.cpp's `scripts/convert-parakeet.py` at commit `5bb2deb`, adding a profile for this variant, then quantized to Q8_0 with `transcribe-quantize`. "The weights were not retrained."

### How the app chooses it
- `/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Sources/LocalASR/HebrewModelRule.swift` lines 3-36: the Hebrew model recognizes a take when it is installed and the current keyboard is Hebrew (`he` or `iw`).
- Settings offers the download to everyone. First-run setup offers it only on a Mac with a Hebrew keyboard.
- An imported file asks whether it is in Hebrew. The command-line tool takes `--hebrew`.
- Sources: `/Users/mikwiseman/Documents/Code/openramble/docs/release-notes/0.38.0.md` lines 5-10, `/Users/mikwiseman/Documents/Code/openramble/docs/release-notes/0.40.0.md` lines 11-17, and `/Users/mikwiseman/Documents/Code/openramble/README.md` lines 311-317.
- Mac only. Windows and Linux have no Hebrew.

### Every measured number
- **108 FLEURS Hebrew clips, 1,873 reference words, with `score.py`'s own normalization** (niqqud and punctuation dropped) [re-scored now]:
  - The Hebrew model: **21.04% WER**.
  - The main model (Ultra): **108.22% WER**; 104 of its 108 outputs contain Latin words.
- With upstream 0.4.2's mel fix: 395 errors before, 396 after; on trimmed clips, 393 before, 397 after (polish `LEDGER.md` lines 183-186).
- Speed (memory note `openramble-hebrew-candidates.md` line 25):
  - median 0.11 s per clip, against 0.12 s for the main model
  - peak memory 253 MB
  - load 0.7 s warm and 4.4 s cold
  - installing over the network took 53 s
- `/Users/mikwiseman/.openramble/hebrew/fleurs/he-model.time`: 14.479 s total for the 108 clips, against 14.342 s for the main model.
- **A conflict:** `README.md` line 317 says "OpenRamble has not measured its accuracy", while the polish loop did measure it.
- Leaderboard figures that were read from model cards, not run (memory lines 15-18). WER on ivrit.ai's podcast set / voice-note set:

  | Model | Podcast | Voice notes | Note |
  |---|---:|---:|---|
  | v3-he (the shipped one) | 5.30% | 8.44% | |
  | ivrit-ai Whisper large-v3-turbo | 4.78% | 7.53% | 886 MB file, language must be forced to Hebrew |
  | ivrit-ai zipformer2 | 5.3% | 8.8% | 70 MB, sherpa-onnx only |
  | embeddinggemma Hebrew-English | 5.8% | 10.3% | Hebrew and English in one model, PyTorch only |
  | Stock Whisper Turbo | 8.4% | 12.8% | |
  | Nemotron 3.5 streaming | 17.1% | 36.5% | |

### Hebrew test sets on disk
- `/Users/mikwiseman/.openramble/hebrew/fleurs/`:
  - `clips/` (108 WAV files) and `refs.json` (108 references)
  - `he_il-test.parquet` (470 MB)
  - `he-model.txt`, `main-model.txt`, `score.py`
- `/Users/mikwiseman/.openramble/hebrew/audio/`: `en-1`, `he-1` and `he-2`, as AIFF and WAV.
- ivrit.ai's `eval-d1` and `eval-whatsapp`: not found on disk.

### Tokenizer and vocabulary [computed now from the GGUF headers]
- **The Hebrew model:**
  - 9,207 tokens; blank id 9206; predictor vocabulary 9207
  - languages `['he']`; `lang_detect` false
  - 697 tensors: F32 424, Q8_0 225, F16 48
  - no voice-activity head and no `length_masking` key (the v3 family)
- **Ultra:** 8,193 tokens; blank id 8192; 25 languages; `length_masking = kestrel`; `symbol_budget = global`; it has the voice-activity head and segmenter keys.
- **The Hebrew tokenizer is v3's 8,192 pieces in the same order, plus 1,014 new pieces appended** (1,011 of them contain Hebrew letters). Ultra has no Hebrew piece. Both have 1,161 Cyrillic pieces and 6,235 Latin pieces.

### Could one model serve Hebrew and the other languages?
- No note claims a single Parakeet could.
- `HebrewModelRule.swift` lines 5-6: the main model "hears 25 European languages and no Hebrew"; the Hebrew model hears Hebrew only.
- The Hebrew model writes English words in Hebrew letters (memory line 15; `README.md` line 317).
- The only one-model options noted are the embeddinggemma Hebrew-English model (PyTorch only), Whisper, and Nemotron 3.5. In Nemotron 3.5, Hebrew is listed among locales that are "adaptation-ready … require fine-tuning" (`/Users/mikwiseman/Documents/Code/transcribe.cpp/scripts/convert-parakeet.py`, Nemotron profile comment, around lines 402-408).
- The tokenizer evidence above shows the Hebrew fine-tune extended v3's vocabulary by appending pieces. Our engine and transcribe.cpp both already run that 9,207-token file (commit `87e78be5`; `/Users/mikwiseman/Documents/Code/openramble/engine/README.md` line 13).

---

## 6. Known model defects that training could fix

**Quiet speech dropped (upstream issue #235)**
- `/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/upstream-report-ultra-longform.md` lines 17-57. The voice-activity head scores a whole 120 s block on features normalized over that block. Speech about 40 dB quieter than a neighbour (−65 and −61 against −22 dBFS) scores as silence, and its piece is dropped: 40 of 73 words come out.
- The fork fixes this by scanning such a piece again on its own. Our engine has the same fix (`/Users/mikwiseman/Documents/Code/openramble/engine/src/ore_longform.c` lines 206-209).
- The fault is in the head plus the runtime's normalization, not in the recognizer: given the audio, the model transcribes the quiet speech correctly.
- The app never gives the engine more than 30 s now: Mac pieces are 20 s or less, so this path is not reached.
- parakeet-mlx turned that same quiet clip into nonsense, 34% WER (`/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/RESULTS.md` lines 86-88).

**Words lost at the end of a piece (a model behavior)**
- `HYPOTHESES.md` lines 942-949: a clip cut inside "…third century | BCE…" loses "Built by the Egyptians in the third century". Runtime 0.2.0 omits the same words, and so does the clip with 1 s of silence added. "It is the model dropping a clause cut off at the end of its input."
- Ultra writes "…and it." for a take ending "send it" (`HYPOTHESES.md` lines 778-780; `/Users/mikwiseman/Documents/Code/openramble/docs/benchmarks.md` lines 369-370).
- On the 129 s take, the desktop Q8_0 dropped a 20-word sentence on Linux and on Windows (`HYPOTHESES.md` lines 1118-1125).

**Words lost in long audio from other causes (not the model)**
- Seam joins (H16c, lines 914-918).
- The fixed-level chunker misreading quiet speech as a pause (H16f, lines 527-532).
- FluidAudio's 15 s windows lost 13 words (RESULTS lines 83-84).

**Words invented on silence or noise**
- Every Parakeet variant writes 0 words on the 11 noise clips; Whisper writes 19 (`BASELINE.md` lines 41 and 48-53).
- The only Parakeet invention was caused by H4 biasing (18 words).
- Real-world noise (the MUSAN mixes) and accents: no data; the `noise-accent` hook is empty.

**Wrong alphabet**
- v3: 20 of 199 of Mik's English clips in Cyrillic. Ultra: 0 (section 1).
- English terms inside Russian speech come out Cyrillic: "гетхаб", "пулл реквест", "Дакары", "Кюберниц", "фичерфлэг", and the Latin misspellings "Rebace" and "Mordge" (`HYPOTHESES.md` lines 784-787; `TermDictionaryEndToEndTests.swift`).
- Q4_K_M on x86 wrote one Ukrainian sentence in Latin letters.
- The Hebrew model writes English in Hebrew letters.
- Spellings of a term are unstable: one voice's "deploy" became "diploy", "depla", "deplay" and "display" (`/Users/mikwiseman/Documents/Code/openramble/Packages/DictationCore/Sources/DictationCore/PhoneticMatching.swift` lines 6-9).

**Fillers**
- The model writes a spoken "uh" as "ah" (`/Users/mikwiseman/Documents/Code/openramble/Packages/DictationCore/Sources/DictationCore/CleanVerbatim.swift` lines 358-359).
- From memory `openramble-producthunt-program.md` line 14:
  - it writes "…failed, uh, scratch that, the deploy passed." with commas, not sentences
  - often "to um, fix" with no comma before "um"
  - it rarely writes Russian fillers at all
- The same filler is spelled "Uh", "Um" or "Ah" depending on where the clip ends (`/Users/mikwiseman/.openramble/lang-bug/fine/f16.txt`).

**Numbers and dates**
- **Not found:** no dedicated measurement. It is planned (`PLAN.md` lines 49-50 and 105-106).
- The scorecard does not expand numerals, so "12" against "twelve" counts as an error (scorecard README line 29; polish `LEDGER.md` lines 51-52).
- H17 found 51 stretches where a number was written differently, such as "12" and "doce", "1" and "один" (`HYPOTHESES.md` line 1099).
- `FileQualityTests` checks "42 файла", "12900 рублей", "пятнадцатое сентября" and "2026" only loosely.

**Other recorded defects**
- Comma F1 about 71% in English (section 2).
- v3 with local attention past 20.5 s wrote "Мари Иванова" for "Мария Иванова" (`HYPOTHESES.md` lines 747-748).
- A literal `<unk>` appeared in output on runtime 0.2.3; upstream fixed it in #182 (model-upgrade `README.md` lines 23-26).
- Russian is worse in 20 s pieces than with longer context (section 1).

---

## 7. From a trained checkpoint to a file our engines run

### Where the transcribe.cpp fork lives
- **The Mac pins a released binary.** `/Users/mikwiseman/Documents/Code/openramble/Packages/LocalASR/Package.swift` lines 29-48: `https://github.com/mikwiseman/transcribe.cpp/releases/download/v0.4.1-dacdba09/TranscribeCpp.xcframework.zip`, checksum `f181b34d…`.
- **`core/ramble-engine` no longer uses transcribe.cpp.** It compiles `engine/` with the `cc` crate (`/Users/mikwiseman/Documents/Code/openramble/core/ramble-engine/Cargo.toml` lines 12-16).
- **The local clone** is `/Users/mikwiseman/Documents/Code/transcribe.cpp`. Its `origin` is mikwiseman/transcribe.cpp and its `upstream` is handy-computer/transcribe.cpp. Branches:
  - `openramble/v0.4.1` at `c4cd60da`
  - `openramble/v0.4.1-next` at `dacdba09`
  - `openramble/v0.4.2-next`
  - `openramble/decoder-accelerate`
  - currently checked out: `parakeet-longform-quiet-speech` at `53f327e4`
- **Other worktrees and copies:**
  - `/Users/mikwiseman/Documents/Code/openramble-worktrees/tcpp-042` (branch `v0.4.2-next`, at `16a6dd8d`)
  - `/Users/mikwiseman/Documents/Code/openramble-worktrees/tcpp-decoder` (at `dacdba09`)
  - `/Users/mikwiseman/.openramble/ios/tcpp-src` (at `dacdba09`)
- **The framework build script** is `/Users/mikwiseman/Documents/Code/openramble/scripts/build-transcribe-xcframework.sh`. It requires a clean checkout.

### The converter
- There is no NeMo or PyTorch to GGUF converter in the OpenRamble repository. The one that exists is `/Users/mikwiseman/Documents/Code/transcribe.cpp/scripts/convert-parakeet.py`.
- **How it is run** (lines 1-70): `uv run --project scripts/envs/parakeet scripts/convert-parakeet.py <HF id or .nemo>`. It writes the weights in F32, and `tools/transcribe-quantize INPUT OUTPUT --quant F16|Q8_0|Q6_K|Q5_K_M|Q4_K_M` makes the smaller files (`/Users/mikwiseman/Documents/Code/transcribe.cpp/tools/transcribe-quantize/README.md`).
- **Variant profiles** (line 132 onward) are chosen by the output folder's name (lines 1625-1645). Each profile cross-checks `expected_vocab_size` (lines 115-121) and checks that the blank id equals the SentencePiece vocabulary size (lines 852-853).
- **The `parakeet-ultra` profile** (lines 442-466):
  - `source_format = "hf_safetensors"`, pinned revision `73175eb…`
  - `has_vad_head = True`
  - `kestrel_runtime = True`, which writes `length_masking = kestrel` and `symbol_budget = global`
  - `expected_vocab_size = 8192`
  - It loads the HF `ParakeetForTDT` safetensors and maps the names to NeMo's (lines 811-841).
- **`.nemo` files are supported** through NeMo's `ASRModel` for the v3-style profiles. That is how the Hebrew file was made (section 5).
- **Not found:** a profile that loads an Ultra-derived `.nemo` and still writes the voice-activity head and the kestrel flags. A model trained in NeMo from Ultra would need such a profile, or would have to be exported back to HF safetensors in Moondream's layout. That is my inference.
- Conversion docs are in `/Users/mikwiseman/Documents/Code/transcribe.cpp/docs/tools/conversion.md` lines 12-101.
- Making a sherpa-onnx export of Ultra ourselves would need PyTorch and NeMo, several GB that were never installed (runtime-spike `candidates.md` lines 225-232). parakeet-mlx's converter in `/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/runners/convert_ultra_to_mlx.py` goes from HF to MLX only.

### `row8_convert.py` and `parity.py`
- `/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/tools/row8_convert.py` reads a GGUF and writes a GGUF. It rewrites every Q4_K and Q8_0 matrix (when the row length divides by 32) as Q8_0 blocks that share one fp16 scale along each row: the row's largest magnitude over 127, values rounded and clipped to ±127. Metadata and all other tensors are copied unchanged. It prints how far each tensor's weights moved.
- `/Users/mikwiseman/Documents/Code/openramble/research/own-engine-2026-11/tools/parity.py` compares the transcript dumps (`ore-cli dump` and `tcpp-probe dump`; tab-separated: clip, text, tokens as `id@ms`, confidences) against the first file. It counts clips whose text differs, whose token ids differ, and whose tokens or times differ. It scores WER with NFKC, lower case, punctuation removed and ё as е, and counts which differing clips got better or worse.

### What our engine reads from the GGUF
All in `/Users/mikwiseman/Documents/Code/openramble/engine/src/ore_model.c`.

**Required metadata (lines 180-249):**
- These string values must match exactly:
  - `general.architecture = parakeet`
  - `stt.parakeet.head_kind = tdt`
  - `encoder.att_context_style = regular`
  - `encoder.conv_norm_type = batch_norm`
  - `joint.activation = relu`
  - `stt.frontend.type = mel`, `window = hann`, `normalize = per_feature`
- These numbers are read: `n_layers`, `d_model`, `n_heads`, `d_ff`, `conv_kernel`, `subsampling_factor`, `subsampling_channels`, `use_bias`, `xscaling`, `att_context_left` and `att_context_right`, `predictor.hidden`, `predictor.n_layers`, `predictor.vocab`, `joint.hidden`, `joint.num_extra_outputs`, `tokenizer.ggml.blank_token_id`, and the frontend's `num_mels`, `sample_rate`, `n_fft`, `win_length`, `hop_length`, `f_min`, `f_max`, `pre_emphasis`, `dither`.
- Also read: `stt.parakeet.encoder.length_masking` (absent or `none` means the v3 behavior with a 256-frame attention window past 20.5 s; `kestrel` means Ultra's), `tdt.durations`, `tdt.max_symbols` (default 10) and `tdt.symbol_budget`.
- The checks (lines 229-235): subsampling 8; `use_bias` and `xscaling` false; attention context −1 on both sides; sample rate 16,000; mels a multiple of 8; 1 to 8 predictor layers; at most 16 durations (`ORE_MAX_DURATIONS`, `ore_internal.h` line 13); **blank id equal to `predictor.vocab − 1`**.

**Tensors (lines 254-381):**
- `enc.pre_encode.conv.{0,2,3,5,6}.{weight,bias}` and `enc.pre_encode.out.{weight,bias}`.
- Per block `enc.blocks.N`: `norm_ff1`, `ff1.linear1`, `ff1.linear2`, `norm_attn`, `attn.linear_q/k/v/out/pos`, `attn.pos_bias_u/v`, `norm_conv`, `conv.pointwise1/2`, `conv.depthwise`, `conv.bn.{weight,bias,running_mean,running_var}`, `norm_ff2`, `ff2.linear1/2`, `norm_out`.
- Decoder: `pred.embed.weight`, `pred.lstm.L.{Wx,Wh,bias}`, `joint.{enc,pred,out}.{weight,bias}`.
- Optional (lines 383-426): `vad.{proj,ctx,out}.{weight,bias}` with the `stt.parakeet.vad.*` and `segmenter.*` keys.

**Tensor types:** only F32, F16, Q8_0 and Q4_K are accepted (`/Users/mikwiseman/Documents/Code/openramble/engine/src/ore_base.h` lines 162-167). Any other type fails at open with "unsupported tensor type" (`ore_gguf.c` lines 136-146 and 261-265). **A Q5_K_M, Q6_K or BF16 file will not open.** Matrix inputs are limited to 16,384 columns and must divide by the block size (`ore_model.c` lines 41-54; `ore_base.h` lines 198-199).

**Tokenizer (lines 92-121):** `tokenizer.ggml.tokens` (at most 2^20), `tokenizer.ggml.token_type` and `tokenizer.ggml.unknown_token_id`.

### Is the vocabulary size fixed anywhere?
No. Every buffer is sized from the file:
- `joint_n = pred_vocab + extra` (line 237)
- the logits buffer (`ore_decoder.c` line 550)
- the token-to-piece table (`ore_decoder.c` lines 96-125)

I found no constant in Swift, Rust or C: `git grep` for 8192, 8193 and 8198 finds none outside unrelated files. The only constraints are those above: the blank token last, `num_extra_outputs` at most 16, and transcribe.cpp's converter profile check. A larger vocabulary already works in practice: the Hebrew model's 9,207 tokens run in both runtimes.

---

## 8. The scorecard as a tool

### How a candidate is defined
A JSON file in `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/candidates/`. Its fields are documented in the scorecard README lines 71-85:
- `model.path` and `model.sha256`, relative to the scorecard root
- `process.kind`
- `warm.commit`
- optional `warm.xcframework_zip` and its SHA, or `warm.static_runtime` and its SHA
- `vocabulary`, `env`, and `index: false` to keep a control off the page

`whisper-turbo.json`, in full:
```json
{"label":"whisper.cpp Turbo","summary":"large-v3-turbo F16, whisper.cpp 1.9.5","order":9,
 "model":{"name":"Whisper large-v3-turbo F16","path":"models/whisper-large-v3-turbo/ggml-large-v3-turbo.bin",
  "sha256":"1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69",
  "source":"https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo.bin","license":"MIT"},
 "runtime":"whisper.cpp v1.9.5 (d1be6fde11ac6e0407606b4e42fe72d34add8037), cmake -DGGML_METAL=ON Release; defaults: Metal, flash attention, 4 CPU threads, beam and best-of 5, language auto",
 "process":{"kind":"whisper-cli","executable":"src/whisper.cpp/build/bin/whisper-cli",
  "source":"git clone --branch v1.9.5 https://github.com/ggml-org/whisper.cpp; cmake -B build -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON; cmake --build build -j4 --target whisper-cli"},
 "warm":null}
```

`parakeet-ultra.json`, in full:
```json
{"label":"Parakeet Ultra","summary":"Q8, transcribe.cpp 0.4.0","order":4,
 "model":{"name":"parakeet-ultra Q8_0 (Moondream post-trained v3)","path":"models/parakeet-ultra-Q8_0/parakeet-ultra-Q8_0.gguf",
  "sha256":"007a59761e9258779f189df396b50d12b83bb5b79e66df4b955c230d2f2a0a59",
  "source":"https://huggingface.co/handy-computer/parakeet-ultra-gguf/blob/a1539be1b849ea7463b88343e5277b373d0c4ea9/parakeet-ultra-Q8_0.gguf (from moondream/parakeet-ultra 73175eb)","license":"CC-BY-4.0"},
 "runtime":"transcribe.cpp 0.4.0, upstream prebuilt XCFramework (SwiftPM checksum 3da069d2…), Metal, one decoder thread, no language hint",
 "process":{"kind":"asr-bench"},"warm":{"kind":"asr-bench","commit":"59e03557bdf265ada6a1521e26c11372707734e8"}}
```

Examples of the other options: `v3-joint-f16.json` uses `xcframework_zip` and `env`; `fork-plan20-shipped.json` uses the fork release.

### How an external program becomes a candidate
- `run_process` in `/Users/mikwiseman/Documents/Code/openramble/scripts/scorecard/scorecard.py` lines 720-737 knows three kinds: `openramble-cli`, `whisper-cli` and `asr-bench`. Output parsing is at lines 757-771. Any other kind raises "unknown process runner".
- The warm lane is always `asr-bench serve`, built from the candidate's LocalASR commit, which means the app's adapters.
- So FluidAudio, or a trained model run in PyTorch, needs a new `kind` branch in both places. A trained model that is already a GGUF in a supported format needs only a candidate JSON pointing at the file.

### Where the inputs live
- **The default root is missing.** `ROOT` comes from `SCORECARD_ROOT`, default `~/Library/Caches/OpenRambleScorecard` (`scorecard.py` line 48), which does not exist on this Mac. Private inputs come from `SCORECARD_PRIVATE`, default `~/.openramble` (line 49).
- **A root prepared today at 08:53-08:55**, `/Users/mikwiseman/.openramble/voice/scorecard-root/`:
  - `manifest.json`, `extended-long.json`, `scorecard-inputs.json`
  - `corpus/en_us/{source,pcm16}` (100 each) and `corpus/en_us/{source-full,pcm16-full}` (647 each)
  - `corpus/ru_ru/{source,pcm16}` (100 each) and `corpus/ru_ru/{source-full,pcm16-full}` (775 each)
  - `corpus/composite/` holds `en-3540s.wav`, `ru-3540s.wav`, `mixed-60s.wav`, `mixed-600s.wav`, `mixed-3540s.wav`
  - `corpus/scorecard/takes` (6) and `corpus/scorecard/noise` (11)
  - `corpus/terms` (70 clips, but the suite is disabled)
  - There is no `models/` folder in it yet.
- **Other FLEURS copies:** `/Users/mikwiseman/.openramble/polish-loop/fleurs/en_us` (647 WAV) and `/Users/mikwiseman/.openramble/polish-loop/fleurs/ru_ru` (775 WAV), with `*-all-refs.json`.
- **Private clips:** `/Users/mikwiseman/.openramble/lang-bug`.
- **Models:**
  - `/Users/mikwiseman/.openramble/release-models/parakeet-ultra-gguf/a1539be1b849ea7463b88343e5277b373d0c4ea9/parakeet-ultra-gguf/parakeet-ultra-Q4_K_M.gguf`
  - v3 under `/Users/mikwiseman/.openramble/release-models/parakeet-tdt-0.6b-v3-gguf/85ac09ea…/`
  - v3 F16: `/Users/mikwiseman/.openramble/f16-test/model/parakeet-tdt-0.6b-v3-F16.gguf`
  - row-scaled 8-bit Ultra: `/Users/mikwiseman/.openramble/own-engine/m4/parakeet-ultra-row8.gguf`, 740 MB
- **FluidVoice files** are already downloaded: `/Users/mikwiseman/.openramble/voice/fluid/` holds the Pro (652 MB) and Mini (254 MB) Core ML tars and the FluidAudio source. The voice-program memory note says this download was "held" for Mik's go.

### How to run only the accuracy part
- `./scripts/scorecard.sh <candidate> --suite fleurs --suite fleurs-full --suite noise --suite takes --suite langbug --suite hour` (`/Users/mikwiseman/Documents/Code/openramble/scripts/scorecard.sh` lines 17-31).
- Or call the steps directly: `uv run --with jiwer==4.0.0 python scripts/scorecard/scorecard.py run <candidate> --suite …`, then `score <candidate>`.
- The suite names are listed at `scorecard.py` line 923. Without `--suite`, every suite runs (lines 1488-1489).
- The shell script always runs `prepare` first and `html` last. `score` writes `research/scorecard/results/<candidate>.json` and its `.observations.jsonl.gz`, and `html` rewrites `research/scorecard/index.html`. So a run modifies the repository.
- `compare <baseline> <candidate>` applies the gates (lines 1237-1259): 0.25 points of WER, no new wrong-script decodes, no new invented words, 0.5 points of hour-file deleted words, and others.

### How long a full run takes
No document states it. From the stored per-observation wall times [computed now]:

| Candidate | fleurs | fleurs-full | noise | takes | hour | speed, process | speed, warm |
|---|---:|---:|---:|---:|---:|---:|---:|
| Ultra Q8 | 22.2 s | 165.6 s | 1.1 s | 5.8 s | 140.8 s | 38.9 s | 151.5 s |
| Nemotron | 42.8 s | 317.8 s | | | 259.5 s | | |
| Whisper | 546.3 s | not run | | | 500.7 s | | |

- On top of that come `asr-bench` builds per commit and the wait for the Mac to be 75% idle (patience 3,600 s).
- Measured wall clock: `runtime-0.4.1` and `app-0.34.0`, all suites interleaved, started at 2026-10-27 11:44:32Z and were scored at 12:08:50Z, about 24 minutes for two candidates.

### Where past transcripts are stored
- `/Users/mikwiseman/Documents/Code/openramble/research/scorecard/results/<candidate>.observations.jsonl.gz`, written at `scorecard.py` line 1116. Each row has `fixture`, `suite`, `text`, `wall_seconds`, `engine_seconds` and so on. Public suites keep their text; private rows keep only counts and hashes.
- **Coverage is uneven:** `whisper-turbo` has no `fleurs-full`; the Q4 and Q5 runs have only `fleurs-full`, noise and hour; `v3-joint-f32` has only `fleurs-full`.
- `paired`, `diff` and `compare` read `$ROOT/runs/<name>/<suite>.jsonl` (lines 788-790). No restore command exists, so the archives must be unpacked by suite, or scored by importing the `scorecard` module the way `/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/h17/score.py` lines 22-24 does.
- **Other pair-by-pair dumps:**
  - `/Users/mikwiseman/.openramble/own-engine/parity/*.tsv` (1,422-clip dumps for the engine and transcribe.cpp, terms on and off)
  - `/Users/mikwiseman/.openramble/own-engine/m4/*.tsv` (E1-E3)
  - `/Users/mikwiseman/.openramble/polish-loop/parity/`
  - `/Users/mikwiseman/Documents/Code/openramble/research/model-upgrade-2026-10/h17/artifacts.tar.gz` (x86 transcripts in 6 languages for Q8 and Q4)
  - `/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/data/fleurs200.json` and `/Users/mikwiseman/Documents/Code/openramble/research/runtime-spike-2026-10/data/long30.json`

---

## 9. Other things a training budget should account for

### Data already collected
- **Mik's language-bug clips** (`/Users/mikwiseman/.openramble/lang-bug`):
  - 5 English takes by one speaker, 139.3 s in all: 16.29, 4.36, 96.56, 10.89 and 11.19 s, at 16 kHz mono [computed now].
  - 194 cut variants derived from them.
  - There are no verified reference transcripts: `history.json` holds the app's own output. The scorecard measures only the alphabet on these clips (README lines 157-159).
- **The app's own folders** hold 173 files and 4.0 GB of audio in `~/Library/Application Support/OpenRamble/Recordings`, and 10 WAV files in `History` [computed now]. No research document uses or describes them. They have no references, and no consent for training is recorded.
- **A 79.32-minute real stereo conversation** is mentioned in `/Users/mikwiseman/Documents/Code/openramble/research/local-transcription-2026-09/README.md` lines 60-71. It is private and is not a WER reference.
- **Privacy rule:** "Private inputs never leave the Mac that holds them" (scorecard README lines 115-119). That conflicts with uploading any private clip to a rented server.
- **The Clean Verbatim corpora are text only, with no audio** (`/Users/mikwiseman/Documents/Code/openramble-worktrees/cv-notes/gold/`):

  | Set | Items | English | Russian | Mixed | Other |
  |---|---:|---:|---:|---:|---:|
  | `gold.json` | 400 | 262 | 84 | 48 | 6 |
  | `fresh.json` | 160 | 105 | 33 | 20 | 2 |
  | `holdout2.json` | 160 | 104 | 35 | 18 | 3 |

  Model agents wrote and judged them (memory `clean-verbatim-measurement.md` lines 11-16). The 86 mixed sentences could serve as text-to-speech scripts for mixed takes.

### Sets that could become validation sets during training
- The frozen 200 FLEURS files, and all 1,422 English and Russian test clips (4.3 h). Note that these are the release gate, so training-time validation should use FLEURS dev rows. The August work used pinned FLEURS validation rows as an untouched holdout (`/Users/mikwiseman/Documents/Code/openramble/research/asr-performance-2026-08/EXPERIMENTS.md` lines 172-176).
- The six long takes, the five hour composites (including the three mixed files) and the 11 noise clips.
- long30: 30 clips of 25.5 to 29.4 s, not in the frozen 200.
- The 199 private alphabet clips. These must stay on the Mac.
- The 108 FLEURS Hebrew clips.
- The six-language x86 set from H17.
- The 70-sentence term corpus. Its audio must be regenerated.
- `FileQualityTests` (a 455-word synthetic reference, and the mixed phrase).

### Results that say "do not try this again"
- Forcing the language: it changes nothing (adapter lines 233-239).
- F16 weights, KV cache type, thread count, timestamp mode or backend for the wrong-language flips: none helped.
- Nemotron 3.5: 11.91% WER.
- Third-party sherpa-onnx int8 Ultra: 2.3 points worse and loses words.
- parakeet-mlx: nonsense on the quiet clip.
- FluidAudio's 15 s windows: lose 13 words.
- Boosting a term's first piece (H4).
- Quiet-stretch cutting at 28 s and 60 s (H16f); seams with overlap (H16c); 25, 27 and 29 s chunks.
- Q4_K_M for Windows and Linux (H17).
- Static 7.5, 10 and 12.5 s Core ML encoders, and 4-bit or int8 Core ML encoders (`/Users/mikwiseman/Documents/Code/openramble/research/asr-performance-2026-08/EXPERIMENTS.md` lines 150-210).
- Multi-item native batches: they changed a word at batch size two (`/Users/mikwiseman/Documents/Code/openramble/research/local-transcription-2026-09/README.md` lines 102-110).
- Two resident models (memory).
- Upstream 0.4.2's mel fix: no gain (polish A2).
- `smmla` on Apple silicon: nothing.
- Expecting the M4's matrix unit to beat Metal (E3 ceiling).

### Planning facts
- The plan's cost estimate is 300 to 1,500 US dollars, and nothing is rented before Mik says yes (`PLAN.md` lines 91-94).
- **Not found:** any prior training run, GPU cost figure, or experiment separating encoder from decoder.
- FluidVoice's Fluid Speech Pro (Ultra trained further, 0.63B, 622 MiB) has no numbers in its repository (`PLAN.md` line 15).
- Ultra's FLEURS punctuation in English is 83.28% (Q8) and 82.81% (Q4_K_M). That is the "83%" in the plan.

---

## What training can fix, with the evidence
1. **English dropped inside Russian-dominant pieces of alternating speech.** It is still 22.09% WER and 16.66% deleted in the shipped setup. I counted 2,328 of 3,461 English words kept and all Russian kept. The cause is the model's one-language-per-decode behavior (`HYPOTHESES.md` lines 490-495, 906-908 and 1005-1007; adapter lines 241-245).
2. **English terms spoken inside Russian come out in Cyrillic or garbled.** Russian term recall is 0 to 3 of 34, and biasing cannot help because the model never begins the Latin spelling (polish `LEDGER.md` lines 167-169; `FileQualityTests.swift` lines 25-28; `TermDictionaryEndToEndTests.swift`).
3. **English rare terms without biasing:** 23 of 37 on the test half, 32 of 37 with biasing.
4. **A clause cut off at the end of a piece, and trailing words:** "the model dropping a clause cut off at the end of its input" (`HYPOTHESES.md` lines 942-949); "send it" written as "and it" (lines 778-780).
5. **Punctuation:** English comma F1 about 71% and punctuation micro F1 83% on full FLEURS. Fillers written with commas, "ah" for "uh", and Russian fillers rarely written.
6. **Russian loses accuracy in short pieces:** +0.65 points on the hour, +1.7 to +2.5 points on the long takes (H16f).
7. **Hebrew inside the main model:** Ultra scores 108% on Hebrew. The Hebrew fine-tune shows that appending 1,014 pieces to v3's vocabulary works, and both engines already run a 9,207-token file.
8. **Quantization losses (a small gain at most):** Q4_K_M costs +0.07 to +0.36 points depending on the language; row8 costs 0.02 points; per-frame activations cost 0.06 points (H11, H17, E1, E3).
9. **Possibly the voice-activity head's quiet-speech misses (#235).** This is moot for the app today, which never exceeds 30 s, and the fork already fixes it.

## What is not a model problem, with the evidence
1. **About 17 points of the mixed-hour 39%** came from how audio was cut and joined: the 2 s overlap context, and pieces longer than 20 s. The planner took it from 39.43% to 22.09% with no model change (H16d lines 936-949; H16f lines 1002-1007).
2. **Lost English sentences in hour files at seams** were caused by joining overlapping chunks and by runtime 0.4.x's segmenter. The fork plus the 20 s planner lose 0 words in English and Russian (H16c lines 914-918; H16f lines 1002-1004).
3. **Quiet speech dropped in long files (#235)** comes from the runtime's normalization over a 120 s block, and is fixed by scanning a piece again in the fork and in our engine (`upstream-report-ultra-longform.md` lines 44-57; `ore_longform.c` lines 206-209). Quiet imported audio being discarded by the live-microphone threshold was an app bug, also fixed (`local-transcription-2026-09/README.md` lines 119-122).
4. **"Language detection"** is not a component to fix: the model has no language id, and the `language` parameter is inert (adapter lines 233-239 and 259-260).
5. **Invented words on silence and noise:** Parakeet writes 0 on all 11 clips; only a biasing design (H4) or Whisper invents words.
6. **Words lost under memory pressure or after a page-out** are capture and paging problems in the app (`/Users/mikwiseman/Documents/Code/openramble/research/stress-lab-2026-10/README.md` lines 102-148 and 161-243).
7. **Speed:** the engine is fast enough. The wait comes from starting recognition only after key-up: 264 of 292 takes were recognized only after the key was released (`PLAN.md` lines 38-41), and the M4 matrix unit cannot beat Metal (E3).
8. **v3's wrong alphabet on Mik's English takes** is already gone with Ultra (0 of 199). Edge padding also removed it for v3 (0 of 79, unadopted). So it is a regression gate for a newly trained model, not a target.
