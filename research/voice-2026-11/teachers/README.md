# Teachers for our speech model

Measured on this Mac on 25 and 26 November 2026, with the scorecard's own scoring. Every number
below comes from a file in [results/](results/), made by the scripts in this folder.

## The choice

| Language | Words | Punctuation and capitals | Second opinion | Labelling 10,000 hours on one H100 at 2.50 USD |
|---|---|---|---|---|
| English | Qwen3-ASR 1.7B | Qwen3-ASR 1.7B | TheStage thewhisper-large-v3-turbo | about 33 GPU-hours, 82 USD |
| Russian | GigaAM-v3 RNNT | GigaAM-v3 e2e RNNT | Whisper large-v3-turbo | about 21 GPU-hours, 52 USD |
| Hebrew | ivrit.ai Whisper large-v3, not yet measured here | ivrit.ai Whisper large-v3 | Hebrew Parakeet (the one we ship) | about 31 GPU-hours, 77 USD |

Add 25% for setup, restarts and idle time, as `notes/compute.md` does: about 100, 65 and 95 USD.

- **English.** Qwen3-ASR makes the fewest errors on English FLEURS (3.75% against 4.84% for
  Ultra) and writes the best punctuation (F1 0.86). TheStage's Whisper is the best second opinion:
  where the two agree within 5% of the words (62% of all English clips), the labels have 2.42%
  errors, and on clips with a second voice in the background they drop the clips where Qwen3-ASR
  wrote the other speaker's words (kept labels 1.75%). Fluid Speech Pro as the second opinion keeps
  a few more clips (66%) with more label errors (2.82%) and lets more second-voice mistakes through
  (6.12%). Canary-Qwen keeps the clips Ultra gets most wrong (4.03% against labels of 2.75%), but
  it follows the second voice as Qwen3-ASR does (7.93%).
- **Russian.** GigaAM-v3 RNNT makes the fewest errors on the four sets of the Russian board (5.56%
  pooled, against 10.45% for Ultra). It writes no punctuation and spells numbers out, so its e2e
  variant gives the written form. Whisper large-v3-turbo is the second opinion because it is a
  different family: where it agrees with GigaAM (52% of clips) the labels have 2.31% errors and
  Ultra has 4.19%, so the kept clips still teach. The two GigaAM variants agree more often (67%)
  but on worse labels (2.89%), because they share their mistakes. Large-v3 instead of turbo gives
  the same result (53%, 2.46%) at 1.7 times the cost.
- **Hebrew.** Of what ran here, the Hebrew Parakeet we ship is best: 20.88% on FLEURS Hebrew,
  against 25.50% for OpenAI's Whisper large-v3 and 29.54% for its turbo. ivrit.ai's Whisper
  large-v3 could not be measured, because the rules allowed downloads from `handy-computer` only and
  ivrit.ai publishes ggml files (the fork has a loader for them). ivrit.ai's own board gives it
  17.4% on FLEURS Hebrew. The same board gives OpenAI's large-v3 26.2% and turbo 28.9%, and we
  measured 25.50% and 29.54%, so its numbers carry over to our scoring within about a point.
  Measuring ivrit.ai's model here is the first thing to do before Hebrew labelling. The Hebrew
  Parakeet was trained on labels from ivrit.ai's turbo, so the two will share errors, and no
  independent open model is close (Nemotron 3.5 Transcribe claims 20.97%). Hebrew labels will be
  far noisier than English or Russian ones: the Hebrew Parakeet and Whisper large-v3 agree within
  5% on only 16% of the clips.

Two findings change the plan in `TRAINING.md`:

1. **Whisper large-v3 is a good Russian teacher on read speech and a bad one on short commands.**
   It has the fewest errors on Russian FLEURS (3.97%) and beats Ultra on Russian LibriSpeech
   (9.83% against 11.27%), but on Golos and SOVA it makes 17 to 19% errors. Part of that is
   writing: in 99 of the 600 Golos Crowd clips it writes digits where the reference spells the
   number, and it writes "HD" for "эйч ди". `TRAINING.md` says not to use Whisper for Russian. As a
   second opinion it works well.
2. **A teacher close to Ultra filters out what Ultra should learn.** Fluid Speech Pro (Ultra's
   sibling) and GigaAM agree on 61% of Russian clips with 2.41% label errors, but Ultra already
   makes only 3.19% errors on those clips. With Whisper as the second opinion Ultra makes 4.19 to
   4.52% errors on the kept clips. The second opinion must come from another family than Ultra's.

## How it was measured

- **Sets.** English: the 647 English FLEURS test clips. Russian: the 775 Russian FLEURS test clips,
  and 600 test clips from each of Russian LibriSpeech, Golos Farfield, Golos Crowd and SOVA
  RuDevices (the clips of `boards/`). Hebrew: the 108 FLEURS Hebrew clips, converted from 32-bit
  float to 16-bit WAV by `make_he_inputs.py`. Noise: `pink5` (pink noise 5 dB under the speech) and
  `voice5` (another FLEURS clip of the same language 5 dB under the speech) from
  `boards/noise_conditions.py`, 100 English and 100 Russian clips each.
