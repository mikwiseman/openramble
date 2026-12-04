# Runbook: from an empty server account to our own model

This page is the order of work on the rented server, from the first paid minute to the
trained model. Each step names one command, and each part of the money ends with the
stop rule from [TRAINING.md](TRAINING.md). The details of each command are in the README
of its folder, linked below.

The commands on this page were rehearsed on this Mac at small scale, on the processor. What
only a graphics card can show, its speed, memory and bfloat16, is measured in part 1.

## Before the first paid minute

| Who | What |
|---|---|
| Mik | Finish Hyperstack's billing profile and add 25 USD. The balance is a hard limit on spending. On 25 November the balance was 0 USD. |
| Mik | Accept the terms on the Hugging Face page of `ivrit-ai/crowd-recital-whisper-training`. Accepting them for `crowd-recital` did not cover it. |
| Mik | Download the Common Voice 27 archives for Russian, English and Hebrew from the Mozilla Data Collective, as `fetch.py manual` lists them. Part 2 runs without them. Part 3 uses them. |
| Mik | Say yes to part 1. Nothing is rented before that. |
| Claude | Commit and push branch `claude/voice-2026-11`, because the server clones it. |

## The machine

- **For parts 1 and 2:** one H100 PCIe with 80 GB (Hyperstack flavor `n3-H100x1`, 2.50 USD
  an hour) or one A100 with 80 GB (`n3-A100x1`, 1.35 USD an hour), running Ubuntu 22.04 with
  CUDA 12. `train/server/hyperstack.py up` rents it and adds the SSH key. Its own 750 GB disk is
  free and holds parts 1 and 2. That disk is wiped when the machine is deleted or hibernated.
- **For part 3:** the same machine with a 2.5 TB volume attached. Labelling batch by batch peaks at
  1.7 to 2.0 TB, so 2 TB would be nearly full. The volume costs about
  0.24 USD an hour, or about 120 USD for three weeks, and it keeps billing until it is
  deleted, even with no machine.
- Parts 1 and 2 run back to back on one machine, because its disk is wiped when the machine
  is deleted, and part 2's data would have to download again.
- When a part ends, bring the results back and delete the machine. Delete the volume only
  when nothing on it is needed any more.

## Part 1, up to 25 USD: the card proves the whole chain

The first paid hours must show three things. The card writes the same text as our engine. Ultra,
the starting model, is measured on every set a rule reads. And every trial runs at 1/100 scale from
its first step to a file our engine runs. [EVAL.md](EVAL.md) calls this stage 1.

`train/server/hyperstack.py` rents the machine and gives it back, and `train/server/stage1.sh` runs
the steps on it as one command. `~/.openramble` must sit on the machine's 750 GB disk, because the
system disk holds 100 GB. `stage1.sh` does this itself: it mounts a folder of the large disk over
`~/.openramble` before anything is written.

```
python3 train/server/hyperstack.py credit              # the balance, which is the hard limit on spending
python3 train/server/hyperstack.py up --max-hours 6    # one machine, port 22 only; billing starts when it is ACTIVE
caffeinate -i python3 train/server/hyperstack.py guard &   # after --max-hours it copies the results and deletes the machine
scp train/server/setup.sh train/server/stage1.sh HOST:
ssh HOST 'nohup bash ~/stage1.sh > ~/stage1.log 2>&1 &'
python3 train/server/send_sets.py HOST                 # while setup runs: public sets only, 10.3 GB
```

`stage1.sh` runs these steps and writes one line for each to `~/stage1.status`. A step that is done
is not run again, so the command can be started again after a stop.

1. **Setup.** `setup.sh --labels` builds the environment, fetches the models and the teachers, and
   checks the loss on the card. It takes 15 to 25 minutes.
2. **Probe.** `probe.sh` trains for two minutes at each of three batch sizes with bfloat16 and
   writes `probe.json`. It takes 16 minutes.
3. **Ultra on the sets this Mac sent.** `eval.sh --part1` measures full FLEURS, the Russian sets
   and the noise sets. These are test sets, and only the starting model is ever measured on them
   before the final stage.
4. **The chain at 1/100 scale.** `run.py prepare part2 --hours-scale 0.01` downloads and builds what
   the trials draw. `run.py all --hours-scale 0.01` then runs every trial with the card's own
   settings, which are cuda, bfloat16 and the probe's batch. Each trial labels, trains, measures the
   first 50 clips of each language of each set, and writes a verdict that says "mechanics only".

Four more commands finish part 1. `stage1.sh` does not run them yet, so they are run by hand in
the same tmux session.

