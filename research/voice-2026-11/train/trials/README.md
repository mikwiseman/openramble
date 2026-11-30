# The trials, the combined run and the final stage

Money parts 2 to 4 of [TRAINING.md](../../TRAINING.md) run on the rented server as one command each.
Part 2 is five small trials, each proven alone. The first one is the crowd trial of
[CROWD.md](../../CROWD.md), and it runs in three versions, with a fourth held back. Part 3
combines the trials that passed. Part 4 starts by averaging the combined run's last checkpoints. Every command builds its own data mix,
trains, measures, and writes its result against the plan's own rule.

```
cd ~/Documents/Code/openramble/research/voice-2026-11/train && source env.sh
$TRAIN_PY trials/run.py prepare part2 --dry-run   # every download and build the five trials need, and the GB
$TRAIN_PY trials/run.py prepare part2             # fetch and build them; safe to run again
$TRAIN_PY trials/run.py T1 --dry-run              # the mix, the steps and every command; writes nothing
$TRAIN_PY trials/run.py T1                        # the crowd trial: T1a, T1b and T1c in order, then T1d if T1c fails on only_babble4
$TRAIN_PY trials/run.py T1b                       # one version alone, whatever the others did; T2 to T5 are one run each
$TRAIN_PY trials/run.py all                       # the crowd trial as above, then T2 to T5
python3 trials/report.py                          # every result against Ultra, and T1's versions side by side
$TRAIN_PY trials/run.py prepare combined          # the sources part 3 trains as they are, and the replay
$TRAIN_PY trials/run.py combined                  # part 3, from the trials that passed
$TRAIN_PY trials/run.py final                     # average, blend, measure
```

Before the first trial, two things happen once on this Mac:

```
$TRAIN_PY trials/sets.py                          # the step-9, cut and pieces test sets and the crowd test, from public FLEURS
python3 server/send_sets.py HOST                  # now also sends those sets
```

## What prepare does

`run.py prepare T1` (or T2 to T5, `part2` for all five, or `combined`) works out the hours each
source's mix draws, with the lock's hours standing in for what is not downloaded yet, and adds a
margin of a quarter. A source that a trial labels first draws the hours its labelling needs. Then
prepare runs `fetch/fetch.py get <source> --hours H` for exactly those sources, or gets the whole
source when the lock gives no hours per file. It always adds the test sets, the models, MUSAN and
RIRS_NOISES. For T1 it also gets the AMI meetings whole, because their far microphone gives the
crowd mix its far talkers. After that it runs `data.build` for every source into `$M/<source>`, with the paths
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

The trials are data, in `trials.json`. A trial with `versions` runs once for each version. A
version is the trial with the version's own keys laid over it, or over the version it names as
`base`. A version with `only_if` runs with its trial only when the version it names has failed a
check on the set it names. For each trial or version, run.py works through these steps in order:

1. It makes `$M/trials/<name>/`, with links to every manifest the mix names and a `loader.json`. A
   source is found by the `source` of its rows anywhere under `$M`. The plan gives shares of
   trained hours, and the loader interleaves rows, so run.py divides each share by the seconds of
   audio that one drawn row of the source brings on average. A row over the loader's length limit
   brings none, because the loader drops it after drawing it.
2. It checks everything before anything is spent. Every source must exist, hold no test row, and
   hold the hours the mix draws from it. Every flag must be in train.py, every measured set must
   exist or be buildable, the noise folders and the far pool must hold audio, and the disk must
   hold T3's checkpoints. run.py lists every problem at once and runs nothing while one remains.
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
For each condition of the crowd test, measure.py gives the measures of `boards/crowd_score.py`,
whose functions it imports. They are the word errors, the bad takes, the background words per
100 of the speaker's words, and the share of clips in the wrong alphabet. Where the speaker says
nothing they are the words written a minute. A test scores the shipped model's transcripts both
ways and gets the board's own numbers.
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

