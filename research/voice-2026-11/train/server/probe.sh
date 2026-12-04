#!/bin/bash
# The first paid 15 minutes: how fast the whole model trains on this card, and in how much memory.
#
#   bash server/probe.sh             writes $TRAIN_ROOT/server/probe.json
#   bash server/probe.sh --dry-run   builds the manifest, checks train.py and prints the commands; trains nothing
#
# 1. The manifest: FLEURS English and Russian without the scoreboard's sentences (data.build
#    fleurs, 4.3 hours less the 200 scoreboard clips), loaded with PROBE_WORKERS (default 8) workers.
# 2. The loader alone, without the model, so a slow loader is not mistaken for a slow card.
# 3. Three runs of train.py: the whole model, AdamW as NVIDIA trains it, bfloat16 autocast, the
#    subsampler frozen, through data/loader.py (corruptions, joined clips), at three batch
#    sizes of padded audio (PROBE_BATCHES, default "150 300 600" seconds), PROBE_MINUTES
#    (default 2) of training each.
# 4. One more minute, resumed with --resume from the checkpoint the middle run saved when its
#    --max-minutes ran out.
# 5. probe_report.py: hours of audio per hour and peak memory per batch size, and what money
#    part 3 would cost at that speed. No weights are kept: every checkpoint is deleted.
#
# Needs setup.sh and send_sets.py first (the FLEURS clips, the scorecard's inputs).
#
# The same steps run anywhere with three knobs, for checking the script before the card is paid:
#   PROBE_DEVICE (cuda), PROBE_AUTOCAST (bf16; "none" for float32), PROBE_ARGS (more train.py flags).
# On a Mac, on the CPU, with the top four encoder blocks training so it fits in 8 GB:
#   PROBE_DEVICE=cpu PROBE_AUTOCAST=none PROBE_ARGS="--freeze-encoder-below 20" PROBE_BATCHES="8 12" \
#   PROBE_MINUTES=0.5 PROBE_WORKERS=2 bash server/probe.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Four processor threads, not every core: with 28 threads beside 8 data workers the threads fought, the card
# sat idle, and steps took 30 to 90 s in place of 1 s (the first paid run, 1 December 2026).
if [ "$(uname)" = Linux ]; then export TRAIN_THREADS="${TRAIN_THREADS:-4}" OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"; fi
source "$here/../env.sh"
dry=0
[ "${1:-}" = "--dry-run" ] && dry=1
out="$TRAIN_ROOT/server"
manifest="$TRAIN_ROOT/manifests/probe"
batches="${PROBE_BATCHES:-150 300 600}"
minutes="${PROBE_MINUTES:-2}"
workers="${PROBE_WORKERS:-8}"
device="${PROBE_DEVICE:-cuda}"
autocast="${PROBE_AUTOCAST:-bf16}"
read -r -a extra <<< "${PROBE_ARGS:-}"
runs="$out/probe-runs.jsonl"
mkdir -p "$out"

missing=""
for flag in --data-manifest --autocast --checkpoint-every --resume --max-minutes; do
  "$TRAIN_PY" "$TRAIN_CODE/train.py" --help 2>/dev/null | grep -q -- "$flag" || missing="$missing $flag"
done
if [ -n "$missing" ]; then
  echo "train.py has no$missing: nothing was run. Pull the branch with the new train.py first." >&2
  exit 2
fi
if [ "$dry" = 0 ] && [ "$device" = cuda ]; then
  "$TRAIN_PY" -c "import torch; assert torch.cuda.is_available(), 'no CUDA device'; print(torch.cuda.get_device_name(0))"
fi

# 1. The manifest.
(cd "$TRAIN_CODE" && "$TRAIN_PY" -m data.build fleurs --use train --out "$manifest")
printf '{"workers": %s}\n' "$workers" > "$manifest/loader.json"

# 2. The loader alone.
echo "== loader: data.loader $manifest --workers 2 $workers --batches 30 --batch-seconds 300"
if [ "$dry" = 0 ]; then
  (cd "$TRAIN_CODE" && "$TRAIN_PY" -m data.loader "$manifest" --workers 2 "$workers" --batches 30 \
    --batch-seconds 300 --out "$out/loader-speed.json") > "$out/loader-speed.log" 2>&1 \
    || echo "the loader test failed: read $out/loader-speed.log"
fi

common=(--mode full --device "$device" --optimizer adamw --freeze-subsampler
        --data-manifest "$manifest" --steps 1000000 --eval-train-clips 2 --check-clips 2)
[ "$autocast" = none ] || common+=(--autocast "$autocast")
[ ${#extra[@]} -eq 0 ] || common+=("${extra[@]}")

run() {   # run KIND LOG NAME BATCH_SECONDS MINUTES ARGS...: one train.py run, its status appended to probe-runs.jsonl
  local kind="$1" log="$out/$2.log" name="$3" batch="$4" minutes="$5" status=0
  shift 5
  echo "== $kind: train.py ${common[*]} --name $name --batch-seconds $batch --max-minutes $minutes $*"
  if [ "$dry" = 1 ]; then return 0; fi
  (cd "$TRAIN_CODE" && "$TRAIN_PY" train.py "${common[@]}" --name "$name" --batch-seconds "$batch" \
    --max-minutes "$minutes" "$@") > "$log" 2>&1 || status=$?
  tail -n 3 "$log"
  printf '{"kind": "%s", "name": "%s", "batch_seconds": %s, "minutes": %s, "exit": %s, "log": "%s", "folder": "%s"}\n' \
    "$kind" "$name" "$batch" "$minutes" "$status" "$log" "$TRAIN_ROOT/out/train/$name" >> "$runs"
}

# 3. Speed at each batch size.
set -- $batches
middle="${2:-$1}"
[ "$dry" = 1 ] || rm -f "$runs"
for batch in $batches; do
  [ "$dry" = 1 ] || rm -rf "$TRAIN_ROOT/out/train/probe-b$batch"
  run speed "probe-b$batch" "probe-b$batch" "$batch" "$minutes"
  # The checkpoint --max-minutes saved: 7.5 GB, kept only for the resume below.
  [ "$batch" = "$middle" ] || rm -rf "$TRAIN_ROOT/out/train/probe-b$batch/checkpoints"
done

# 4. A resume from the middle run's checkpoint.
[ "$dry" = 1 ] || rm -rf "$TRAIN_ROOT/out/train/probe-resume"
run resume probe-resume probe-resume "$middle" 1 --resume "$TRAIN_ROOT/out/train/probe-b$middle"
if [ "$dry" = 0 ]; then
  grep -m 2 "resumed from\|not resumed" "$out/probe-resume.log" || echo "the resumed run never said it resumed: read $out/probe-resume.log"
  rm -rf "$TRAIN_ROOT/out/train/probe-b$middle/checkpoints" "$TRAIN_ROOT/out/train/probe-resume/checkpoints"
fi

# 5. The report.
[ "$dry" = 1 ] && exit 0
"$TRAIN_PY" "$here/probe_report.py" --runs "$runs" --loader "$out/loader-speed.json" --out "$out/probe.json"