```
bash train/server/eval.sh --same                        # the same words as our engine on 198 of the 200 frozen clips, or exit 4
$TRAIN_PY trials/run.py baseline                        # Ultra on every set of trials.json, and on the leaderboard's test sets
$TRAIN_PY trials/run.py combined --hours-scale 0.01 --passed T1b,T2,T3,T4,T5,T6
$TRAIN_PY trials/run.py final --hours-scale 0.01        # averages, blends, writes the 4-bit file, and runs it in the engine
python3 trials/report.py --margins final-x0.01          # every guard's refused loss beside the margin its set gave
```

- **The same-text check.** `send_sets.py` sends what our engine wrote on the 200 frozen FLEURS
  clips with the full-precision file. `eval.sh --same` counts the clips where the card wrote the
  same words. PyTorch writes a mark for a piece it does not know, and the engine leaves it out, so
  the count is taken after the scorecard's normalization. On this Mac the pilot's PyTorch text and
  the engine's text have the same words on 200 of 200 clips, and they are the same character for
  character on 180. Under 198 of 200 the card does not compute what the engine computes, and we
  stop.
- **The baseline.** Every later trial finds Ultra measured. The leaderboard's test sets are scored
  with our own normalizer here, so the numbers stand beside ours and are not the leaderboard's own.
- **The final stage at 1/100 scale** measures its blend on the whole of every set. That model is
  nearly Ultra, so its gaps to Ultra show the margin of every gate set. `report.py --margins` lists
  every guard whose set is too small for the loss it refuses. Those guards get a larger set, or a
  larger refused loss with a reason, before part 2.

**What it costs.** The card's time is the cost, and recognition is most of it. The numbers below
use 74 hours of audio recognized in an hour, which is this page's estimate and which the baseline
itself measures. `recognize.py` decodes one clip at a time on the processor, and that is the limit.

| Step | Hours of audio | Hours on the card | On an H100 at 2.50 USD |
|---|---:|---:|---:|
| Setup, the probe, and the sets this Mac sent | 12 | 1.0 | 2.50 |
| Ultra on every gate set | about 120 | 1.6 | 4.00 |
| Ultra on the leaderboard's test sets, once their manifests are built | 249 | 3.4 | 8.40 |
| The downloads of part 2, which part 2 needs in any case | | 0.5 to 1.0 | 1.25 to 2.50 |
| Six trials, the combined run and the final stage at 1/100 scale | | 1.0 to 1.5 | 2.50 to 3.75 |
| The final stage's blend on the whole of every gate set | about 120 | 1.6 | 4.00 |
| All of part 1 | | 9 to 10 | 23 to 25 |

On an A100 at 1.35 USD the same hours cost 12 to 14 USD. [EVAL.md](EVAL.md) says about 5 USD for
this stage. That figure holds only if recognition runs about five times faster than this page
assumes, or if the leaderboard's sets wait for the final stage. The leaderboard's sets are the
largest single item, and nothing before the final stage reads them.

- **Stop rule:** we stop if the same-text check fails, or if a step of the chain fails. If the
  measured speed makes the plan cost more than the cap, we cut the data first.
- **Give the machine back:** `python3 train/server/hyperstack.py down` copies the results and the
  logs to this Mac, deletes the machine, and prints what it cost. Checkpoints are not copied.

## Part 2, up to 150 USD: six trials

Follow [train/trials/README.md](train/trials/README.md), which says how a trial is judged.

```
$TRAIN_PY trials/run.py prepare part2     # downloads and builds exactly what the trials draw
$TRAIN_PY trials/run.py all               # every trial: mix, train, measure, verdict
python3 trials/report.py                  # one table against Ultra, with margins
```

A trial trains 1% to 5% of the full run. So its rule asks for a gain over Ultra that is shown, and
for guards that hold. The goal's own number stands beside each check as its target, and it is
asked of the full run and of the file we ship.