**T1, the crowd trial, in three versions and a fourth.** A fixed copy of Ultra hears the clean
clip, and the model hears the same clip with other people talking and with noise, and must match
Ultra's encoder. Each version trains 300 hours of the same sources, which are English 105 hours from
LibriSpeech and YODAS-Granary, Russian 105 hours from YODAS-Granary and the human Russian sets,
and 90 hours of replay. The versions differ only in the mix that the model hears.

- **T1a, the old mix.** It is exactly the mix T1 had, with strong real noise and rooms from MUSAN
  and the simulated rooms of RIRS_NOISES, and one near voice in 30% of clips. A test compares the
  definition with the one of 26 November.
- **T1b, the crowd mix.** One to eight far talkers stand behind 60% of clips, as
  [train/README.md](../README.md) describes under "The crowd mix". Half of those clips grow by
  background before and after the speaker. The far pool is MUSAN speech and the AMI far
  microphone. The noise, the rooms, the band, the clipping and the levels stay as in T1a, so T1a
  against T1b shows what the crowd adds. The near voice stays in 15% of clips, because one
  condition of the crowd test has a near voice in the other language.
- **T1c, the crowd mix with empty labels.** It is T1b with 1.5% of items without a speaker. Such
  an item holds far talkers, place noise or both, and its label is empty. T1b against T1c shows
  what the empty labels add.
- **T1d, with the loss of writing nothing.** It is T1c with the transducer loss of an empty label
  on each batch's items without a speaker, at a weight of 0.01, as
  [train/README.md](../README.md) describes. In T1c such an item teaches the encoder only to
  match Ultra's frames for silence. In T1d it also teaches the encoder to give frames on which
  Ultra's own decoder writes nothing. `run.py T1` runs T1d only when T1c fails its check on
  only_babble4, so the server needs no second round trip, and `run.py T1d` runs it in any case.

Each version takes 1.60 GPU-hours at 188 and 0.48 at 624, which is 3.99 or 1.20 USD, if
distillation trains as fast as the probe's full training. The three take 4.79 or 1.44 GPU-hours,
which is 11.97 or 3.61 USD, and T1d adds one more version's cost when it runs. Each version is measured on the 11 conditions of the crowd test, on
the seven sets T1 measured before, and on quiet30. A version passes when all of the following
hold, which is the pass rule of CROWD.md written as data in `trials.json`.

- On each of after15, after10 and before15, in English and in Russian, at most 13% of the takes
  are bad, and the model writes at most 3.5 of the other person's words per 100 of the speaker's.
  A bad take is a clip with over a quarter of its words wrong. The two limits are the worst of
  Fluid Speech Pro's numbers on those conditions in `boards/results/crowd.json`, which are 13% and
  3.19. An earlier form of the rule asked for half of Ultra's bad takes, and that would still
  have left 26% to 46%.
- On only_babble4 the model writes under 5 words a minute in English and in Russian.
- The word errors on far1_5 and on cross5 are below fixed numbers, which are the lower of
  FluidVoice Pro's and Mini's measured errors in `boards/results/crowd.json`, for each language
  the file has. While that file is not written, the numbers are the two that CROWD.md gives for
  English, 6.9% for Pro on far1_5 and 10.3% for Mini on cross5, and the result says so.
- The word errors on babble4_5, babble4_0 and babble8_5 are each below Ultra's, with English and
  Russian pooled.
- English and Russian FLEURS are each within 0.1 points of Ultra, and quiet30 is within 0.25
  points with the two languages pooled.

`report.py` prints the versions side by side. It shows every check of the rule, then
every condition of the crowd test, then the six noise sets pooled, which are no longer in the
rule.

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

The five trials train 2,900 hours with T1's three versions, which take 15.4 GPU-hours at 188 and
4.6 at 624, or 39 or 12 USD. T1d adds 300 hours when it runs. With the labelling, the word times, the measuring and setup, the five
trials should cost 28 to 95 USD, which is under part 2's cap of 150 USD.

## Part 3, the combined run

