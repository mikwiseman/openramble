# The trials, the combined run and the final stage

Money parts 2 to 4 of [TRAINING.md](../../TRAINING.md) run on the rented server as one command each.
Part 2 is five small trials, each proven alone. Part 3 combines the trials that passed. Part 4
starts by averaging the combined run's last checkpoints. Every command builds its own data mix,
trains, measures, and writes its result against the plan's own rule.

```
cd ~/Documents/Code/openramble/research/voice-2026-11/train && source env.sh
$TRAIN_PY trials/run.py prepare part2 --dry-run   # every download and build the five trials need, and the GB
$TRAIN_PY trials/run.py prepare part2             # fetch and build them; safe to run again
$TRAIN_PY trials/run.py T1 --dry-run              # the mix, the steps and every command; writes nothing
$TRAIN_PY trials/run.py T1                        # one trial; `all` runs the five in order
python3 trials/report.py                          # every result against Ultra, in one table
$TRAIN_PY trials/run.py prepare combined          # the sources part 3 trains as they are, and the replay
$TRAIN_PY trials/run.py combined                  # part 3, from the trials that passed
$TRAIN_PY trials/run.py final                     # average, blend, measure
```

Before the first trial, two things happen once on this Mac:

```
$TRAIN_PY trials/sets.py                          # the step-9, cut and pieces test sets, from public FLEURS
python3 server/send_sets.py HOST                  # now also sends those sets
```

## What prepare does

`run.py prepare T1` (or T2 to T5, `part2` for all five, or `combined`) works out the hours each
source's mix draws, with the lock's hours standing in for what is not downloaded yet, and adds a
margin of a quarter. A source that a trial labels first draws the hours its labelling needs. Then
prepare runs `fetch/fetch.py get <source> --hours H` for exactly those sources, or gets the whole
source when the lock gives no hours per file. It always adds the test sets, the models, MUSAN and
RIRS_NOISES. After that it runs `data.build` for every source into `$M/<source>`, with the paths
fetch/README.md gives under `$DATA_ROOT`. Sources that the teachers label first go to
`$TRAIN_ROOT/unlabelled/<source>` instead, so no trial trains on their untrusted text.

Running prepare again is safe. fetch.py skips every file it already has, and a build step is
skipped when its inputs are the files it last built from. `--dry-run` prints every command and the
GB each download adds, read from the lock, and runs nothing. `--max-gb G` skips any download that
would take the new downloads past G GB, and says which. Common Voice is downloaded by hand, so when
its archive is absent prepare says so and goes on, and the mixes give its share to the other human
Russian sets. `prepare part2` downloads 409 GB, most of it the 1,402 hours of YODAS-Granary Russian
that T2 labels.

## What run.py does for a trial

The trials are data, in `trials.json`. For each trial, run.py works through these steps in order:

1. It makes `$M/trials/<name>/`, with links to every manifest the mix names and a `loader.json`. A
   source is found by the `source` of its rows anywhere under `$M`. The plan gives shares of
   trained hours, and the loader interleaves rows, so run.py divides each share by the seconds of
   audio that one drawn row of the source brings on average. A row over the loader's length limit
   brings none, because the loader drops it after drawing it.
2. It checks everything before anything is spent. Every source must exist, hold no test row, and
   hold the hours the mix draws from it. Every flag must be in train.py, every measured set must
   exist or be buildable, the noise folders must hold audio, and the disk must hold T3's
   checkpoints. run.py lists every problem at once and runs nothing while one remains.
3. It runs train.py. The steps are the trained hours times 3600, divided by the batch seconds.
   The batch seconds come from the verdict in part 1's `probe.json`, or are 300 without one. A
   run folder that holds checkpoints is resumed, and a finished run is measured again without
   training.
4. It runs `server/eval.sh` on the saved weights. For T3 it also runs eval.sh on every
   checkpoint, because train.py keeps only the two newest. run.py links each checkpoint's
   `weights.pt` as it appears and deletes the link once that checkpoint is measured.
5. It measures Ultra once on every set that part 1 did not measure, into
   `$TRAIN_ROOT/server/eval/ultra/`, next to part 1's results.
6. It writes `$TRAIN_ROOT/server/trials/<name>.json` with every number, each check of the rule,
   and the verdict. The verdict is pass, fail, or incomplete when a number is missing. The log of
   every command is beside it.

T2 and T3 label their sources first. T2 labels YODAS-Granary Russian with GigaAM-v3 and
merge_ru.py's default rule, in which the e2e variant must agree with RNNT. T3 labels the Knesset
with ivrit.ai's Whisper, checked by the Hebrew Parakeet (`label/label_he.py all`). Each labels
enough hours to keep what its mix needs. It divides the hours to keep by the share of hours the
rule kept in the labelling agent's latest `label/results/yield-<language>.json`, or by 50% when no
such file exists. T5 first adds Ultra's word times to its rows with `data.word_times`. The runner
times these steps and prices them in the result.