- **Scoring.** `train/score.py`'s import of the scorecard's `norm` and `wer_counts`, with jiwer
  4.0.0. `score.py` itself handles only English and Russian, so `tally.py` calls the same
  `wer_counts` for Hebrew too. Punctuation and capitals use the scorecard's `punctuation_and_case`
  on the FLEURS sets, the only ones whose references are written text. Hebrew has no capitals.
- **Numbers.** The scorecard does not normalize numbers, so "100%" against "one-hundred percent"
  is three errors. 122 of 647 English and 155 of 775 Russian FLEURS references hold digits. The
  column "without digits" is the same scoring on the clips whose reference has no digit. GigaAM-v3
  RNNT spells every number, which costs it 7.06% against 3.33% without digits.
- **Runtime.** Each GGUF model ran in the fork's `transcribe-cli` (fork commit `53f327e4`) with the
  set's language as a hint, six threads, Q8_0 weights unless the table says otherwise, and eight
  clips per call on the graphics chip. On 80 English clips Whisper large-v3 gave the same text,
  character for character, with eight clips per call as with one, 1.7 times faster
  ([results/batch8-check.json](results/batch8-check.json)). Phone-class models ran one clip at a
  time on the processor only.
- **Speed** is seconds of computing per hour of audio, without loading the model. Three other
  agents used this Mac at the same time for most of the night (load average up to 22 on 14
  cores, the graphics chip shared), so speeds of one model differ by up to two times between sets.
  Short clips cost Whisper the most, because it always encodes 30 seconds. Treat the speeds as rough.
- **Failures.** `empty`: words in the reference and none in the output. `wrong alphabet`: most
  letters not Latin (English), Cyrillic (Russian) or Hebrew. `runaway`: more than twice the
  reference's words plus two. `followed the second voice`: a `voice5` clip whose output is closer to
  the background clip's words than to the speaker's.

## Results

Word errors in percent, lowest FLEURS first. Ultra is measured as the app ships it (Q4_K_M, on the
processor); the teachers ran at Q8_0 on the graphics chip, and Fluid Speech Pro at full precision in
PyTorch. "4 board sets" is the four Russian board sets pooled by words. Ultra's speed here is from
its first run, under the heaviest load of the night; run again later it took 129 seconds per hour
of English FLEURS. Whisper large-v3's English FLEURS ran one clip per call (623 seconds per hour),
its other sets eight.

### English

| model | FLEURS | FLEURS without digits | pink noise | second voice | punct. F1 | capitals F1 | s per audio hour | file, run as | license; output term | failures |
|---|---|---|---|---|---|---|---|---|---|---|
| Qwen3-ASR 1.7B | 3.75 | 3.30 | 7.16 | 29.00 | 0.86 | 0.92 | 102 | 2.19 GB, Q8_0, Metal | Apache-2.0; none | 3 runaway, 9 followed the second voice |
| Canary-Qwen 2.5B | 4.47 | 3.63 | 7.53 | 31.95 | 0.72 | 0.92 | 95 | 2.80 GB, Q8_0, Metal | CC BY 4.0; none | 1 runaway, 11 followed the second voice |
| Whisper large-v3 | 4.69 | 4.25 | 8.84 | 34.75 | 0.83 | 0.92 | 571 | 1.67 GB, Q8_0, Metal | Apache-2.0 (MIT code); none | 2 runaway, 19 followed the second voice |
| **Parakeet Ultra, shipped** | 4.84 | 4.35 | 7.34 | 19.74 | 0.83 | 0.93 | 206 | 0.49 GB, Q4_K_M, processor | CC BY 4.0; none | 1 runaway, 6 followed the second voice |
| **Fluid Speech Pro** | 4.85 | 4.28 | 7.39 | 12.49 | 0.85 | 0.93 | 47 | 2.51 GB, F32, PyTorch on MPS, greedy | CC BY 4.0; none | 2 followed the second voice |
| Whisper large-v3-turbo | 4.95 | 4.52 | 9.07 | 30.50 | 0.83 | 0.92 | 217 | 0.89 GB, Q8_0, Metal | MIT; none | 1 runaway, 15 followed the second voice |
| Canary-1b-v2 | 4.97 | 4.49 | 7.76 | 33.16 | 0.85 | 0.92 | 42 | 1.14 GB, Q8_0, Metal | CC BY 4.0; none | 16 followed the second voice |
| TheStage thewhisper-large-v3-turbo | 5.04 | 4.41 | 7.95 | 14.03 | 0.83 | 0.93 | 231 | 0.89 GB, Q8_0 (converted here), Metal | CC BY 4.0; none | 6 followed the second voice |
| Cohere Transcribe 03-2026 | 5.43 | 4.72 | 7.34 | 28.20 | 0.83 | 0.91 | 68 | 2.41 GB, Q8_0, Metal | Apache-2.0; none | 2 runaway, 10 followed the second voice |
| Voxtral Mini 4B Realtime | 7.05 | 6.59 | 11.18 | 42.98 | 0.83 | 0.92 | 455 | 2.83 GB, Q4_K_M, Metal | Apache-2.0; none | 27 empty, 1 runaway, 9 followed the second voice |

### Russian

