# The rented server: money part 1

Part 1 of [TRAINING.md](../../TRAINING.md), up to 25 USD: set up the machine from our script,
measure training speed for 15 minutes, and measure Ultra on every scoreboard set we hold. It
should take about an hour and cost 1.50 to 3 USD. Every command below is run from this Mac or
on the server, as the "Where" column says.

## Before renting

1. **Push the branch.** setup.sh clones `claude/voice-2026-11` from GitHub, so everything the
   server runs must be pushed: `train/label/`, `train/server/`, `train/data/` and the new
   `train.py`. Check with `git ls-remote origin claude/voice-2026-11`.
2. **Rent one machine on Hyperstack.** One A100 80 GB (1.35 USD an hour) or one H100 PCIe
   (2.50 USD), with an Ubuntu 22.04 or 24.04 image that has the NVIDIA driver and CUDA 12.
   The pilot's lock installs torch 2.11.0 for CUDA 12.9; setup.sh stops within a minute if the
   driver cannot run it. Add your SSH key. Billing starts when the machine is ACTIVE: note the
   time. Below, `HOST` is `ubuntu@<its address>`.

## The run

| # | Where | Command | Minutes | What stops the spending |
|---|---|---|---:|---|
| 1 | Mac | `scp research/voice-2026-11/train/server/setup.sh HOST:` | 0 | |
| 2 | server | `ssh HOST`, then `tmux new -s run`, then `bash setup.sh 2>&1 \| tee setup.log` | 10 to 20 | Exit 1: no driver, torch sees no card, under 50 GB free, or the lock is not the pilot's. Delete the machine. Exit 3: read the message it prints. |
| 3 | Mac, while 2 runs | `python3 research/voice-2026-11/train/server/send_sets.py HOST` | 5 | |
| 4 | server | `bash ~/Documents/Code/openramble/research/voice-2026-11/train/server/probe.sh` | 16 | No speed run finished (all ran out of memory or failed): bring the logs back and delete the machine. |
| 5 | server | `bash ~/Documents/Code/openramble/research/voice-2026-11/train/server/eval.sh --part1` | 10 | FLEURS English is not 5.10% or Russian not 5.31%, within 0.2 points: the card does not compute what the engine computes. Bring the results back and delete the machine. |
| 6 | Mac | the three `rsync` lines below | 2 | |
| 7 | Hyperstack console | Virtual Machines, the machine, Delete | 1 | |

If the clock passes two hours, something is wrong: bring back what there is and delete the
machine. In tmux, `Ctrl-b d` leaves a command running, and `tmux attach -t run` comes back to it.

**Step 2** clones this repository and the transcribe.cpp fork at the commit the pilot used
(`53f327e4`), builds the Python environment from the pilot's own `uv.lock` (checked by its
sha256), downloads Ultra and v3 with `fetch.py`, and runs `check_tdt_loss.py` on the card.
Exit 3 means `check_tdt_loss.py` failed. If it stopped at "against NeMo's numba CUDA loss",
only NeMo's own loss is missing (the lock has no `numba-cuda`); our `tdt_loss.py`, which
training uses, was already compared with NeMo's reference above that line, so go on. A failure
before that line is real.

**Step 3** sends only public sets: FLEURS English and Russian (the scorecard's `fleurs` and
`fleurs_full`), the Russian board's four sets, the eight noise conditions and Hebrew FLEURS,
5,730 files and 1.5 GB, with manifests rewritten for the server's home folder. Anything outside
those folders stops it. The private English clips stay on this Mac.

**Step 4** trains the whole model with AdamW, bfloat16 and the data loader for two minutes at
each of three batch sizes (150, 300 and 600 seconds of padded audio), resumes the middle run for
one more minute, and writes `~/.openramble/voice/train/server/probe.json`. The number that
decides is `verdict`:

- `audio_hours_per_hour` is the speed the bill sees: all the audio trained in the run's minutes.
  Each run also has train.py's own speed, which leaves out waiting for data; when the two are far
  apart, the loader is the limit, and `loader_alone` says how fast it reads with 2 and 8 workers.