`measure.py` gives the scores that `score.py` does not give. These are the Hebrew word errors,
with `label/label_he.py`'s normalize and jiwer, and the words kept per language on the joined
clips, with `step9_score.py`'s `kept`. They also include the words lost at the cut ends, the
pieces of a file joined and scored, and the punctuation and capitals scores of the scorecard.
`recognize_ext.py` is `server/recognize.py` on Ultra with the Hebrew rows added first, and
`eval.sh --extend-vocab` uses it for T3 and for a combined run that includes T3.

## The trials, their hours and what they cost

Every trial starts from Ultra with AdamW, bfloat16 and the subsampler frozen. The peak learning
rate is 2e-5, with 300 warm-up steps and a cosine decay to a tenth of the peak, and a checkpoint
every 500 steps. Replay is 30% of the mix, and that replay is English 10%, Russian 5%, and 15%
shared equally by the 23 other languages. YODAS-Granary replays 21 of them, and FLEURS train
replays Maltese and Slovenian, which YODAS-Granary lacks. FLEURS train also stands beside
YODAS-Granary for the ten languages with under 80 hours in it. The loader's corruptions are
off in trials 2 to 5, and joined and cut items are off unless the trial is about them. The cost
below is the trained hours divided by a speed of 188 or 624 hours of audio per GPU-hour, the range
of the community runs in TRAINING.md, at 2.50 USD an hour on an H100.

**T1, noise.** A fixed copy of Ultra hears the clean clip, and the model hears the same clip with
strong real noise and rooms, from MUSAN and the simulated rooms of RIRS_NOISES, and must match
Ultra's encoder. It trains 300 hours, which are English 105 hours from LibriSpeech and
YODAS-Granary, Russian 105 hours from YODAS-Granary and the human Russian sets, and 90 hours of
replay. It takes 1.60 GPU-hours at 188 and 0.48 at 624, which is 3.99 or 1.20 USD, if distillation
trains as fast as the probe's full training. The trial passes with at least 10% fewer errors pooled
over the six noise sets, and with English and Russian FLEURS each within 0.1 points of Ultra.

**T2, Russian.** It first labels enough YODAS-Granary Russian to keep 400 hours. On YouTube audio
the default rule kept 35.7% of the hours (`label/results/yield-ru.json`), so it labels about 1,120
hours, which takes about 2.35 GPU-hours, or 5.90 USD, at the teachers' measured speed. It then
trains 600 hours, which are Russian 450 hours (the GigaAM labels 315 and the human Russian sets
135) and 150 hours of English and other replay. Training takes 3.19 GPU-hours at 188 and 0.96 at
624, which is 7.98 or 2.40 USD. The trial passes with at least 15% fewer errors pooled over the four
Russian board sets, English FLEURS within 0.1 points, and Russian punctuation and capitals on
FLEURS no worse than Ultra's.

**T3, Hebrew.** It extends the vocabulary with the Hebrew Parakeet's 1,014 pieces, trains the
prediction network and joint at 10 times the encoder's rate, and warms up for 500 steps. It first
labels about 300 hours of the Knesset to keep 150, at the 50% used without a Hebrew yield file,
which takes about 0.93 GPU-hours, or 2.30 USD. It trains 1,000 hours, which are Hebrew 500 hours
(the ivrit.ai crowd sets 350 and the labelled Knesset 150) and 500 hours of replay. It takes 5.32
GPU-hours at 188 and 1.60 at 624, which is 13.30 or 4.01 USD. The trial measures Hebrew FLEURS and
ivrit.ai's two test sets at each of its 24 checkpoints (with 300-second batches), which should add
under an hour of GPU time. Its checkpoints need about 62 GB of disk until they are measured. The
trial passes when the Hebrew errors fall across the checkpoints and end within 1.25 times the
Hebrew Parakeet's errors on Hebrew FLEURS, with English and Russian FLEURS each within 0.15 points.

**T4, two languages in one take.** Half the items are two or three utterances in different
languages, joined with their levels 0 to 25 dB apart. It trains 200 hours with the same English,
Russian and replay sources as T1. It takes 1.06 GPU-hours at 188 and 0.32 at 624, which is 2.66 or
0.80 USD. The trial passes when at least 95% of each language's words are kept on the pilot's 120
joined clips, with English and Russian FLEURS each within 0.1 points.

