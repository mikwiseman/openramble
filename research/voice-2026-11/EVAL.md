# How we measure

> [BRIEF.md](BRIEF.md) is the current plan, after three rounds of review on 1 December 2026. Where this page differs from it, the brief is right.

Written on 1 December 2026, after an audit of every stage in [PLAN.md](PLAN.md) and
[RUNBOOK.md](RUNBOOK.md). The measurement decides every step of this project, so this
page comes before the training. It says what a measure must do, what the audit found
missing, and what each stage must show before the next one is paid for.

## Five rules for every measure

1. **Every goal has a measure before money is spent on it.** A goal with no measure at
   an early stage is found out only after the full run.
2. **Every stage ends with a result and a rule written before the run.**
3. **Every number has a margin.** A gap inside the margin decides nothing, and the rule
   says so in place of pass or fail.
4. **The clips that decide are not the clips that we report.** Gate sets decide the
   trials. Test sets are measured once, at the end, next to the rivals. Nothing trains
   on either.
5. **We measure what we ship.** The final numbers come from the 4-bit file, in the
   app's engine, through the app's own path.

## What the audit found

Measured on this Mac on 1 December, from transcripts we already had, with
`train/trials/intervals.py`. It draws the clips again 2,000 times and gives the range
that holds 95% of the scores.

| Fact | Number |
|---|---|
| Clean English on the full FLEURS test, 647 clips | 4.86%, margin 4.40% to 5.34% |
| The same model with 5-bit in place of 4-bit rounding, English | −0.04 points, margin −0.20 to +0.11 |
| The same, Russian, 775 clips | −0.11 points, margin −0.30 to +0.08 |
| The published weights against our 4-bit file, Russian | +0.19 points, margin +0.03 to +0.34 |
| FluidVoice Pro's bad takes with a voice after the speaker, 100 Russian clips | 13%, margin 7% to 20% |
| FluidVoice Pro against TheStage's Whisper on the same 100 English clips | 1.8 points apart, inside the noise |

What follows from these numbers and from reading the code:

- **A rule of 0.1 points on clean speech cannot be judged.** Rounding alone moves the
  score by more. Eleven checks in the trials used that limit.
- **The crowd test is too small for its own rule.** Its limit of 13% bad takes comes
  from 100 clips, where 7% and 20% look the same.
- **English had no trial.** The English leaderboard is our hardest goal, and no stage
  before the full run measured the leaderboard's sets or the English labels.
- **The crowd trial was judged on mixed clips only.** Google's 10,000 real recordings
  with background speech were measured for the rivals and were in no rule.
- **"Nothing gets worse" was a sentence and not a check.** The other 23 languages,
  silence and the wrong alphabet were in no gate.
- **Nothing checked the file we ship.** Every stage is scored on the server at full
  precision. The 4-bit file costs up to 0.2 points on clean Russian and about 1.5
  points on recorded crowd speech.
- **The first paid hour proved too little.** It measured speed and the starting model.
  It did not run one short trial from the first step to an engine file on the card.
- **Run-to-run noise was unknown.** No trial ran twice.
- **The dictation board's judge was never repeated.** A score of 53.0% against 53.6% is
  one clip of 151.
- **Four data sets were never read from real files,** and the Hebrew label rule's yield
  was never measured on real audio.

## The measures

| Goal | Measure | Gate set, for decisions | Test set, for the final claim | To beat |
|---|---|---|---|---|
| English | Word errors | LibriSpeech dev-other, AMI's validation part on the far microphone, VoxPopuli's validation part, Google's recorded questions in quiet | The Open ASR Leaderboard's public test sets | 5.65% on average |
| Dictation | Share of drafts that need no edit, three judges | The spontaneous English gate sets above, by word errors | The Dictation Bench's 151 public clips | 62%, then the leaders' 83% |
| Russian | Word errors | A second 600 clips of each public Russian set | The 600 clips per set measured so far | 25% fewer than the model we ship |
| Hebrew | Word errors | Hebrew FLEURS validation | ivrit.ai's two test sets, Hebrew FLEURS test | Within 10% of the separate Hebrew model |
| A crowd | Bad takes, the other person's words per 100, words a minute when the speaker is silent | The crowd gate: the eleven conditions on 1,222 new FLEURS clips, and the part of Google's recordings no rival was measured on | The crowd test of 200 clips with every rival, and Google's 1,500-clip samples | Every on-device rival |
| Nothing worse | Word errors in 25 languages, words written in silence, clips in the wrong alphabet | FLEURS validation in 25 languages, silence and noise without speech | FLEURS test in 25 languages | No language more than its margin worse |
| What ships | All of the above, with speed, memory and file size | | The 4-bit file in the app's engine on this Mac | The file we ship today |

## How a rule reads a margin

- A check that asks for a gain passes when the whole margin of the gap is on the good
  side of the limit.
- A check that guards against a loss fails only when the whole margin is beyond the
  limit.
- When the limit lies inside the margin, the verdict is "not shown". A trial with a
  check that is not shown does not go into the full run until the check is repeated on
  a larger set or with a second run.
- A guard's limit is never smaller than the margin of its gate set. The gate sets are
  sized so that this margin is at most half of the gain the trial is meant to show.

## What each stage must show

| Stage | Cost | It ends with | The next stage starts only when |
|---|---:|---|---|
| 0. This Mac | 0 | Every gate and test set built, with the model we ship and every rival measured on it, margins included. Four data sets read from real files. The labels listened to. The judge's noise known. | Every item is done. |
| 1. The card | about 5 USD | The card writes the same text as our engine on at least 198 of 200 clips. The starting model measured on every gate set. Then every trial at 1/100 scale, from the first step to a file our engine runs. | The texts match, the whole chain ran, and the measured speed keeps the plan under the cap. |
| 2. Six trials | 45 to 115 USD | Pass, fail or not shown for each trial, with margins. The crowd trial run twice, which gives the noise between two runs. The crowd gain seen on real recordings as well as on mixed clips. | A trial passed. Only trials that passed go on. |
| 3. Labels and the full run | 260 to 450 USD | Each label batch inside its expected yield. The model measured on the gate sets at every tenth of a pass. | After one pass the model is shown better than the starting model, and no guard is shown worse. |
| 4. Final | 15 to 25 USD | The test sets measured once, with the rivals in the same table. | The goals hold on the server. |
| 5. The ship gate, this Mac | 0 | The 4-bit file in the app's engine on every test set, with speed, memory and file size, and Mik's private clips as totals that never leave this Mac. | The goals hold for the file itself. Then it ships. |

## What is built and what is not

| Piece | State on 1 December |
|---|---|
| Margins for a score and for a gap | Built: `train/trials/intervals.py` |
| Margins inside every rule and report | Not built |
| The English trial, and the leaderboard's sets in the first paid hour | Not built |
| Google's recordings split into a gate part and a test part, and in the crowd rule | Not built |
| The larger crowd gate, with the rivals measured on it | Not built |
| The guard for 25 languages, silence and the wrong alphabet | Not built |
| The whole chain on the card in the first paid hour, and the crowd trial twice | Not built |
| The ship gate | Not built |
| Three judges for the dictation board | Not built |
| Four data sets read from real files, and the Hebrew yield | Not done |
