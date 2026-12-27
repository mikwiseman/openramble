# Ramble research archive

[Research index](../README.md) · [Recent results](results.md)

August–December 2026 · 40 public research folders through Mac 0.69.1

Start with a problem. Each entry links to the original evidence or test plan. Results describe the builds and recordings in that study. A proposed test or prototype may never have reached the app.

[Noise and other voices](#noise-and-other-voices) · [Personalization](#personalization) · [Missing words and punctuation](#missing-words-and-punctuation) · [Engines and platforms](#engines-and-platforms) · [Speed and reliability](#speed-and-reliability) · [Design and demos](#design-and-demos)

Word error rate (WER) counts substitutions, missing words and extra words per 100 reference words. When the intended speaker is silent, count unwanted words separately.

## Noise and other voices

- [Voice Lock and the wrong speaker](../voice-lock-price-2026-12/README.md) — Four of eight apparently lost Russian clips had a different speaker from the enrollment sample. A shared account can hide a correct rejection.
- [Crowded rooms](../crowded-rooms-2026-12/results/voice-v5.2.md) — Voice 5.2 handled overlapping speakers well but picked up more background words during pauses. Windows and Linux returned to 5.1.
- [Quiet speech](../level-2026-11/results/scores.json) — On 200 artificially quiet clips, the quiet setting cut WER from 10.07% to 7.59%. Real whispers still need a separate test.
- [Near and far voices](../near-far-2026-12/README.md) — A simple 10 dB cutoff discarded 19 wanted turns in one room test. A quiet friend can sound like a distant stranger.
- [Music and speaker echo](../music-on-2026-12/RULE.txt) — A longer echo filter passed the simulated test. Across 160 real devices, even its strongest version removed only 39% of words from loudspeaker-only audio, below the 50% target.
- [Listening again](../listen-again-2026-12/README.md) — Rechecking uncertain speech reduced WER from 13.14% to 12.82% across 736 meeting excerpts. The much larger gain on simulated interruptions did not carry over.
- [Background speech with Voice Lock off](../all-green-2026-12/judge/BASELINES.md) — Three Linux builds matched on the first English and Russian test but differed when only background speech played. Test silence alongside speech.
- [Bluetooth and AirPods](../bluetooth-2026-11/README.md) — The old logs lacked the microphone type. Record the audio route before attributing a slow start or missing frames to Bluetooth.

## Personalization

- [Teaching names and technical terms](../term-biasing-2026-10/corpus.json) — The synthetic test separates what a voice says from what should appear on screen. Score the exact spelling of each requested term.
- [Dictionary boost](../polish-loop-2026-11/LEDGER.md) — In the synthetic test split, English term matches rose from 23 to 32 of 37. Russian stayed at 1 of 34. Check each language separately.
- [Choosing a similar speaker](../know-you-2026-12/README.md) — Across five people, picking a model by voice similarity gave 852 word errors. Other models in the same language averaged 850.
- [Daily teaching](../daily-teach/README.md) — The tool reserves whole sessions for testing. A separate model checks the results so the teacher cannot reward its own mistakes.
- [Learning one voice](../voice-learning-2026-12/README.md) — The study plan holds back whole recordings and counts harm to individual speakers. An average gain can hide a person losing words.
- [Voice model evaluation](../voice-2026-11/EVAL.md) — Choose candidates on one set, compare the final compressed model on a separate set, and run it through the same engine the app uses.

## Missing words and punctuation

- [Hands-free stopping](../hands-free-2026-12/README.md) — Some speakers paused for eight seconds and carried on. None of the proposed automatic stopping rules reliably protected long thoughts.
- [Blank stretches in long recordings](../lost-words-2026-12/README.md) — Moving a cut by a tenth of a second could recover 72 words. Recheck an empty stretch only when there is evidence of clear speech.
- [Stray letters](../letters-2026-12/README.md) — The cleanup removed 42 of 69 false single letters in three test sets. Spelled names need their own check because individual letters belong there.
- [Punctuation](../marks-2026-12/README.md) — Among 118 earnings-call excerpts, the number with no punctuation fell from 48 to 7. Check commas and sentence endings separately.
- [Question marks](../asking-2026-12/README.md) — A stricter threshold cut false questions from six to two on 191 statements. The team used those examples to set the threshold, so they still needed a fresh check.
- [Fillers and meaning](../not-meant-2026-12/README.md) — Deleting “like” from “like ten minutes” makes an estimate sound exact. The English cleanup protects approximations, negation and names.
- [Numbers, addresses and code](../written-forms-2026-12/README.md) — Shared examples keep Swift and Rust consistent when turning words into dates, email addresses and filenames such as `main.py`.

## Engines and platforms

- [August speed comparisons](../asr-performance-2026-08/engine-measurements-2026-08.md) — Early timers covered different work. The replacement test interleaved engines, fed them identical audio and verified every output.
- [Desktop architecture](../cross-platform-2026-08/NOTES.md) — The August proposal separated the Tauri and Rust app shell from the choice of speech engine. The Mac could be measured independently.
- [Local transcription and model storage](../local-transcription-2026-09/README.md) — Checking an installation used to remove files from an active download. The inspection path now verifies the files without running repairs.
- [Runtime upgrade](../model-upgrade-2026-10/README.md) — Upgrading transcribe.cpp from 0.2.3 to 0.4.0 with Parakeet v3 preserved 1,420 of 1,422 transcripts. Median time for short clips rose from 72 to 78 ms.
- [Alternative engines](../runtime-spike-2026-10/RESULTS.md) — FluidAudio was about twice as fast in the October comparison but lost 13 words on long clips. Always test across window boundaries.
- [OpenRamble’s own engine](../own-engine-2026-11/LEDGER.md) — On Linux x86, switching the same engine from eight-bit to four-bit weights raised errors from 1,437 to 1,472 on 1,422 clips.
- [iPhone engine](../ios-2026-11/README.md) — The iOS and Mac builds of the same engine agreed on text, token IDs, timings and confidence for all 1,422 English and Russian test clips.
- [ORE engine benchmarks](../ore-bench-2026-12/BOARD.md) — Hold the model weights fixed to measure engine speed. Comparing complete products with different models answers a separate question.

## Speed and reliability

- [The first take after a break](../idle-swap-2026-10/README.md) — The Mac sometimes read hundreds of megabytes back from disk after idle time. Timing only the last chunk hid some of that wait.
- [An overloaded Mac](../stress-lab-2026-10/README.md) — Every take reached the editor, yet some words went missing under memory pressure. Check the delivered text as well as whether paste succeeded.
- [OpenRamble, Handy and Whisper](../product-benchmark-2026-10/README.md) — Under heavy CPU load, median time for short files was 0.51 s for OpenRamble and 1.13 s for Handy. This included process startup and model loading.
- [Recognition scorecard](../scorecard/README.md) — Frozen recordings and one scoring method make builds comparable. Track wrong alphabets, punctuation and term recall alongside word errors.
- [Testing coding assistants](../model-bench-2026-11/LEDGER.md) — A cleanup fix passed its visible tests but still dropped words in 9,120 of 54,840 unseen sentences. Keep independent examples for review.

## Design and demos

- [Bauspiel design system](../design-system-2026-12/README.md) — The design study explains the choices. When implementing them, use the shared tokens and drawings in `design/`, because the sample page predates later revisions.
- [Icons at small sizes](../icons-2026-12/README.md) — Compare icons at the pixel size people see. The team redrew small marks separately.
- [A line for each recording](../ideas-2026-12/line.md) — One loudness scale made 33 of 80 recordings look nearly flat. Scaling each waveform to its own loud passages made recordings easier to tell apart.
- [iPhone live text](../ios-2026-12/README.md) — The December design showed provisional words at a breath or after four seconds. Lighter text signaled that the next pass might change them.
- [iPhone typography](../type-2026-12/page.py) — The Geologica comparison placed the same screens side by side in light and dark mode so reviewers could judge labels and dictated text together.
- [Café launch demo](../launch-2026-12/v4-launch-kit/cafe-demo-45s-script.md) — The proposed 45-second demo keeps the café noise audible and shows the full wait for text in one continuous take. A live run still needs verification.