`run.py combined` reads every trial's verdict from `$TRAIN_ROOT/server/trials/`, or takes them
from `--passed T1,T3`. Each trial that passed adds its own thing, and a trial that failed leaves
it out:

- T1 adds the mix of its best version that passed, which is that version's corruptions and, for
  T1c and T1d, its share of items without a speaker. T1d is a candidate as the others are. Its
  mix is T1c's, and its extra loss is not carried over, because the combined run trains every
  label with the transducer loss, the empty ones too. The best version is the one with the fewest bad
  takes over the nine conditions of the crowd test where the speaker talks. A tie goes to the
  version that writes fewer words on the two conditions where the speaker says nothing. With
  `--passed`, a version is named, as in `--passed T1b,T3`, and `--passed T1` takes the best
  version that passed.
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
sets, the Hebrew ones only with T3. The union now holds the crowd test, as CROWD.md asks of every
model we train. At the checkpoint closest to one pass, the run stops and judges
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
checkpoints on about 25 hours of test audio each, with the crowd test, takes about 5 GPU-hours,
or 12 USD. Part 3 therefore costs 233 to 558 USD against its cap of 500 USD, and the word times
decide which end.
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
- **The crowd test** is the scorecard's 200 frozen FLEURS clips with other people talking, in 11
  conditions of 200 clips, 7.2 hours in all. `boards/crowd_conditions.py` builds it into
  `~/.openramble/voice/boards/crowd`, and the background talkers are FLEURS clips outside the
  frozen 200. `sets.py crowd` builds it when a condition is missing and checks that every clip is
  on disk, and `send_sets.py` sends it with the other boards. The two conditions where the
  speaker says nothing have no words to count errors against, so `eval.sh` writes a note in place
  of their word errors and `measure.py` counts the words written. `eval.sh --crowd` measures any
  weights on the 11 conditions with one command.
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

## Choices the crowd brief left open

- T1b puts the crowd behind 60% of clips and makes half of those clips longer. CROWD.md gives
  the ranges and not the shares. The published recipe with one second voice used 50% of clips.
- T1b keeps the old near voice in 15% of clips, half of T1a's share. The crowd is all far
  talkers, and the cross5 condition has a near one.
- The limits for a voice in the pauses hold in each language, and so does the limit of 5 words
  a minute.
- quiet30 is compared with the two languages pooled, and FLEURS per language.
- The far pool is MUSAN speech and the AMI far microphone. The ICSI far microphones are not in
  `fetch/` yet, which fetches only the headset mix of ICSI.
- Every talker passes through a room, the pool's too, so an AMI talker gets a second room on top
  of the one it was recorded in.
- The rule no longer holds the six noise sets. They are still measured and reported, and the
  combined run's rule still pools them.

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
FLEURS, which is also the set T3 measures. MUSAN and the recorded rooms are replaced by synthetic
noise and simulated rooms, and the far pool of the crowd mix by the English FLEURS manifest. A label step whose source is replaced is skipped. Its
numbers test the mechanics and say nothing about accuracy, and its result and `report.py --all`
say so.

## Tested on this Mac, and not

The crowd trial was rehearsed on 30 November 2026 with `run.py T1 --hours-scale 0.0005`, on the
processor. The command ran T1a, T1b and T1c, saw that T1c failed its check on only_babble4, and
ran T1d. Each version trained 45 steps of 12-second batches on the top encoder block. Every
source was a stand-in, the noise was synthetic, the rooms were simulated, and the English FLEURS
manifest stood in for the far pool. The numbers test the mechanics and say nothing about accuracy.

| | T1a, the old mix | T1b, the crowd mix | T1c, with empty labels | T1d, with the loss of writing nothing |
|---|---|---|---|---|
| Steps, and items trained | 45, and 108 | 45, and 80 | 45, and 77 | 45, and 77 |
| Items planned, the sampler's buffer included | 514 | 485, of which 314 with a crowd and 152 made longer | 481, of which 300 with a crowd, 148 made longer and 9 without a speaker | as T1c |
| Loss over the 45 steps | 0.00008 to 0.00083 | 0.00013 to 0.00119 | 0.00009 to 0.00097 | as T1c |
| Training, and measuring | 177 s, and 95 s | 286 s, and 108 s | 190 s, and 99 s | 181 s, and 97 s |
| Peak memory | 6.54 GB | 6.35 GB | 6.52 GB | 6.56 GB |
| Verdict | fail, with 3 of 12 checks passed | fail, with 3 of 12 | fail, with 3 of 12 | fail, with 3 of 12 |

