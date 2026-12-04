# The trials, the combined run and the final stage

Money parts 2 to 4 of [TRAINING.md](../../TRAINING.md) run on the rented server as one command each.
Part 2 is six small trials, each proven alone. The first one is the crowd trial of
[CROWD.md](../../CROWD.md). It runs in three versions, with a fourth held back, and its crowd mix
runs three times with three seeds. The Russian trial has a second arm without the teacher's labels.
Part 3 combines the trials that passed. Part 4 starts by averaging the combined run's last
checkpoints. Every command builds its own data mix, trains, measures, and writes its result against
the plan's own rule.

The rules were rewritten on 1 December 2026, after the audit in [EVAL.md](../../EVAL.md) and three
review rounds ([notes/plan-reviews.md](../../notes/plan-reviews.md)). The next section says how a
trial is judged now. Where a later section of this page gives an older rule or an older cost, the
next section and `trials.json` are right.

```
cd ~/Documents/Code/openramble/research/voice-2026-11/train && source env.sh
$TRAIN_PY trials/run.py prepare part2 --dry-run   # every download and build the six trials need, and the GB
$TRAIN_PY trials/run.py prepare part2             # fetch and build them; safe to run again
$TRAIN_PY trials/run.py T1 --dry-run              # the mix, the steps and every command; writes nothing
$TRAIN_PY trials/run.py baseline                  # Ultra on every set of trials.json, and on the leaderboard's test sets
$TRAIN_PY trials/run.py T1                        # the crowd trial: T1a, T1b and T1c, T1d if T1c fails on gate_only_babble4, then T1b twice more
$TRAIN_PY trials/run.py T1b                       # one version alone, whatever the others did; T2 to T6 are one run each
$TRAIN_PY trials/run.py all                       # the crowd trial as above, then T2, its second arm T2h, and T3 to T6
python3 trials/report.py                          # every result against Ultra, T1's versions side by side, and the three runs of T1b
python3 trials/report.py --sets T1b-crowd         # every measured set: word errors, and the clips with no error
python3 trials/report.py --margins final-x0.01    # every guard's refused loss beside the margin its set gave
$TRAIN_PY trials/run.py prepare combined          # the sources part 3 trains as they are, and the replay
$TRAIN_PY trials/run.py combined                  # part 3, from the trials that passed
$TRAIN_PY trials/run.py final                     # average, blend, measure
```

Before the first trial, two things happen once on this Mac:

```
$TRAIN_PY trials/sets.py                          # the step-9, cut and pieces sets, the crowd test, the clips with no speech, and the FLEURS gate list
python3 server/send_sets.py HOST                  # sends those sets, the crowd gate, the gate part of Google's recordings and the recorded sounds
```

## How a trial is judged

**A trial asks for a gain that is shown, and for guards that hold.** A trial trains 1% to 5% of the
full run, so it cannot be asked for the goal's own numbers. Each gain check asks that the trained
model is better than Ultra on a gate set, and that the gain is shown. The goal's number stands
beside the check in `trials.json` as its `target`. The report prints how far the trial got towards
it. The target itself is asked of the full run and of the file we ship.

**Every number has a margin.** A check draws its set again 2,000 times with a fixed seed and reads
the range that holds 95% of the draws (`intervals.py`). What is drawn is a group and not a clip. A
group is every clip of one speaker where the set names its speakers. Where it does not, a group is
every reading of one sentence, or one recording, or one clip. Clips of one speaker fail together, so
drawing clips gives a margin that is too narrow. On Google's recorded questions the margin by
speaker is 2.5 to 6.6 times wider than by clip, and on FLEURS it is 1.3 times wider by sentence. The
report prints the number of groups beside every margin.

**A gain passes** when the whole margin is on the good side of zero. It fails when the whole margin
is on the other side. In between it is "not shown".

**A guard names the loss we refuse.** The number is chosen for the product. It stands in
`trials.json` as `refuse`, with one line that says why. The guard passes when the worse end of the
margin is inside that loss. It fails when the better end is beyond it. In between it is "not shown".
A guard's set must be large enough that a model which changed nothing passes almost always. That
holds when half the margin's width is at most half the refused loss. `gate_margins.py` measures this
on this Mac for the guards whose sets have two transcripts here. `report.py --margins` does it for
every guard, from a result on the card.