- `part3_training_usd` is what money part 3 would cost to train at that speed: 15,000 hours for
  two passes. Part 3's 500 USD also pays for labelling those hours (30 to 105 USD), so training
  must stay under 395 USD. If `within_budget` is false, **the stop rule of part 1 applies: the
  data is cut** to `data_hours_that_fit_in_two_passes` before part 2. Steps 5 to 7 still run.
- `peak_cuda_gb` per batch size says which batch fits the card, and `out_of_memory` which did not.

The price comes from the card's name (A100 1.35, H100 PCIe 2.50, H100 SXM 3.20 USD an hour);
for another card, run `GPU_USD_PER_HOUR=<price> bash .../probe.sh`.

**Step 5** recognizes 5,622 clips (12.3 hours) in PyTorch on the card, as the shipped file
would in our engine with full-precision weights: 200 frozen FLEURS clips, 1,422 more FLEURS
clips, the Russian board's four sets and the eight noise conditions. It writes one score per set
to `~/.openramble/voice/train/server/eval/ultra/<set>.json`, with the scorecard's normalization
and WER, English and Russian. The FLEURS set must give what the pilot measured in PyTorch on
this Mac: 5.10% English and 5.31% Russian. The sets that need a Hugging Face token (the
leaderboard's, ivrit.ai's) are not on this Mac yet, so they are not part of this run.

## Results back to this Mac

```
D=~/.openramble/voice/server-results/$(date +%F)
mkdir -p "$D"
rsync -av HOST:.openramble/voice/train/server/ "$D/server/"
rsync -av HOST:Documents/Code/openramble/research/voice-2026-11/train/results/ "$D/train-results/"
rsync -av HOST:setup.log "$D/"
```

Then the strongest check of step 5, on this Mac: the server's FLEURS transcripts against the
pilot's PyTorch transcripts of the same clips. Expect 200 of 200, or within a clip or two (the
card rounds in a different order than the Mac's processor).

```
cd research/voice-2026-11/train && source env.sh
uv run --quiet --with jiwer==4.0.0 python score.py same \
    "pilot=$TRAIN_ROOT/out/step3/pytorch-cpu.jsonl:kestrel" "server=$D/server/eval/ultra/fleurs.jsonl"
```

`probe.json`, `setup.json` and `eval/ultra/*.json` are small; copy them into `train/results/`
before committing. The transcripts and logs stay in `$D`.

## Ending the billing