| model | FLEURS | FLEURS without digits | RuLS | Golos far | Golos crowd | SOVA | pink noise | second voice | 4 board sets | punct. F1 | capitals F1 | s per audio hour | file, run as | license; output term | failures |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Whisper large-v3 | 3.97 | 3.08 | 9.83 | 17.28 | 18.99 | 18.16 | 10.73 | 19.66 | 14.52 | 0.92 | 0.95 | 528 | 1.67 GB, Q8_0, Metal | Apache-2.0 (MIT code); none | 11 wrong alphabet, 2 runaway, 9 followed the second voice |
| Voxtral Mini 4B Realtime | 4.44 | 3.81 | 10.92 | 40.64 | 25.25 | 17.97 | 15.99 | 23.17 | 19.28 | 0.91 | 0.94 | 544 | 2.83 GB, Q4_K_M, Metal | Apache-2.0; none | 171 empty, 43 wrong alphabet, 1 runaway, 8 followed the second voice |
| GigaAM-v3 e2e RNNT | 4.52 | 3.28 | 6.71 | 6.45 | 14.15 | 13.61 | 8.29 | 29.76 | 9.67 | 0.91 | 0.92 | 40 | 0.27 GB, Q8_0, Metal | MIT; none (Sber, see sanctions note) | 1 empty, 13 wrong alphabet, 2 runaway, 13 followed the second voice |
| **Fluid Speech Pro** | 4.68 | 4.02 | 10.74 | 7.13 | 3.66 | 15.14 | 11.90 | 15.57 | 10.17 | 0.93 | 0.93 | 35 | 2.51 GB, F32, PyTorch on MPS, greedy | CC BY 4.0; none | 1 empty, 16 wrong alphabet, 1 runaway, 3 followed the second voice |
| **Parakeet Ultra, shipped** | 4.91 | 4.07 | 11.27 | 6.60 | 4.10 | 15.33 | 12.22 | 19.13 | 10.45 | 0.92 | 0.93 | 418 | 0.49 GB, Q4_K_M, processor | CC BY 4.0; none | 11 wrong alphabet, 2 runaway, 6 followed the second voice |
| Whisper large-v3-turbo | 5.07 | 3.56 | 10.22 | 18.11 | 19.40 | 17.15 | 12.70 | 25.72 | 14.62 | 0.92 | 0.93 | 351 | 0.89 GB, Q8_0, Metal | MIT; none | 10 wrong alphabet, 2 runaway, 10 followed the second voice |
| Qwen3-ASR 1.7B | 5.09 | 4.15 | 16.28 | 21.74 | 16.41 | 17.97 | 18.17 | 27.15 | 17.50 | 0.93 | 0.94 | 129 | 2.19 GB, Q8_0, Metal | Apache-2.0; none | 7 wrong alphabet, 2 runaway, 7 followed the second voice |
| Canary-1b-v2 | 6.91 | 5.52 | 19.98 | 14.94 | 8.94 | 19.54 | 16.26 | 35.12 | 17.32 | 0.92 | 0.94 | 52 | 1.14 GB, Q8_0, Metal | CC BY 4.0; none | 1 runaway, 12 followed the second voice |
| GigaAM-v3 RNNT | 7.06 | 3.33 | 4.46 | 4.00 | 2.35 | 10.45 | 10.95 | 30.50 | 5.56 | 0.00 | 0.00 | 39 | 0.27 GB, Q8_0, Metal | MIT; none (Sber, see sanctions note) | 4 empty, 1 runaway, 8 followed the second voice |

### Hebrew

| model | FLEURS | FLEURS without digits | punct. F1 | capitals F1 | s per audio hour | file, run as | license; output term | failures |
|---|---|---|---|---|---|---|---|---|
| Hebrew Parakeet, shipped | 20.88 | 19.94 | 0.65 |  | 41 | 0.74 GB, Q8_0, Metal | CC BY 4.0; none | none |
| Whisper large-v3 | 25.50 | 25.11 | 0.64 |  | 401 | 1.67 GB, Q8_0, Metal | Apache-2.0 (MIT code); none | 1 wrong alphabet |
| Whisper large-v3-turbo | 29.54 | 29.92 | 0.55 |  | 252 | 0.89 GB, Q8_0, Metal | MIT; none | 1 wrong alphabet |

Voxtral Mini 4B Realtime returned empty text for 134 of the 600 Golos Farfield clips and 31 of
the Golos Crowd ones, which is most of its loss there. GigaAM-v3 e2e loses on Golos Crowd because it
writes digits (72 of 600 clips) where the references spell numbers.

## Agreement

The plan keeps a clip only when two teachers agree. `agree.py` takes the clip's word error rate of
one teacher's text against the other's as their disagreement. The table gives, at 5% (about one
word in a FLEURS sentence), the share of clips kept, the errors of the first teacher's labels on the
kept clips, and the errors Ultra makes on the same clips, which is what training can still teach.
All clean and noisy sets of the language are pooled.