**One gain decides.** Each model's rule has one gain that decides, and the crowd model has two. The
gain is sized so that its gate set can show it. For the crowd model it is the share of bad takes
with a far voice before or after the speaker, on three conditions of the crowd gate, with English
and Russian pooled. That gate can show a gain of about 3 points of takes, and Ultra has 51% to 91%
bad takes there. The second deciding check is the words written a minute when the speaker is silent
and four people talk. Every other check is a guard or is watched.

**A watched check is printed and is in no rule.** Its set cannot show what it would ask. The gate
part of Google's recordings has 15 English and 6 Russian speakers, and no number of clips makes
that margin narrow. With four voices 5 dB under the speaker, the crowd gate shows only gains above
a few percent of Ultra's errors. Such a check is marked `watch`, and it is printed like the others.

**A trial's verdict** is pass when every check of its rule passes, and fail when any fails. It is
incomplete when a number is missing. Otherwise it is "not shown". A trial that is not shown does not
go into the combined run unless `--passed` names it.

**"Not shown" has a consequence that was written before the run.** It stands in `trials.json` as
`not_shown`, and every result prints it under the check it applies to.

- When the deciding gain is not shown, the same run is made larger once, with double the hours
  (`--hours-scale 2`), and judged again by the same rule. If it is still not shown, the model does
  not ship.
- When a guard is not shown, its gate set is pooled with a second set, and the guard is judged
  again.

**Gate sets decide, and test sets are read once.** A set marked `"test": true` in `trials.json` is
in no rule, and no trial measures it. The test sets are full FLEURS, the eight noise sets, the crowd
test of 200 clips, the four Russian sets of 600 clips, Hebrew FLEURS, and the test half of ivrit.ai's
two sets. They are read at the final stage. A test fails when a rule or a checkpoint names one, and
`run.py` does not start such a run.

**The share of clips with no error.** Beside word errors, every set gets the share of its clips
that have no error at all after normalization. That is a draft that needs no edit, which is what a
person who dictates feels. On the Dictation Bench the teacher model makes more word errors than
Ultra, 10.9% against 9.1%, and still has 12 points more drafts that need no edit. `report.py --sets`
prints the share for Ultra and for the trained model with the margin of the gap. It also prints how
many clips only one of the two got clean, with the exact sign test. The English trial's rule reads
this share.

**The guard every trial carries.** `trials.json` holds it as `nothing_worse`, and `run.py` adds its
sets and its three checks to every trial and to every checkpoint of the combined run.

- The 23 other languages are pooled, on FLEURS validation and on a VoxPopuli validation set where
  one is pinned. Maltese and Latvian also get Common Voice validation where it is pinned, because
  they have only 7 to 10 hours of replay. Pooled, the loss we refuse is 0.5 points. A language
  alone counts only when it fails, at a shown loss of 2 points, because one language's set is a
  few hundred clips.
- The words written where nobody speaks to the microphone must not rise by more than 1 word a
  minute. This is read on 2,000 recorded sounds with no speech, on 35 made clips of silence and
  noise, and on the two crowd gate conditions where the speaker says nothing.
- The share of English and Russian clips written in the wrong alphabet must not rise by more than
  0.5 points.

**Every rule, as `trials.json` now reads.** The role says whether a check decides, guards, or is
watched. The English and Russian clean guards are in every trial that could harm them.