**T5, cut pieces.** Half the items are cut at a word, at the start, the end or both. It trains 200
hours with the same sources as T4, and it takes 1.06 GPU-hours at 188 and 0.32 at 624, which is
2.66 or 0.80 USD. Before training, it adds Ultra's word times to the 210 hours it draws.
`data.word_times` decodes one clip at a time, and on this Mac's graphics chip it needed 189 seconds
per hour of audio, so these word times may cost more than the training, between 2 and 11
GPU-hours (5 to 28 USD). The runner records the real figure. The trial passes with half as many
words lost at the cut ends as Ultra on the 200 cut FLEURS clips, a Russian penalty of at most 0.5
points in 20-second pieces, and English and Russian FLEURS each within 0.1 points.

All five trials train 2,300 hours, which take 12.2 GPU-hours at 188 and 3.7 at 624, or 31 or 9 USD.
With the labelling, the word times, the measuring and setup, the five trials should cost 25 to 85
USD, which is under part 2's cap of 150 USD.

## Part 3, the combined run

`run.py combined` reads every trial's verdict from `$TRAIN_ROOT/server/trials/`, or takes them
from `--passed T1,T3`. Each trial that passed adds its own thing, and a trial that failed leaves
it out:

- T1 turns its corruptions on, as T1 had them.
- T2 adds the GigaAM-labelled Russian and the human Russian sets.
- T3 adds `--extend-vocab` and `--head-lr-mult 10`, with the Hebrew sources.
- T4 adds joined items at a share of 0.1.
- T5 adds cut items at a share of 0.1. Ultra's word times go on a seeded 12% of every source's
  rows, and the loader cuts those rows at 0.1 / 0.12, so a tenth of the items are cut. Timing
  every row would cost about eight times as much.

The data is everything labelled and kept by then. That means every label output under
`$TRAIN_ROOT/labels`, read from `train.flac.jsonl` where fetch.py's prune kept a batch and from
`train.jsonl` otherwise, merged by source with each clip once. Russian labels come in only with
T2, and Hebrew labels only with T3. LibriSpeech keeps its own transcripts, because no builder for
Granary-v2's labels of English read speech exists yet. The replay is FLEURS train in 25 languages
and YODAS-Granary with Granary's labels in the 21 others. YODAS-Granary English or Russian with
Granary's labels replays too when no teacher labels for that language are in. Every source is
drawn in proportion to its hours, for 1.5 passes. Before training, 50 clips of every language are
held out of the mix, and `final` tunes on them.

Checkpoints fall at tenths of a pass, and each one is measured on the union of the five trials'
sets, the Hebrew ones only with T3. At the checkpoint closest to one pass, the run stops and judges
TRAINING.md's rule, "We stop if the first pass is not better than Ultra". It compares three
pooled numbers with Ultra's, which are FLEURS English and Russian, the Russian board, and the
noise sets. The run goes on only if it is better on average, meaning a mean relative change below
zero, and worse on none by more than 0.1 points. Otherwise it stops with a message that gives
the three numbers. A run at reduced scale records the verdict and goes on, so the whole chain can
be tested.

**Its size and cost.** The labelling agent's yields give the kept hours. They are 35.7% of the
labelled hours for Russian and 55.6% for English, and 50% for Hebrew, which has no yield file
yet. Labelling fetch.py's 8,002 hours of Russian, 4,272 of English (YODAS-Granary, People's
Speech, AMI and ICSI) and 5,657 of the Knesset keeps about 8,060 hours. LibriSpeech, the human
Russian and Hebrew sets and the replay add about 3,040, so the run holds about 11,100 hours and
trains about 16,650. That takes 88.5 GPU-hours at 188 and 26.7 at 624, which is 221 or 67 USD.
The labelling itself is about 48 GPU-hours, or 121 USD (151 with a quarter for idle time). The
word times on 12% of the rows take 13 to 69 GPU-hours (32 to 173 USD) at T5's rate. Measuring 15
checkpoints on about 17 hours of test audio each takes about 3.4 GPU-hours, or 9 USD. Part 3
therefore costs 229 to 554 USD against its cap of 500 USD, and the word times decide which end.
If part 1's probe measures the slow end, its stop rule cuts the data first.

## Part 4's start, the final stage

`run.py final` runs `average.py` over the combined run's last 5 checkpoints and sweeps the blend
with the starting model over α from 0.3 to 0.7. The sweep scores each blend on the held-out clips,
50 of each language, which never trained and are no leaderboard test set. average.py writes the
chosen blend as the engine's GGUF files. `blend.py` writes the same blend as `weights.pt`, so
eval.sh measures it on every set, against Ultra and against each passed trial's rule. average.py
scores the sweep on the processor, so the card waits for about 40 minutes. With the export and the
measuring, the stage takes about 1 to 1.5 GPU-hours, or 3 to 4 USD.

## The test sets the trials add