| pair, all sets of the language | clips | kept at 5% | errors of the first one's labels on kept | of the second one's | Ultra on kept | Ultra on all | kept, labels: FLEURS | pink noise | second voice |
|---|---|---|---|---|---|---|---|---|---|
| English: Qwen3-ASR + TheStage Whisper (chosen) | 847 | 62% | 2.42% | 2.87% | 3.39% | 6.82% | 69%, 2.49% | 46%, 2.18% | 35%, 1.75% |
| English: Qwen3-ASR + Canary-Qwen | 847 | 66% | 2.75% | 3.07% | 4.03% | 6.82% | 72%, 2.38% | 62%, 3.32% | 31%, 7.93% |
| English: Qwen3-ASR + Fluid Speech Pro | 847 | 66% | 2.82% | 3.26% | 3.51% | 6.82% | 72%, 2.56% | 49%, 2.64% | 42%, 6.12% |
| English: Qwen3-ASR + Whisper large-v3 | 847 | 70% | 3.23% | 3.50% | 4.06% | 6.82% | 76%, 2.76% | 51%, 2.22% | 46%, 9.83% |
| English: Qwen3-ASR + Whisper large-v3-turbo | 847 | 67% | 3.26% | 3.57% | 3.82% | 6.82% | 74%, 2.81% | 50%, 2.65% | 42%, 9.43% |
| English: Fluid Speech Pro + TheStage Whisper | 847 | 62% | 3.05% | 3.11% | 3.43% | 6.82% | 66%, 3.08% | 48%, 3.02% | 45%, 2.84% |
| Russian: GigaAM RNNT + Whisper large-v3-turbo (chosen) | 3375 | 52% | 2.31% | 2.41% | 4.19% | 8.75% | 57%, 1.46% | 29%, 2.69% | 15%, 2.82% |
| Russian: GigaAM RNNT + Whisper large-v3 | 3375 | 53% | 2.46% | 2.44% | 4.52% | 8.75% | 58%, 1.64% | 37%, 3.60% | 17%, 3.03% |
| Russian: GigaAM RNNT + GigaAM e2e | 3375 | 67% | 2.89% | 3.03% | 5.82% | 8.75% | 63%, 2.09% | 44%, 3.58% | 27%, 6.74% |
| Russian: GigaAM RNNT + Fluid Speech Pro | 3375 | 61% | 2.41% | 2.60% | 3.19% | 8.75% | 55%, 1.57% | 25%, 3.17% | 14%, 3.75% |
| Russian: GigaAM RNNT + Qwen3-ASR | 3375 | 45% | 2.32% | 2.59% | 3.78% | 8.75% | 52%, 1.46% | 25%, 2.74% | 14%, 3.48% |
| Hebrew: Hebrew Parakeet + Whisper large-v3 | 108 | 16% | 5.18% | 5.83% |  |  | 16%, 5.18% |  |  |
| Hebrew: Hebrew Parakeet + Whisper large-v3-turbo | 108 | 13% | 6.28% | 7.95% |  |  | 13%, 6.28% |  |  |

**TheStage's Whisper with Fluid Speech Pro.** On English FLEURS they agree within 5% on 66.5% of
the clips, and the agreed labels have 3.08% errors with Pro's text and 3.18% with TheStage's. With
pink noise they agree on 48% (3.02%), with a second voice on 45% (2.84%). Over all English sets:
62% kept, 3.05% errors. But Ultra makes only 3.23% errors on the kept FLEURS clips, so this pair
keeps the clips Ultra already gets right; Qwen3-ASR with TheStage gives cleaner labels (2.42%) on
the same share.

At other thresholds, for the chosen pairs (share kept, label errors):

| pair | 0% | 5% | 10% | 20% |
|---|---|---|---|---|
| English: Qwen3-ASR + TheStage Whisper (chosen) | 48%, 1.93% | 62%, 2.42% | 82%, 3.13% | 94%, 3.93% |
| English: Fluid Speech Pro + TheStage Whisper | 47%, 2.31% | 62%, 3.05% | 85%, 4.09% | 96%, 4.91% |
| Russian: GigaAM RNNT + Whisper large-v3-turbo (chosen) | 49%, 2.17% | 52%, 2.31% | 61%, 3.33% | 77%, 4.77% |
| Russian: GigaAM RNNT + GigaAM e2e | 64%, 2.62% | 67%, 2.89% | 76%, 3.75% | 87%, 5.12% |

**A word vote of three** is cheap. The other two transcripts are aligned to the first one's words
and each position takes the word two of three agree on. It keeps every clip:

| three teachers | first one alone | vote, every clip | two of three agree at 5%: kept, errors |
|---|---|---|---|
| English: Qwen3-ASR, TheStage, Fluid Pro | 7.00% | 5.29% | 83%, 3.28% |
| English: Qwen3-ASR, Canary-Qwen, Fluid Pro | 7.00% | 6.11% | 83%, 3.95% |
| Russian: GigaAM RNNT, Fluid Pro, Whisper large-v3 | 7.68% | 6.44% | 79%, 3.44% |
| Russian: GigaAM e2e, GigaAM RNNT, Whisper large-v3 | 8.54% | 7.30% | 81%, 3.80% |

Pairs remain better for labels. The chosen pairs give 2.42% errors on 62% of the English clips and
2.31% on 52% of the Russian ones; a vote labels every clip at 5.3 to 7.3%. A vote is a fair way to
label the clips a pair drops, if those are wanted.

Two limits of these numbers:

- **Russian keeps few clips because of writing, not only of words.** Golos and SOVA clips are three
  to six words long, so one differing word is more than 5%, and Whisper writes digits and Latin
  letters where GigaAM spells words. Comparing the two after spelling numbers out would keep more
  clips; that was not tested.
- **Hebrew.** The Hebrew Parakeet and Whisper large-v3 agree within 5% on 16% of the 108 clips, and
  the kept labels have 5.18% errors. Within 20% they agree on 63%, with 14.96% errors.

