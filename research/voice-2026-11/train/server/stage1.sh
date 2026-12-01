#!/bin/bash
# Stage 1 on the rented machine, as one command: the first paid result (EVAL.md, "What each stage must show").
#
#   nohup bash ~/stage1.sh [--scale 0.01] > ~/stage1.log 2>&1 &
#
# It runs, in order, and writes one line per step to ~/stage1.status:
#   setup     setup.sh --labels: the environment, the models, the teachers, the loss checked on the card
#   probe     probe.sh: training speed and memory at three batch sizes, with bfloat16
#   eval      eval.sh --part1: the starting model on every set this Mac sent (server/send_sets.py)
#   prepare   trials/run.py prepare part2 at --scale: every download and every builder on real files
#   trials    trials/run.py all at --scale: each trial from its first step to its verdict (mechanics only)
#   report    trials/report.py --all
# A step that is done is not run again, so the command can be started again after a stop. A failed
# setup stops everything; any later step that fails is recorded and the next one still runs.
#
# The machine's own large disk is used when ~/.openramble is not yet a mount: the folder is made on
# the largest other disk and mounted over ~/.openramble, because the system disk is 100 GB. It is a
# mount and not a link, because rsync from the Mac replaces a link to a folder with a plain folder.
# The Hugging Face token is read from ~/.cache/huggingface/token if it is there, and it is never printed.
set -uo pipefail
scale=0.01
[ "${1:-}" = "--scale" ] && scale="$2"
status=~/stage1.status
marks=~/stage1.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

if ! mountpoint -q ~/.openramble; then
  big="$(df --output=avail,target -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null | awk 'NR>1 && $2!="/" && $2!~/^\/boot/ {print}' | sort -rn | head -1 | awk '{print $2}')"
  if [ -n "$big" ]; then
    sudo mkdir -p "$big/openramble" && sudo chown "$USER" "$big/openramble"
    if [ -L ~/.openramble ]; then rm ~/.openramble; fi
    if [ -d ~/.openramble ]; then cp -a ~/.openramble/. "$big/openramble/" && rm -rf ~/.openramble; fi   # what landed on the system disk
    mkdir -p ~/.openramble && sudo mount --bind "$big/openramble" ~/.openramble
    say "disk: ~/.openramble is mounted from $big ($(df -h --output=avail "$big" | tail -1 | tr -d ' ') free)"
  else
    say "disk: no second disk found, ~/.openramble stays on the system disk"
  fi
fi

step() {  # step NAME COMMAND...: run once, record the result and the minutes
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  "$@" > ~/stage1-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then touch "$marks/$name.ok"; say "$name: ok in $minutes min"; else say "$name: FAILED with exit $code after $minutes min (see ~/stage1-$name.log)"; fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
# Four processor threads for every step: more made the threads fight and left the card idle (probe.sh says more).
export TRAIN_THREADS="${TRAIN_THREADS:-4}" OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

step setup bash ~/setup.sh --labels
code=$?
if [ $code -ne 0 ] && [ $code -ne 3 ]; then say "stopped: setup failed"; touch ~/stage1.done; exit 1; fi

step probe bash "$train/server/probe.sh"

# The test sets come from the Mac (server/send_sets.py): wait for them for up to 40 minutes.
for _ in $(seq 240); do [ -e ~/.openramble/voice/boards/noise/inputs.json ] && break; sleep 10; done
step eval bash "$train/server/eval.sh" --part1

in_train() { cd "$train" && source env.sh && "$@"; }
step prepare in_train bash -c '"$TRAIN_PY" trials/run.py prepare part2 --hours-scale '"$scale"
step trials in_train bash -c '"$TRAIN_PY" trials/run.py all --hours-scale '"$scale"
step report in_train bash -c 'python3 trials/report.py --all'

say "disk at the end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/stage1.done