- Every version was measured on its 19 sets with six clips per language, and all 12 checks of the
  rule got numbers. After 45 steps a version writes Ultra's text except for a few words, so the
  three checks on clean and quiet speech pass and the nine checks on the crowd fail. On these six
  clips per language Ultra has 67% to 83% bad takes on after15, after10 and before15, and writes
  20 to 32 of the other person's words per 100, against the limits of 13% and 3.5. It writes 71
  and 86 words a minute on only_babble4 in English and Russian.
- T1a's batches are the batches the committed loader makes. The committed loader and the new
  loader planned the same first 60 batches on T1a's rehearsal mix, 129 items with one digest. The
  losses differ from the rehearsal of 26 November because the stand-in manifests on disk have
  changed since then.
- None of the 9 items without a speaker that T1c and T1d planned fell in their 45 trained
  batches, so T1d's numbers are T1c's. Both paths were checked apart, and
  [train/README.md](../README.md) has the numbers. The empty label ran alone for 4 steps of
  distillation and 4 steps of the transducer loss. T1d's loss ran for 40 steps on a mix with 30%
  of such items, and then wrote Ultra's exact text on 196 of the 200 frozen FLEURS clips, where
  plain distillation wrote it on 193.
- `boards/results/crowd.json` is written, so the fixed numbers came from it. They were 6.88% in
  English and 8.77% in Russian on far1_5, and 10.34% and 9.35% on cross5.
- `report.py --all` printed the four versions side by side, with the rule, the 11 conditions and
  the noise sets.
- `run.py combined --hours-scale 0.0005 --passed T1d,T4 --dry-run` planned the combined run with
  T1c's mix and without T1d's extra loss, without a problem, and with the crowd test among its
  measured sets. The combined run itself was not rehearsed again.
- `sets.py crowd` found the 11 conditions with 200 clips each, 7.15 hours. `send_sets.py
  --dry-run` listed 8,566 files and 2.7 GB with the crowd test, and sent nothing.
- `eval.sh --crowd --device cpu --limit 4` ran Ultra on four clips of each condition, scored nine
  conditions for word errors, wrote the note for the two where the speaker says nothing, and wrote
  the 11 crowd measures.
- The unit tests pass, 63 in `trials/tests` and 107 in `data/tests`. They are run with
  `uv run --project $TRAIN_ROOT/env --no-sync --with pytest --with jiwer==4.0.0 python -m pytest trials/tests data/tests -q -p no:cacheprovider`.
- `run.py` waits before every command while `~/.openramble/release-window` exists, because a
  release is then being built on this Mac.

The rehearsals of T2 to T5, of the combined run and of the final stage are from 26 and 30
November. Their results are in `$TRAIN_ROOT/server/trials/`, `report.py --all` prints them, and
they were not repeated for this change.

The following stay untested until the card.

- MUSAN as noise and as far speech, the recorded rooms of RIRS_NOISES with their direct sound
  turned down, and the AMI far microphone as the far pool. `data.build ami` has never read real
  files.
- The loader's speed with the crowd mix against the card. On this Mac the crowd mix cost two to
  two and a half times the work of the old mix per item, and one worker loaded 406 hours of audio
  an hour.
- The speed of distillation in bfloat16. The costs above assume the probe's speed of full
  training.
- Every accuracy number, and so whether any version passes.
- T1d's loss in bfloat16, and its weight. The weight of 0.01 comes from gradients measured on
  this Mac's small batches.
- `send_sets.py` with a server on the other end, and `eval.sh --crowd` on the card.
