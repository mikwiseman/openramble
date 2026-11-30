# Runbook: from an empty server account to our own model

This page is the order of work on the rented server, from the first paid minute to the
trained model. Each step names one command, and each part of the money ends with the
stop rule from [TRAINING.md](TRAINING.md). The details of each command are in the README
of its folder, linked below.

Everything on this page was rehearsed on this Mac at small scale, on the processor. What
only a graphics card can show, its speed, memory and bfloat16, is measured in the first
paid hour.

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
  an hour) running Ubuntu 22.04 with CUDA 12. Add an SSH key. Its own 750 GB disk is free and
  holds parts 1 and 2. That disk is wiped when the machine is deleted or hibernated.
- **For part 3:** the same machine with a 2.5 TB volume attached. Labelling batch by batch peaks at
  1.7 to 2.0 TB, so 2 TB would be nearly full. The volume costs about
  0.24 USD an hour, or about 120 USD for three weeks, and it keeps billing until it is
  deleted, even with no machine.
- Parts 1 and 2 run back to back on one machine, because its disk is wiped when the machine
  is deleted, and part 2's data would have to download again.
- When a part ends, bring the results back and delete the machine. Delete the volume only
  when nothing on it is needed any more.

## Part 1, up to 25 USD: measure the card

Follow [train/server/README.md](train/server/README.md). In short:

```
scp research/voice-2026-11/train/server/setup.sh HOST:
ssh HOST 'bash setup.sh'                                     # 10 to 20 minutes
python3 research/voice-2026-11/train/server/send_sets.py HOST   # public test sets only
ssh HOST 'bash .../train/server/probe.sh'                    # training speed, 16 minutes
ssh HOST 'bash .../train/server/eval.sh --part1'             # Ultra on every test set
```

- **What it costs:** 1.50 to 3 USD.
- **Stop rule:** if FLEURS English is not 5.10% or Russian is not 5.31%, within 0.2
  points, the card does not compute what our engine computes, and we stop. If the measured
  speed makes the plan cost more than the cap, we cut the data first.

## Part 2, up to 150 USD: five trials

Follow [train/trials/README.md](train/trials/README.md).

```
$TRAIN_PY trials/run.py prepare part2     # downloads and builds exactly what the trials draw
$TRAIN_PY trials/run.py all               # T1 to T5: mix, train, measure, pass or fail
python3 trials/report.py                  # one table against Ultra
```

| Trial | What it proves | Pass rule |
|---|---|---|
| T1 | Noise in every language | 10% fewer errors on the noise sets, clean speech within 0.1 points |
| T2 | Russian from GigaAM's labels | 15% fewer errors on the Russian board, English within 0.1 points |
| T3 | Hebrew in the same model | Hebrew errors falling and within 1.25 times the separate Hebrew model's, English and Russian within 0.15 points |
| T4 | Two languages in one take | 95% of each language's words kept on joined clips |
| T5 | Pieces cut mid-sentence | Half the words lost at the cut ends, Russian within 0.5 points in 20-second pieces |

- **What it costs:** 30 to 95 USD at the speeds of published runs. Training is 20 to 75 USD,
  and the rest is machine time while 409 GB download and build.
- **Stop rule:** only the trials that pass go into the combined run, and if none passes,
  we stop.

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