| Trial | Role | What | Gate sets | Reads as passed when | The goal's own number, the target |
|---|---|---|---|---|---|
| T1 | decides | a far voice before or after you: fewer bad takes than Ultra, three conditions and both languages pooled | gate_after15, gate_after10, gate_before15 | shown under Ultra | at most the worst of Fluid Speech Pro's bad takes and intruded words on these three conditions. |
| T1 | decides | you say nothing and four people talk: fewer words a minute than Ultra | gate_only_babble4 | shown under Ultra | under 5 words a minute in each language. |
| T1 | watched | one far voice 5 dB under | gate_far1_5 | word errors shown under Ultra's | below the better of FluidVoice's two models in each language. |
| T1 | watched | one near voice in another language | gate_cross5 | word errors shown under Ultra's | below the better of FluidVoice's two models in each language. |
| T1 | watched | four far voices 5 dB under | gate_babble4_5 | word errors shown under Ultra's |  |
| T1 | watched | four far voices as loud as you | gate_babble4_0 | word errors shown under Ultra's |  |
| T1 | watched | eight far voices 5 dB under | gate_babble8_5 | word errors shown under Ultra's |  |
| T1 | watched | recorded speech with people talking behind, English | en_background_speech_gate | word errors shown under Ultra's |  |
| T1 | watched | recorded speech with people talking behind, Russian | ru_background_speech_gate | word errors shown under Ultra's |  |
| T1 | guard | clean English: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-en | word errors not over Ultra's by more than 0.5 points |  |
| T1 | guard | clean Russian: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | word errors not over Ultra's by more than 0.5 points |  |
| T1 | watched | recorded speech in quiet, English and Russian | en_clean_gate, ru_clean_gate | word errors not over Ultra's by more than 2 points |  |
| T1 | guard | the two-language trial's gate: words kept on joined clips | step9 | not under Ultra by more than 2 points of words |  |
| T2 | decides | Russian that nothing trains on: Golos, YouTube and phone calls, four sets pooled | golos_farfield_gate, golos_crowd_gate, openstt_youtube, openstt_calls | word errors shown under Ultra's | at least 25% fewer Russian errors. |
| T2 | watched | Golos alone | golos_farfield_gate, golos_crowd_gate | word errors shown under Ultra's |  |
| T2 | watched | YouTube and phone calls alone | openstt_youtube, openstt_calls | word errors shown under Ultra's |  |
| T2 | watched | Russian LibriSpeech and SOVA, whose training parts the trial trains on alone | ruls_gate, sova_devices_gate | word errors shown under Ultra's |  |
| T2 | guard | Russian mixed with English: English words kept in Latin letters | ru-mixed-gate | not under Ultra by more than 2 points of the English words |  |
| T2 | guard | clean English: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-en | word errors not over Ultra's by more than 0.5 points |  |
| T2 | guard | Russian punctuation and capitals: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | punctuation F1 and capitals F1 not under Ultra's by more than 1.5 points |  |
| T3 | decides | Hebrew errors fall across checkpoints: FLEURS validation and the gate parts of ivrit.ai's sets, pooled, the same clips at every checkpoint | fleurs-dev-he, ivrit-eval-d1-gate, ivrit-eval-whatsapp-gate | errors shown to fall across the checkpoints | within 1.25 times the separate Hebrew model's errors, then within 10%, on the test parts of ivrit.ai's sets. Read once, at the final stage. |
| T3 | guard | clean English: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-en | word errors not over Ultra's by more than 0.5 points |  |
| T3 | guard | clean Russian: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | word errors not over Ultra's by more than 0.5 points |  |
| T4 | decides | joined clips: more words kept than Ultra keeps, both languages pooled | step9 | shown over Ultra | 95% of each language's words kept. |
| T4 | guard | clean English: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-en | word errors not over Ultra's by more than 0.5 points |  |
| T4 | guard | clean Russian: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | word errors not over Ultra's by more than 0.5 points |  |
| T4 | guard | the crowd trial's gate: bad takes with a voice in the pauses | gate_after15, gate_after10, gate_before15 | not over Ultra by more than 3 points of takes |  |
| T5 | decides | cut clips: fewer words lost at the cut ends than Ultra loses | cut | fewer words lost than Ultra, shown | half the words Ultra loses at the cut ends. |
| T5 | watched | Russian penalty of 20 s pieces against 130 s pieces | pieces20, pieces130 | penalty not over 0.5 points |  |
| T5 | guard | clean English: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-en | word errors not over Ultra's by more than 0.5 points |  |
| T5 | guard | clean Russian: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | word errors not over Ultra's by more than 0.5 points |  |
| T6 | decides | spontaneous English: more clips with no error than Ultra, after the leaderboard's normalizer | ami-validation-ihm, voxpopuli-en-validation | shown over Ultra | FluidVoice's level on the Open ASR Leaderboard's seven public sets, 5.43% (Ultra has 6.05%). They are test sets, read once at the final stage. |
| T6 | watched | spontaneous English: word errors after the leaderboard's normalizer | ami-validation-ihm, voxpopuli-en-validation | word errors shown under Ultra's |  |
| T6 | guard | read English, LibriSpeech dev-other | librispeech-dev-other | word errors not over Ultra's by more than 0.5 points |  |
| T6 | guard | clean Russian: FLEURS outside the frozen 200, and FLEURS validation | fleurs_gate, fleurs-dev-ru | word errors not over Ultra's by more than 0.5 points |  |
| every trial | guard | word errors in the 23 other languages, validation sets | 40 sets | pooled, not over Ultra by more than 0.5 points; a language alone fails at a shown loss of 2 points |  |
| every trial | guard | words a minute where nobody speaks to the microphone | nospeech, nospeech_recorded, gate_only_far1, gate_only_babble4 | no set over Ultra by more than 1 word a minute |  |
| every trial | guard | clips written in the wrong alphabet, English and Russian | fleurs_gate, en_clean_gate, ru_clean_gate | not over Ultra by more than 0.5 points of clips |  |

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
6. It writes `$TRAIN_ROOT/server/trials/<name>.json` with every number, each check of the rule
   with its margin, and the verdict. The verdict is pass, fail, not shown, or incomplete when a
   number is missing. The log of every command is beside it.