## Phone class

These are the models the coming iPhone model must beat. All ran on this Mac's processor (six
threads, one clip at a time), because an iPhone app in the background cannot use the graphics chip.
"no" means the model does not cover the language. Peak memory is `/usr/bin/time`'s peak footprint
of the process.

| model | English FLEURS | pink noise | second voice | Russian FLEURS | 4 Russian board sets | Russian noise (pink, voice) | Hebrew FLEURS | file | peak memory | s per audio hour of English FLEURS (processor) | license | failures |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **Parakeet Ultra, shipped** (Q4_K_M) | 4.84 | 7.34 | 19.74 | 4.91 | 10.45 | 12.22, 19.13 | no | 0.49 GB | 0.64 GB | 129 | CC BY 4.0 | 11 wrong alphabet, 3 runaway, 12 followed the second voice |
| Fluid Speech Mini (ONNX, onnxruntime) | 5.38 | 8.61 | 11.27 | no | no | no | no | 0.30 GB | 1.13 GB | 85 | CC BY 4.0 | 2 followed the second voice |
| Whisper small (Q8_0) | 6.96 | 15.53 | 37.98 | 10.94 | 27.62 | 31.67, 36.66 | 44.53 | 0.27 GB | 0.28 GB | 255 | Apache-2.0 | 9 empty, 32 wrong alphabet, 10 runaway, 26 followed the second voice |
| Apple SpeechTranscriber (macOS 27) | 8.05 | 14.69 | 46.63 | no | no | no | no | 0.38 GB on disk, system asset | 0.14 GB | 61 | Apple SDK terms | 1 runaway, 13 followed the second voice |
| Parakeet TDT-CTC 110M (Q8_0) | 8.60 | 13.61 | 41.81 | no | no | no | no | 0.14 GB | 0.31 GB | 26 | CC BY 4.0 | 1 runaway, 9 followed the second voice |
| Canary 180M flash (Q8_0) | 8.60 | 13.10 | 50.28 | no | no | no | no | 0.22 GB | 0.58 GB | 50 | CC BY 4.0 | 29 empty, 1 runaway, 7 followed the second voice |
| Moonshine streaming medium (Q8_0) | 8.88 | 18.15 | 42.84 | no | no | no | no | 0.30 GB | 0.62 GB | 101 | MIT | 12 empty, 2 runaway, 8 followed the second voice |
| Moonshine streaming small (Q8_0) | 9.58 | 21.66 | 57.30 | no | no | no | no | 0.20 GB | 0.44 GB | 72 | MIT | 2 empty, 3 runaway, 12 followed the second voice |
| Whisper base (Q8_0) | 10.25 | 25.96 | 57.39 | 22.18 | 44.82 | 55.21, 70.30 | 64.29 | 0.08 GB | 0.22 GB | 75 | Apache-2.0 | 7 empty, 100 wrong alphabet, 19 runaway, 20 followed the second voice |
| Nemotron 3.5 ASR streaming 0.6B (Q8_0) | 11.42 | 16.14 | 61.83 | 12.40 | 17.56 | 30.66, 41.82 | 46.49 | 0.75 GB | 0.72 GB | 111 | OpenMDW-1.1 | 63 empty, 40 wrong alphabet, 4 runaway, 20 followed the second voice |
| Moonshine base (Q8_0) | 13.08 | 27.97 | 66.65 | no | no | no | no | 0.08 GB | 0.20 GB | 45 | MIT | 34 empty, 3 runaway, 12 followed the second voice |

Notes on the phone class:

- **The bar is Ultra and Fluid Speech Mini.** Mini, a 0.30 GB file, makes 5.38% errors on English
  FLEURS against Ultra's 4.84%, and with a second voice in the background 11.27% against 19.74%,
  the best of every model measured here. It is English only. No other small open model is close:
  the best, Whisper small, makes 6.96% in English and 10.94% on Russian FLEURS (Ultra 4.91%).
- **Apple SpeechTranscriber** covers English only on macOS 27: Russian and Hebrew are not among its
  supported locales. The English asset was already on this Mac (`installedLocales` listed en-US
  and the asset `com.apple.speech.asr.transcription.en` was on disk, although `AssetInventory`
  answered "supported"). No download was requested, and the asset folder was the same after the
  run. Recognition runs in a system service, `localspeechrecognition`; the peak memory shown adds
  its largest resident size during the English FLEURS run (128 MB) to our tool's. Apple chooses
  the hardware, so its speed is not a processor-only figure.
- **Nemotron 3.5 ASR streaming 0.6B** answers "unsupported language" to any language hint, so its
  first pass gave empty text for every clip; it ran again without a hint (`run.py` now retries
  when every text is empty). Run offline on whole clips, it makes about two and a half times
  Ultra's errors (11.42% English and 12.40% Russian FLEURS). NVIDIA's card lists Hebrew and
  `handy-computer`'s does not; without a hint it wrote 23 of the 108 Hebrew clips in another
  alphabet.