**Delete** the machine (Virtual Machines, the machine, Delete). Per Hyperstack's
[states and billing](https://docs.hyperstack.cloud/docs/billing/states-and-billing/) page and its
[FAQ](https://docs.hyperstack.cloud/docs/faq/):

- a machine shut down from inside (`sudo poweroff`, state SHUTOFF) is still billed at the full
  rate, because its card stays reserved;
- a hibernated machine is billed for its root disk and its public address;
- a deleted machine is billed for nothing. Volumes and snapshots are billed on their own, so
  delete any that were made.

Afterwards, Billing, Resource Activity should show nothing running.

## Later parts: trained weights and labelling

**Trained weights** are measured the same way:
`bash server/eval.sh --weights $TRAIN_ROOT/out/train/<run>/weights.pt --part1`. Words measured in
PyTorch equal the engine's for the full-precision file. The gate for shipping runs on the 4-bit
file, on this Mac, because about one clip in five changes there (pilot, STATUS.md): copy the
weights back and run `step7_export.py`.

**Labelling** needs `bash setup.sh --labels` once: transcribe-cli built for CUDA (it needs
`nvcc`), the GGUF teachers at pinned revisions with their sha256 checked (GigaAM-v3 twice,
Whisper large-v3-turbo and Qwen3-ASR 1.7B at F16, the Hebrew Parakeet), TheStage's
thewhisper-large-v3-turbo converted to an F16 GGUF by the fork's converter, ivrit.ai's
Whisper (`ivrit-ai/whisper-large-v3-turbo-ct2`, Apache-2.0), and faster-whisper in
`$TRAIN_ROOT/whisper-env`. Then, with `L=~/Documents/Code/openramble/research/voice-2026-11/train/label`
and `source env.sh`:

```
# English: Qwen3-ASR writes the label, TheStage's Whisper checks it (within 5% WER); train.jsonl, summary.json
$TRAIN_PY $L/label_en.py --manifest clips.jsonl --out $TRAIN_ROOT/labels/en --backend cuda --batch-size 16

# Russian: both GigaAM-v3 variants (and Ultra on the few clips whose e2e text has no punctuation),
# then the label rule: e2e within 5% of RNNT's units, every label in e2e's written form
# (label/merge_ru.py says how it compares numbers and carries the form; --max-diff 0 is the exact rule)
$TRAIN_PY $L/label_ru.py --manifest clips.jsonl --out $TRAIN_ROOT/labels/ru --backend cuda --batch-size 16
$TRAIN_PY $L/merge_ru.py --dir $TRAIN_ROOT/labels/ru     # train.jsonl, dropped.jsonl, merge-summary.json

# Hebrew: ivrit.ai's Whisper, the shipped Hebrew Parakeet, agreement within 0.20 CER
$TRAIN_ROOT/whisper-env/bin/python $L/label_he.py all --manifest clips.jsonl --out $TRAIN_ROOT/labels/he --backend cuda
```

For part 3, `label/batches.py` runs the whole loop one batch at a time (download, build,
label, merge, prune to FLAC, append to `$M/<language>-kept/`), resumable after a kill, and
`--dry-run` prints the batches, GB and expected GPU-hours:

```
$TRAIN_PY $L/batches.py ru --hours 8000 --batch-hours 1000 --keep-hours 4000 --backend cuda --batch-size 16
$TRAIN_PY $L/batches.py en --hours 4300 --keep-hours 2500 --backend cuda --batch-size 16
```

A manifest is the project's (`data/manifest.py`), or any list of clips with a path; a row
without an id takes its file's name, the id `data.build ... --labels` looks labels up by. Both
scripts skip clips already labelled and keep a summary of every run. Measure the speed of
`--batch-size 16` against `0` on the first thousand clips: on this Mac the two gave the same
text on 200 of 200 clips, and their speed could not be compared there.

## What each file is

| File | Where it runs | What it does |
|---|---|---|
| `setup.sh` | server | Repositories, the pilot's environment, Ultra and v3, the loss on the card; `--labels` for labelling |
| `send_sets.py` | Mac | The public test sets and their manifests to the server |
| `probe.sh`, `probe_report.py` | server | Training speed and memory at three batch sizes, a resume, the verdict on part 3's cost |
| `eval.sh`, `recognize.py` | server | Ultra or trained weights on test sets, in PyTorch, scored by `score.py` |

## Tested on this Mac, and not

Tested: `bash -n` on the three shell scripts (shellcheck is not installed here); every Python
entry point's `--help`; `probe.sh --dry-run` (it builds the manifest with `data.build` and prints
every command), and train.py's parser accepted each of its command lines; `probe_report.py` on
the pilot's own training summaries and a made-up run that ran out of memory; `eval.sh --part1
--dry-run` (14 sets, 5,622 clips, none missing) and its scoring half on the pilot's own PyTorch
transcripts (5.10% and 5.31%, as the pilot measured); `send_sets.py --dry-run` (5,730 files,
1.5 GB, no path of this Mac left in a manifest, private paths refused); `setup.sh` up to its
first check, which stops on a machine without an NVIDIA driver.

Untested until a server exists:

- everything setup.sh does after that check: installing uv, cloning the pushed branch, fetching
  the fork by its commit, `uv sync` on Linux with CUDA 12.9, the card visible to torch,
  `fetch.py`'s downloads, `check_tdt_loss.py` on CUDA with NeMo's numba loss, and `--labels`
  (transcribe-cli built for CUDA, the downloads, the Whisper environment);
- probe.sh's runs: train.py on CUDA with bfloat16 and the loader on Linux, the speeds, the
  memory, the resume, and which batch size runs out of memory;
- recognize.py's recognition itself, on the card or on this Mac's processor: loading Ultra in
  PyTorch peaks at 7.1 GB (pilot, step 3), above the 6 GB this run was allowed;
- `send_sets.py` sending (only its dry run ran);
- the Whisper half of `label_he.py` (faster-whisper, CTranslate2 4.9.1 with cuDNN 9.17, the
  library path it sets, the model), and both labelling scripts on CUDA.