| Trial | What it proves | The one gain that decides | Guards |
|---|---|---|---|
| T1, in versions a, b, c and d | Dictation in a crowd | Fewer bad takes than Ultra with a far voice before or after the speaker, three conditions pooled. Second, fewer words a minute when only other people talk | Clean English and Russian, and the words kept on joined clips |
| T1b twice more | The noise from one run to the next | None. Three runs of one mix with three seeds are printed side by side | |
| T2 | Russian from GigaAM's labels | Fewer errors on Russian that nothing trains on: Golos, and YouTube and phone calls that no model has seen, pooled | English words kept in Russian speech, clean English, Russian punctuation |
| T2h | What the teacher's labels add | The same rule as T2, on the same human hours without the labels | |
| T3 | Hebrew in the same model | Hebrew errors fall across the checkpoints | Clean English and Russian |
| T4 | Two languages in one take | More words kept on joined clips | Clean English and Russian, and bad takes on the crowd gate |
| T5 | Pieces cut mid-sentence | Fewer words lost at the cut ends | Clean English and Russian |
| T6 | English from Qwen3-ASR's labels | More clips with no error on spontaneous English, after the leaderboard's normalizer | Read English and clean Russian |

The other checks of a rule are watched: they are printed and decide nothing. When the deciding
gain is "not shown", the same run is made larger once, with double the hours, and judged again by
the same rule. If it is still not shown, the model does not ship. When a guard is not shown, its
gate set is pooled with a second set and the guard is judged again. The owner's order is the crowd
model first, then Russian, then the engine, and English and Hebrew later.

Every trial also carries the guard that nothing gets worse: the 23 other languages, the words
written where nobody speaks, and the wrong alphabet.

- **What it costs:** 50 to 130 USD. The ten runs train 4,235 hours, which is 17 to 56 USD at the
  speeds of published runs. T1b's two extra runs are 600 of those hours, about 2.40 to 8 USD, and
  T2h is 285 hours. Labelling for T2, T3 and T6 is about 13 USD. The word times of T5 are 5 to 28
  USD. Measuring is 11 to 29 USD, because every run is measured on about 50 to 90 hours of gate
  audio. The rest is machine time while about 430 GB download and build.
- **Stop rule:** only the trials that pass go into the combined run. A trial that is not shown
  goes in only when we name it. If none passes, we stop.

## Part 2b, about 20 USD: the full recipe at small scale

```
$TRAIN_PY trials/run.py combined --trial-data --hours 1000
```

The combined run trains a recipe that no trial ran alone. It is every passed trial's change at
once: the crowd mix, the labels, the Hebrew rows, joined items and cut items. Part 2b trains that
recipe for 1,000 hours on the trials' own data, before the labels of part 3 are paid for. At its
end every passed trial's rule is judged again, and the guard is read at three checkpoints.

## Part 3, up to 500 USD: label and train the combined run

```
$TRAIN_PY label/batches.py ru --keep-hours 3500     # download, label, keep the agreed half, delete the rest
$TRAIN_PY label/batches.py en --keep-hours 2500
$TRAIN_PY label/batches.py he --keep-hours 3000
$TRAIN_PY trials/run.py prepare combined
$TRAIN_PY trials/run.py combined                    # the passed trials together, 1.5 passes
```

- **How labelling works:** it runs in batches of 1,000 hours, so the volume never holds more
  than one batch that is not yet labelled.
- **Labels for English:** Qwen3-ASR writes them, and TheStage's Whisper checks them. A clip
  is kept when the two agree within 5%. On real YouTube audio, about half the hours are kept,
  so 4,700 labelled hours give about 2,500 kept.
- **Labels for Russian:** GigaAM writes them, and its punctuating variant must agree within 5%
  of the words. On real YouTube audio, 58% of the hours are kept, so the 8,000 labelled hours
  give about 4,600 kept. Every kept label carries punctuation and capitals, taken from the
  punctuating variant word by word.
- **Labels for Hebrew:** ivrit.ai's Whisper writes them, and our Hebrew model checks them.
- **What it costs:** labelling is about 85 USD, training 75 to 250 USD, and the volume about
  100 USD.
- **Stop rule:** at the checkpoint after one pass, the runner compares the model with Ultra,
  and it stops if the model is not better.

## Part 4, up to 300 USD: the final stage

```
$TRAIN_PY trials/run.py final     # average the last checkpoints, blend with Ultra, measure everything
```

- **What it costs:** 15 to 25 USD. The rest of part 4 is for a second round if a trial shows
  that the labels limit the gain.
- **Beam search:** for the leaderboard it runs in NeMo, which already has it for this model
  type. The smaller file is engine work, on this Mac.
- **Stop rule:** we stop when a round gains less than 1%.

## Part 5, up to 250 USD: the phone model

The phone model is trained from the full model, so its script is written after part 3,
against the measured rivals in [TRAINING.md](TRAINING.md).

## After every part

```
rsync -a HOST:.openramble/voice/train/server/ ~/.openramble/voice/train/server-results/
```

Then delete the machine in the Hyperstack console, under Virtual Machines.