- **Fluid Speech Mini** ran from FluidVoice's ONNX files (commit `fc592620`) in onnxruntime 1.32.0
  from PyPI, on the processor, with our own greedy loop (`fluid_mini_onnx.py`) and mel features from
  NeMo's v3 front end (`mini_features.py`). Its encoder uses 2-bit matrix products, which
  onnxruntime 1.23.2 refuses. FluidVoice's own figure is 4.54% over eight English sets. Its memory
  and speed are those of a Python process that also holds every clip's features, so they overstate
  what the model needs. **Pico** is not published as files ("coming soon", 159 MB, 4.64% by
  FluidVoice's figure), so it was not run.
- **Speed** is English FLEURS only, one clip at a time, six threads. Ultra's speed comes from a
  second run at the end of the night, under the same load as the other phone-class models; its
  first run, under three other agents' load, was 204 seconds per audio hour.
- Moonshine base, Canary 180M flash and Moonshine streaming medium return empty text for some
  clips (34, 29 and 12), mostly with a second voice in the background.

## Not measured here

| Model | Why | What measuring it would cost |
|---|---|---|
| NVIDIA Nemotron 3.5 Transcribe 30B-A4B | 34B parameters (4.3B active), Mamba and MoE, no architecture in the fork. NVIDIA's GGUF is for its own NeMo-Speech.cpp. Claims English 4.71 on the leaderboard's 9 public sets, Russian FLEURS 3.80, Hebrew FLEURS 20.97. OpenMDW-1.1, which says it "does not impose any restrictions or obligations with respect to any use, modification, or sharing of any outputs". | The FP8 weights fit one H100. Our 8.3 hours of test audio at the leaderboard's 418 times real time is two minutes of compute; download and setup make it about one to two GPU-hours, 2.50 to 5 USD. It is the only open model that might beat the Hebrew Parakeet and also covers Russian. |
| Salesforce SOV-Transcribe-1 | 26.6B (4.6B active), Whisper encoder with a Gemma 4 decoder, no architecture in the fork. No Russian, no Hebrew. Apache-2.0. | About one GPU-hour, 2.50 USD, English only. |
| Mistral Voxtral Small 24B | Q4_K_M is 14.3 GB, more than this Mac had free. No Russian or Hebrew in its list. Apache-2.0. | About one GPU-hour, 2.50 USD. |
| ivrit.ai Whisper large-v3 and turbo | Published as ggml `.bin` files, which the fork can load, but only `handy-computer` downloads were allowed. Apache-2.0, no term on outputs. | Nothing: 3.1 GB or 1.6 GB, and about 20 minutes on this Mac. It needs a yes to the download. |
| Musci-ASR-qwen-1019, orukqwen-asr-1.7b (and v2) | Fine-tunes of Qwen3-ASR 1.7B for English, Apache-2.0. Not on `handy-computer`; community GGUF files exist, and the fork has `convert-qwen3_asr.py`. Claims 4.36 and 4.66 on the leaderboard's sets. | Nothing on this Mac once a download is allowed. They are the likeliest models to beat Qwen3-ASR in English. |
| IBM Granite Speech 4.1 2B | Dropped to keep the download total under 25 GB (see Downloads). English only here. | 2 GB and 15 minutes on this Mac. |
| Voxtral Mini 3B | Dropped for the same reason. Voxtral Mini 4B Realtime stands for the family. | 3 GB and 15 minutes on this Mac. |
| Fun-ASR MLT Nano, Breeze-ASR-25, MOSS, Granite plus and NAR, Parakeet 1.1B, Canary 1B flash | On `handy-computer`, but none covers Russian or Hebrew; not run, for the download budget and time. | Small: 1 to 3 GB and 10 to 20 minutes each on this Mac. |
| OzLabs Caspi 1.7B (Hebrew) | CC BY-NC 4.0, so its labels cannot train a commercial model. | Not worth measuring. |

## Licenses and terms on training with output

| Model | Parameters | English, Russian, Hebrew | License of the weights | Term on training with its output |
|---|---|---|---|---|
| Qwen3-ASR 1.7B | about 2.0B with its audio encoder | yes, yes, no | Apache-2.0 | none |
| Canary-Qwen 2.5B | 2.5B | yes, no, no | CC BY 4.0 | none |
| Cohere Transcribe 03-2026 | about 2.0B (its F16 file is 4.1 GB) | yes, no, no | Apache-2.0, gated behind a contact form on Hugging Face | none |
| Whisper large-v3 | 1.55B | yes, yes, yes | Apache-2.0 on the hub, MIT for the code | none |
| Whisper large-v3-turbo | 0.81B | yes, yes, yes | MIT | none |
| TheStage thewhisper-large-v3-turbo | 0.81B | yes (a fine-tune for English) | CC BY 4.0 | none |
| Canary-1b-v2 | about 1B | yes, yes, no | CC BY 4.0 | none |
| Voxtral Mini 4B Realtime | 4.4B | yes, yes, no | Apache-2.0 | none |
| GigaAM-v3 RNNT and e2e RNNT | 220 to 240M | no, yes, no | MIT | none; Sber is under sanctions in the EU, the UK and the US, and `TRAINING.md` already asks a lawyer |
| Hebrew Parakeet (thewh1teagle) | 0.6B | Hebrew only | CC BY 4.0 | none |
| Parakeet Ultra | 0.6B | yes, yes, no | CC BY 4.0 | none |
| Fluid Speech Pro, Mini | 0.63B; Mini not stated | Pro: yes, yes, no; Mini: English | CC BY 4.0 | none |
| Nemotron 3.5 ASR streaming 0.6B | 0.64B | yes, yes, Hebrew on NVIDIA's card | OpenMDW-1.1 | none, in words (quoted above) |
| Whisper small, base | 244M, 74M | yes, yes, yes | Apache-2.0 | none |
| Moonshine streaming medium, small; Moonshine base | about 270M and 140M (from F32 file sizes); 61M | English only | MIT | none |
| Parakeet TDT-CTC 110M; Canary 180M flash | 110M; 180M | English only (Canary also de, es, fr) | CC BY 4.0 | none |

CC BY 4.0, Apache-2.0 and MIT cover the weights only, and none of these licenses or cards says
anything about the text a model writes. OpenMDW-1.1 says so in words.

Closed services, read on 26 November 2026 (quotes under 30 words):

| Service | Training on its transcripts | Clause |
|---|---|---|
| OpenAI | No | Services Agreement 3.3(e): "use Output to develop artificial intelligence models that compete with OpenAI's products and services" |
| Google Speech-to-Text and Chirp | No | Service Specific Terms 17(b): output may not be used to "create or improve models similar to a Google Model" |
| Microsoft Azure Speech | No | Product Terms: "will not use … to create, train, or improve (directly or indirectly) a similar or competing product or service" |
| Amazon Transcribe | No | Service Terms 50.5: "you may not use an AI Service to generate Content for the express purpose of training an AI model or service" |
| Deepgram | No | "use or access our Services or any Output for competitive purposes, including model training" |
| AssemblyAI | No | 2.4(i): "use or otherwise exploit the Services or any Output to develop, train, optimize or improve" a speech model |
| Soniox | No | "You may not use the Services, outputs, or any data derived from the Services to train, fine-tune, improve, distill" |
| Speechmatics | No | 4.3: "You shall not use the Software to create, train, or improve (directly or indirectly) a similar or competing product" |
| Gladia | No for Gladia Inc.; not stated for Gladia SAS | "use the Services or Output in datasets for AI/ML training without authorization" |
| Rev.ai | Most likely no | The acceptable use policy forbids building a competing product; no clause names training. |
| ElevenLabs Scribe | No | Prohibited Use Policy 12: "Using our Services or Output to develop, train, fine-tune, or improve any AI model or service" |

## Labelling cost

`cost.py` takes the published GPU speeds from `notes/compute.md`, which are H200 figures from the
leaderboard. Parakeet ran at 4,693 times real time on an H100 and 6,322 on an H200, so an H100 is
counted as 0.74 of an H200; the two figures come from different reports, so the factor is rough.
GigaAM, Cohere and Voxtral have no published GPU speed and are scaled from a model of the same kind
by the ratio of their speeds on this Mac. The figures are good to about two times. Storage and
download of the audio are not included; `notes/compute.md` prices those.

| teacher | H100, times real time | where the speed comes from | this Mac, times real time | GPU-hours for 10,000 h | USD |
|---|---|---|---|---|---|
| Qwen3-ASR 1.7B | 621 | published | 34 | 16.1 | 40 |
| TheStage thewhisper-large-v3-turbo | 601 | same network as whisper-large-v3-turbo | 16 | 16.7 | 42 |
| GigaAM-v3 RNNT | 4832 | scaled from parakeet by Mac speeds | 90 | 2.1 | 5 |
| GigaAM-v3 e2e RNNT | 4847 | scaled from parakeet by Mac speeds | 90 | 2.1 | 5 |
| Whisper large-v3-turbo | 601 | published | 18 | 16.7 | 42 |
| Whisper large-v3 (and ivrit.ai's, the same network) | 350 | published | 8 | 28.6 | 72 |
| Hebrew Parakeet | 4693 | same network as parakeet | 87 | 2.1 | 5 |
| Canary-Qwen 2.5B | 655 | published | 38 | 15.3 | 38 |
| Fluid Speech Pro | 4693 | same network as parakeet | 89 | 2.1 | 5 |
| Cohere Transcribe | 915 | scaled from canary-qwen-2.5b by Mac speeds | 54 | 10.9 | 27 |
| Canary-1b-v2 | 1376 | published | 86 | 7.3 | 18 |
| Voxtral Mini 4B Realtime | 148 | scaled from qwen3-asr-1.7b by Mac speeds | 8 | 67.5 | 169 |

## Fluid Speech Pro

Measured in PyTorch with the pilot's environment (`fluid_pro.py`), from
`FluidVoice-Labs/fluid-speech-pro` at commit `46027a3b`, file `model.safetensors`, SHA-256
`6be334c4679df6226ce0dc66b8029c816ea81645b0df2016729f618b99a42cba`.

- **The file has no extra block.** Its 723 tensors have the names and shapes of
  parakeet-tdt-0.6b-v3, and FluidVoice's card says "The Transformers weights leave out the model's one
  small extra block and decode greedily." So no block was written: the file loads into the v3
  architecture through the same name mapping `train/ultra.py` uses for Ultra. All 723 tensors loaded;
  only the two fixed tables of the audio front end were not in the file. The model with the block is
  FluidVoice's `.nemo` file (2.6 GB), which was not downloaded. Nothing from FluidVoice was run.
- **Decoding** is `ultra.greedy_tdt` with the engine's settings. FluidVoice's leaderboard figures used
  beam search with 4 beams, which their card says makes about 0.6% fewer errors.
- **The load is right.** FluidVoice publishes 4.35% on Russian FLEURS for Pro against 4.92% for v3,
  12% fewer, and Moondream publishes 12% fewer for Ultra against v3. So Pro and Ultra should be about
  equal on Russian FLEURS under one scoring. We measured 4.68% for Pro and 4.91% for Ultra. A
  wrong load gives nonsense, not a 5% difference. Before the full run, a check on the first 40
  FLEURS clips of each language gave 3.72% and 2.82% (Ultra 4.73% and 2.54%;
  [results/fluid-speech-pro-check.json](results/fluid-speech-pro-check.json)).
- **What it is.** Pro equals Ultra on clean English (4.85% against 4.84%) and is a little better on
  clean Russian, and it is much better with a second voice in the background: 12.49% against 19.74%
  in English and 15.57% against 19.13% in Russian. That is the target for our noise training. Ultra
  here is the shipped Q4_K_M file and Pro is full precision, which may account for a few tenths.

## What failed and was redone

- **Nemotron 3.5 ASR streaming 0.6B** answered "unsupported language" to the language hint, so its
  first pass gave empty text for every clip. It ran again without a hint.
- **Whisper large-v3 on Hebrew** crashed the runner the first time: the model wrote a broken UTF-8
  sequence. `run.py` now keeps such bytes as U+FFFD and the set ran again.
- **Fluid Speech Mini** failed in onnxruntime 1.23.2, which has no 2-bit matrix product; it ran in
  1.32.0.
- **The queue was restarted three times**: to add TheStage's model, to switch to eight clips per
  call, and to put the phone class after Fluid Speech Pro. Each restart lost at most one set, which
  then ran again. The restarts also caused the duplicate downloads described below.
- **Granite Speech 4.1 2B and Voxtral Mini 3B were not run,** for the download budget.
- **Not done:** ivrit.ai's Hebrew Whisper (download not allowed), FluidVoice's `.nemo` Pro with its
  extra block (not downloaded), and the large models in the table above.

## Downloads

- **22.00 GB downloaded** in 33 files, each pinned to a commit, with its SHA-256 in
  [results/downloads.json](results/downloads.json). Every large file matches the SHA-256 Hugging
  Face lists for that commit.
- **Wasted transfers.** Each restart of the queue left the old queue's background download of the
  Qwen3-ASR file running, and three downloads of it ran at once. I stopped two; the file that
  stayed matches its SHA-256. The aborted transfers cost about 2 to 3 GB, which I did not measure.
  To keep the night's traffic near 25 GB, Granite Speech 4.1 2B was dropped and Voxtral Mini 4B
  Realtime was taken at Q4_K_M (2.83 GB) instead of Q6_K (3.66 GB). Besides the models, onnx 1.19.1
  and onnxruntime 1.23.2 and 1.32.0 came from PyPI (about 60 MB).
- **Already on this Mac and used as they were:** GigaAM-v3 RNNT Q8_0 (SHA-256 `130d5445...`),
  GigaAM-v3 e2e RNNT Q8_0 (`78d63b47...`), the shipped Ultra Q4_K_M (`c69b7a5f...`, the same file as
  `handy-computer/parakeet-ultra-gguf`'s) and the shipped Hebrew Parakeet Q8_0 (`25fec567...`,
  `thewh1teagle` revision `f8392f9c`).
- **Made here:** TheStage's model as `thewhisper-large-v3-turbo-Q8_0.gguf` (SHA-256 `52903c50...`),
  from its own `model.safetensors` (F32) by the fork's `convert-whisper.py` and `transcribe-quantize`,
  unedited. The repository has no `tokenizer.json`, which the converter needs, so Transformers'
  `WhisperTokenizerFast` built it from the repository's own `vocab.json` and `merges.txt` (51,866
  tokens, as the config says).
- **Deleted after measuring, because they lost clearly:** Canary-1b-v2, Cohere Transcribe and Voxtral
  Mini 4B Realtime, and TheStage's F32 `model.safetensors` once its GGUF was made. 12.38 GB stay in
  `~/.openramble/voice/teachers`.

## Files

- `common.py` sets, paths and the memory check, with the crowd board's sets (`crowd_en`,
  `crowd_ru`), the crowd gate's (`gate_<condition>_<language>`, the same conditions on the 1,029
  FLEURS clips whose sentence is not in the test) and Google SVQ's (`svq_<condition>_<language>`). `make_he_inputs.py` the Hebrew
  inputs file.
- `fetch.py` pinned downloads with SHA-256 checks. `ledger.py` rebuilds `results/downloads.json`.
- `bakeoff.py` runs the GGUF models one after another; `run.py` runs one model on the sets;
  `after.sh` was the order of the night's run. `thestage.sh` converts TheStage's model.
- `fluid_pro.py` Fluid Speech Pro in PyTorch. `mini_features.py` and `fluid_mini_onnx.py` Fluid
  Speech Mini in onnxruntime. `apple/main.swift` Apple's SpeechTranscriber. `ultra_full.py`
  Parakeet Ultra's published weights at full precision, for comparing with a vendor's number.
- `tally.py` scores, `agree.py` agreement and the vote, `cost.py` labelling cost, `tables.py` the
  tables above.
- Transcripts are in `~/.openramble/voice/teachers/out/<model>/<set>.jsonl`, outside the repository.