T2, T3 and T6 label their sources first. T6 labels People's Speech and YODAS-Granary English with
`label/label_en.py`, and it writes a labelled row into its mix more than once where Ultra is far
from the label: once more for every 5% of the words that differ, up to four times. On the rows the
old label rule kept, Ultra already agreed with 97.5% of the words, so most rows taught little. T2 labels YODAS-Granary Russian with GigaAM-v3 and
merge_ru.py's default rule, in which the e2e variant must agree with RNNT. T3 labels the Knesset
with ivrit.ai's Whisper, checked by the Hebrew Parakeet (`label/label_he.py all`). Each labels
enough hours to keep what its mix needs. It divides the hours to keep by the share of hours the
rule kept in the labelling agent's latest `label/results/yield-<language>.json`, or by 50% when no
such file exists. T5 first adds Ultra's word times to its rows with `data.word_times`. The runner
times these steps and prices them in the result.

`measure.py` also writes the counts of every clip of every set, with the group each clip is drawn
with. These rows give every check its margin. `measure_en.py` writes the same counts after the
leaderboard's English normalizer, for the sets that ask for it.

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
  gate_only_babble4, so the server needs no second round trip, and `run.py T1d` runs it in any case.

- **T1b twice more, as T1b2 and T1b3.** The crowd mix runs again with seeds 1 and 2. The three
  runs differ only in the order of the data and in the noise that is drawn. `report.py` prints,
  for every set, the second and the third run's errors beside the first run's, next to half the
  width of the margin of a gap on that set. The first is the noise from one run to the next, and
  the second is what the choice of clips alone moves. A gap between two versions that is no larger
  than these decides nothing. The combined run never takes T1b2 or T1b3.

Each run takes 1.60 GPU-hours at 188 and 0.48 at 624, which is 3.99 or 1.20 USD, if distillation
trains as fast as the probe's full training. The five runs take 7.98 or 2.39 GPU-hours, which is
19.95 or 5.98 USD, and T1d adds one more run's cost when it runs. Each run is measured on the
crowd gate, which is the eleven conditions on the 1,029 FLEURS clips whose sentences are not among
the frozen 200, and on the gate part of Google's recorded questions. The crowd gate is 39 hours of
audio, so measuring a run costs about as much as training it at the fast speed. The rule is in the
table above. Two gains decide: fewer bad takes than Ultra on the three conditions with a voice in
the pauses, pooled, and fewer words a minute when only other people talk. Five more conditions of
the crowd gate and Google's recordings with people talking behind are watched. The guards are clean
English, clean Russian, and the words kept on the joined clips of T4. Recorded quiet speech is
watched. The crowd test of 200 clips is the test set and is read at the
final stage.

`report.py` prints the versions side by side, with every check of the rule and its margin.

**T2, Russian.** It first labels enough YODAS-Granary Russian to keep 400 hours. On YouTube audio
the default rule kept 35.7% of the hours (`label/results/yield-ru.json`), so it labels about 1,120
hours, which takes about 2.35 GPU-hours, or 5.90 USD, at the teachers' measured speed. It then
trains 600 hours, which are Russian 450 hours (the GigaAM labels 315 and the human Russian sets
135) and 150 hours of English and other replay. Training takes 3.19 GPU-hours at 188 and 0.96 at
624, which is 7.98 or 2.40 USD. The one gain that decides is asked of Russian that nothing trains on, four sets pooled: the gate
parts of the two Golos sets, and YouTube speech and phone calls from OpenSTT, which no model has
seen. Golos alone and the OpenSTT sets alone are watched. The gate parts of Russian LibriSpeech and
SOVA are watched too and printed apart, because the trial trains on the training parts of those
two collections. The guards
are the English words kept in Latin letters where Russian is mixed with English, clean English, and
Russian punctuation and capitals.