`trials/sets.py` builds them once on this Mac, all from public FLEURS audio, into
`$TRAIN_ROOT/trials/sets/`, and `send_sets.py` sends them so both machines measure the same clips.

- **step9 and step9_levels** are the pilot's joined clips from `out/step9`. step9 is 40 pairs of a
  Russian and an English utterance at three silences, which makes 120 clips at their recorded
  levels, and step9_levels is the same 40 pairs at one level. T4 passes or fails on step9.
- **cut** is the scorecard's 200 frozen FLEURS clips, each cut once by `data/compose.py`'s `cut()`
  at Ultra's word times, with seed 20261126. Of the 200, 65 are cut at the start, 72 at the end
  and 63 at both. The reference is the words inside the cut. A word counts as lost at a cut end
  when the alignment deletes it in a run that touches that end.
- **pieces20 and pieces130** are the scorecard's Russian takes of 33, 72 and 120 seconds and its
  Russian hour, the inputs of the 20-second measure in notes/our-research.md. They are cut by a
  Python copy of the planner the app ships (`apps/cli/src/plan.rs`, with the gate off), at the
  app's 20-second cap and at a 130-second cap that keeps every take whole. The Russian penalty is
  the word error rate in 20-second pieces minus the rate in 130-second pieces. The copy gives the
  cuts that plan.rs's own tests pin.
- **ivrit-eval-d1 and ivrit-eval-whatsapp** are ivrit.ai's two test sets. run.py builds them on the
  server from the downloaded parquet files with `data.build ivrit`, and then cuts them with the
  same planner into 20-second pieces, because eval-d1 holds recordings of about 5 minutes and the
  model trains on clips of 40 seconds at most. The pieces of a recording are joined and scored with
  the Hebrew scorer. Their audio is MP3 at 44.1 kHz, so `recognize_ext.py` reads every clip through
  `data/audio.py`, which brings it to 16 kHz. Ultra is not measured on the Hebrew sets, because it
  writes no Hebrew and no rule compares Hebrew with it.

## Where the facts differ from the brief

- T1's English 120 hours and Russian 120 hours plus 30% replay add up to 330 hours, not 300. The
  runner keeps 300 hours and the 30% replay, so English and Russian get 105 hours each on top of
  the replay.
- T3's replay is 500 of its 1,000 hours, which is half the mix and not the 30% of the other
  trials. The runner follows T3's own numbers and keeps the replay's English, Russian and other
  languages in the proportion 10 to 5 to 15.
- In T2, the Russian replay and the GigaAM labels come from the same source, YODAS-Granary
  Russian, and a clip cannot carry two labels in one mix. The runner gives the replay's 5% to the
  GigaAM labels.
- T2's 400 hours are the hours it keeps. On YouTube audio the default rule keeps 35.7% of what it
  labels, so T2 labels about 1,120 hours, nearly three times the brief's 400.
- The Hebrew Parakeet's 20.88% on Hebrew FLEURS uses the scorecard's norm. The Hebrew scorer the
  brief asks for gives 20.64% on the same transcripts, and T3 uses that figure.

## Choices the brief left open

- Within a group of sources, each source gets a share in proportion to the hours it holds, so
  LibriSpeech and YODAS-Granary English are mixed as they come. The 23 replay languages are split
  equally, and inside a language its sources are split by their hours.
- T1 uses strong corruptions. They are noise in 80% of clips at -5 to 20 dB, a second voice in
  30% at 0 to 15 dB, rooms in 50%, and the default band, clipping and level changes. Rooms come
  only from `simulated_rirs`, because the other RIRS_NOISES folder mixes noises in with its rooms.
- `max_seconds` is 40, because YODAS-Granary holds clips up to 39 seconds and 23% of its audio is
  over 30 seconds.
- Hebrew errors count as falling when the least-squares slope over the checkpoints is below zero
  and the last checkpoint is below the first, with the three Hebrew sets pooled.
- The combined run's tolerance is 0.1 points for each of its three pooled numbers, the strictest
  of the trials' own tolerances.

## Runs at reduced scale on this Mac

`--hours-scale 0.0005` trains 1/2000 of the hours, and so do the labels and word times. With no
NVIDIA card, it runs on the processor with six threads and under 8 GB. It trains only the top two
encoder blocks with the prediction network and joint (the top block in T1), in 12-second batches,
with three checkpoints and six clips per language of each measured set. Sources that are not on
this Mac are replaced by FLEURS or the YODAS-Granary sample, and the Hebrew sources by Hebrew
FLEURS, which is also the set T3 measures. A label step whose source is replaced is skipped. Its
numbers test the mechanics and say nothing about accuracy, and its result and `report.py --all`
say so.

## Tested on this Mac, and not

RESULTS_PLACEHOLDER