**T2h, the Russian trial's second arm.** It is the same 135 human hours and the same 150 hours of
replay, without the teacher's labels. It trains 285 hours, which is 1.52 GPU-hours at 188 and 0.46
at 624, or 3.79 and 1.14 USD. It is judged by T2's rule. T2 and T2h side by side show what the
labels add. The combined run never takes it.

**T3, Hebrew.** It extends the vocabulary with the Hebrew Parakeet's 1,014 pieces, trains the
prediction network and joint at 10 times the encoder's rate, and warms up for 500 steps. It first
labels about 300 hours of the Knesset to keep 150, at the 50% used without a Hebrew yield file,
which takes about 0.93 GPU-hours, or 2.30 USD. It trains 1,000 hours, which are Hebrew 500 hours
(the ivrit.ai crowd sets 350 and the labelled Knesset 150) and 500 hours of replay. It takes 5.32
GPU-hours at 188 and 1.60 at 624, which is 13.30 or 4.01 USD. The trial measures Hebrew FLEURS and
ivrit.ai's two test sets at each of its 24 checkpoints (with 300-second batches), which should add
under an hour of GPU time. Its checkpoints need about 62 GB of disk until they are measured. The
trial passes when the Hebrew errors are shown to fall across the checkpoints, with clean English and
Russian held. The checkpoints read Hebrew FLEURS validation and the gate half of the recordings of
ivrit.ai's two sets, the same clips every time. Hebrew FLEURS test has 108 clips, and its margin is
16.6% to 24.8% against a target of 10%, so it decides nothing. It and the test half of ivrit.ai's
sets are read at the final stage. With `--extend-vocab`, `--head-lr-mult 10` now reaches only the
new Hebrew rows of the embedding and of the joint's last layer. The rest of the prediction network
and the joint trains at the encoder's rate.

**T4, two languages in one take.** Half the items are two or three utterances in different
languages, joined with their levels 0 to 25 dB apart. It trains 200 hours with the same English,
Russian and replay sources as T1. It takes 1.06 GPU-hours at 188 and 0.32 at 624, which is 2.66 or
0.80 USD. The trial passes when more of each language's words are shown kept than Ultra keeps on the
pilot's 120 joined clips, with clean English and Russian held and no more bad takes on the crowd
gate. The goal of 95% is its target. The joined clips are still 0 to 25 dB apart. They should be at
most 10 dB apart, which is where the app's own levelling stops, and that needs a setting in the
loader (`data/compose.py`, `LEVEL_GAP_DB`).

**T5, cut pieces.** Half the items are cut at a word, at the start, the end or both. It trains 200
hours with the same sources as T4, and it takes 1.06 GPU-hours at 188 and 0.32 at 624, which is
2.66 or 0.80 USD. Before training, it adds Ultra's word times to the 210 hours it draws.
`data.word_times` decodes one clip at a time, and on this Mac's graphics chip it needed 189 seconds
per hour of audio, so these word times may cost more than the training, between 2 and 11
GPU-hours (5 to 28 USD). The runner records the real figure. The trial passes with fewer
words shown lost at the cut ends than Ultra on the 200 cut FLEURS clips, and clean English and
Russian held. Half of Ultra's lost words is its target. The Russian penalty of 20-second pieces is
watched and cannot decide, because it rests on four files.

**T6, English.** It labels People's Speech and YODAS-Granary English with Qwen3-ASR, to keep 150
hours of each. At the measured yield of 52.8% that is about 570 hours to label, which takes about
1.9 GPU-hours, or 4.70 USD. It trains 450 hours, which are 236 labelled hours, 101 hours of
LibriSpeech with its own transcripts, and 113 hours of replay. Training takes 2.39 GPU-hours at 188
and 0.72 at 624, which is 5.98 or 1.80 USD. Its rule reads the share of clips with no error after
the leaderboard's English normalizer, on AMI's validation part with the headset microphones and on
VoxPopuli's. Word errors on the same sets are watched. Read English on LibriSpeech dev-other and
clean Russian are guards. The target is FluidVoice's level on the leaderboard's seven public sets,
5.43% against Ultra's 6.05%, and those sets are read at the final stage.

The six trials train 4,235 hours in ten runs, which take 22.5 GPU-hours at 188 and 6.8 at 624, or
56 or 17 USD. T1d adds 300 hours when it runs. Measuring every run on its gate sets is about 850
hours of audio in all, which is 11 to 29 USD at 200 or 74 hours of audio an hour. With the
labelling, the word times and the downloads, part 2 should cost 50 to 130 USD, which is under its
cap of 150 USD.

## Part 2b and part 3, the combined run

`run.py combined` reads every trial's verdict from `$TRAIN_ROOT/server/trials/`, or takes them
from `--passed T1,T3`. Each trial that passed adds its own thing, and a trial that failed or was
not shown leaves it out:

- T1 adds the mix of its best version that passed, which is that version's corruptions and, for
  T1c and T1d, its share of items without a speaker. T1d is a candidate as the others are. Its
  mix is T1c's, and its extra loss is not carried over, because the combined run trains every
  label with the transducer loss, the empty ones too. The best version is the one with the fewest
  bad takes over the nine conditions of the crowd gate where the speaker talks. A tie goes to the
  version that writes fewer words on the two conditions where the speaker says nothing. The crowd
  test has no say, because it is the test set. With `--passed`, a version is named, as in
  `--passed T1b,T3`, and `--passed T1` takes the best version that passed.
- T2 adds the GigaAM-labelled Russian and the human Russian sets.
- T3 adds `--extend-vocab` and `--head-lr-mult 10`, with the Hebrew sources. The higher rate
  reaches only the new Hebrew rows.
- T4 adds joined items at a share of 0.1.
- T5 adds cut items at a share of 0.1. Ultra's word times go on a seeded 12% of every source's
  rows, and the loader cuts those rows at 0.1 / 0.12, so a tenth of the items are cut. Timing
  every row would cost about eight times as much.
- T6 adds the English teacher labels.

**The recipe, in plain words.** The combined run starts from Ultra and trains the whole model on
labelled speech with the usual loss of this model type, which asks the model to write each label.
Where T1 passed, most clips are first changed as in the crowd trial: other people talk behind the
speaker, noise and a room are added, and a few items hold no speaker at all and have an empty
label. In the crowd trial a fixed copy of Ultra heard the clean clip and the trained copy had to
match it. The combined run has no fixed copy. It learns the crowd from the labels alone, and its
head, the part that writes the words, is trained too. No trial ran this recipe. That is why part 2b
runs it at small scale first.

**Part 2b.** `run.py combined --trial-data --hours 1000` trains this recipe for 1,000 hours on the
data the trials used, which is what is on disk before part 3's labelling. At its end every passed
trial's rule is judged again, and the guard is read at three checkpoints. Whether the combined run
should keep the fixed clean copy beside the labelled loss could not be measured on this Mac. It
needs a version of part 2b with both losses, and `train.py` has no mode for that yet.

**The data of part 3** is everything labelled and kept by then. That means every label output
under `$TRAIN_ROOT/labels`, read from `train.flac.jsonl` where fetch.py's prune kept a batch and
from `train.jsonl` otherwise, merged by source with each clip once. Russian labels come in only
with T2, Hebrew labels only with T3, and English labels only with T6. LibriSpeech keeps its own
transcripts. These sources are drawn in proportion to their hours, for 1.5 passes, and they are
85% of the trained hours. The other 15% is replay of the 23 other languages, shared equally by
language, from YODAS-Granary and FLEURS train. Drawn by their hours, those languages would fall to
about 9%, and Maltese to 0.1%. No language is drawn for more than three passes over its own hours,
in a trial or here. Maltese and Latvian hold 7 to 10 hours each, and what they cannot take goes to
the other languages. FLEURS train stays out for English and Russian, because FLEURS test
in those two languages is our clean guard and the base of the noise and crowd sets. Before
training, 50 clips of every language are held out of the mix, and `final` tunes on them.

Checkpoints fall at tenths of a pass, and each one is measured on the union of the six trials'
sets and on the sets of the guard, the Hebrew ones only with T3. At the checkpoint closest to one
pass, the run stops and judges TRAINING.md's rule, "We stop if the first pass is not better than
Ultra", as [EVAL.md](../../EVAL.md) reads it. It compares three pooled numbers with Ultra's: clean
English and Russian, the Russian gate sets, and the crowd gate. The run goes on only if it is shown
better on average, no group is shown worse than the loss it refuses, and no check of the guard is
shown worse. Otherwise it stops with a message that gives the numbers. A run at reduced scale
records the verdict and goes on, so the whole chain can be tested. Measuring fifteen checkpoints on
every set is about 2,000 hours of audio, which is 25 to 70 USD at 200 or 74 hours of audio an hour.
That cost is not in the figures below.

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

## The sets the trials add

`trials/sets.py` builds them once on this Mac, from public FLEURS audio and from made noise, into
`$TRAIN_ROOT/trials/sets/`, and `send_sets.py` sends them so both machines measure the same clips.

- **fleurs_gate** is full FLEURS in English and Russian without any reading of a sentence of the
  200 frozen clips. It is 1,029 clips, the ones the crowd gate is made from, and it is the clean
  guard of every trial together with FLEURS validation.
- **nospeech** is 35 clips with no speech, made with a fixed seed: digital silence, and room tone
  and pink noise at -60, -40 and -20 dBFS, each 5 to 40 seconds long. The boards agent's 2,000
  recorded sounds are the larger set for the same guard.
- **The crowd gate** is the eleven conditions of the crowd test on the 1,029 gate clips, 39 hours
  in all. The boards agent builds it into `~/.openramble/voice/boards/crowd-gate`. Its sets are
  named `gate_<condition>`, so that they do not collide with the crowd test's.
- **The gate part of Google's recorded questions** is four conditions in English and in Russian,
  from 15 English and 6 Russian speakers that are in no sample a rival was measured on.
- **The sets the server builds** are FLEURS validation in 25 languages and in Hebrew, LibriSpeech
  dev-other, the validation parts of AMI and VoxPopuli, and the Russian set with English words. A
  set is found by its name: the file `<name>.jsonl` anywhere under `$M`.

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
- **ivrit-eval-d1 and ivrit-eval-whatsapp** are ivrit.ai's two test sets, each split in two by
  recording: a gate half that decides the Hebrew trial, and a test half that is read at the final
  stage. run.py builds them on the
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

`--hours-scale 0.01` on the card is the chain of part 1. It keeps the card's own settings, which
are cuda, bfloat16 and the probe's batch. The warm-up shrinks with the steps, a run writes three
checkpoints, and each set is measured on its first 50 clips of each language, against Ultra on the
same clips. Its verdicts say "mechanics only".

`--hours-scale 0.0005` trains 1/2000 of the hours, and so do the labels and word times. With no
NVIDIA card, it runs on the processor with six threads and under 8 GB. A gate set that is not on
this Mac is replaced too: the crowd test stands in for the crowd gate, and FLEURS for the sets the
server builds. The run's notes name every stand-in. It trains only the top two
encoder blocks with the prediction network and joint (the top block in T1), in 12-second batches,
with three checkpoints and six clips per language of each measured set. Sources that are not on
this Mac are replaced by FLEURS or the YODAS-Granary sample, and the Hebrew sources by Hebrew
FLEURS, which is also the set T3 measures. MUSAN and the recorded rooms are replaced by synthetic
noise and simulated rooms, and the far pool of the crowd mix by the English FLEURS manifest. A label step whose source is replaced is skipped. Its
numbers test the mechanics and say nothing about accuracy, and its result and `report.py --all`
say so.

## Tested on this Mac, and not

**On 1 December 2026, with the new rules.** The unit tests pass: 134 in `trials/tests`, run with
`uv run --project $TRAIN_ROOT/env --no-sync --with pytest --with jiwer==4.0.0 python -m pytest trials/tests -q -p no:cacheprovider`.
The rehearsal of the crowd mix at 1/2000 scale was not finished. T1b trained its 45 steps, and
Ultra was recognized on the first clips of 44 sets, among them the crowd gate, the gate part of
Google's recordings, the FLEURS gate, the clips with no speech and the stand-ins for FLEURS
validation. That run found one fault, which is fixed and has a test: the recorded sounds with no
speech carry no reference. The run was then stopped before its verdict, so no result file has the
new checks yet. These were only planned with `--dry-run`, without a problem: the baseline, the
combined run, and part 2b. The final stage's blend, its engine step and the same-text check on a
card were not run. `gate_margins.py` and `send_sets.py --dry-run` ran in full. The second listed
39,458 files and 10.3 GB.

The rest of this section describes the rehearsal of 30 November, under the rules of that day.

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
