#!/bin/bash
# The crowd gate for the model we ship and the two models whose numbers are the crowd trial's limits.
#
#   python3 boards/crowd_conditions.py --gate    # once: the clips
#   ./boards/run_crowd_gate.sh [ours|rivals|scores] [MODEL_DIR]
#
# The model we ship runs all eleven conditions and the clean clips through the app's own path
# (boards/gate_run.py). Fluid Speech Pro runs where a voice talks after or before the speaker
# and against one voice, in both languages. Fluid Speech Mini runs against one voice in English.
# Those are the conditions the trial's limits come from. Both run our own PyTorch and ONNX code
# on their published weights (teachers/fluid_pro.py, teachers/fluid_mini_onnx.py).
# With no first argument all three steps run in that order, the long PyTorch runs last.
#
# One model at a time, at low priority and on four threads, and it waits while
# ~/.openramble/release-window exists.
# Clips:       ~/.openramble/voice/boards/crowd-gate/{<condition>/*.wav, inputs.json}
# Transcripts: ~/.openramble/voice/boards/crowd-gate/out/<model>/<condition>.jsonl
# Scores:      boards/results/crowd-gate.json, each number with its margin
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
source "$here/../train/env.sh"
teachers="$HOME/.openramble/voice/teachers"
gate="$HOME/.openramble/voice/boards/crowd-gate"
step="${1:-all}"
model="${2:-$HOME/.openramble/voice/gate/shipped}"
quiet() { while [ -e "$HOME/.openramble/release-window" ]; do echo "$(date '+%H:%M:%S') release window open, waiting"; sleep 60; done; }

if [ "$step" = all ] || [ "$step" = ours ]; then
  nice -n 15 python3 "$here/gate_run.py" --model-dir "$model" --out "$gate/out/ultra" --inputs "$gate/inputs.json" \
    --suites far1_5,cross5,babble4_10,babble4_5,babble4_0,babble8_5,only_far1,only_babble4,after15,after10,before15 || echo "FAILED ultra"
  nice -n 15 python3 "$here/gate_run.py" --model-dir "$model" --out "$gate/out/ultra" --inputs "$SCORECARD_INPUTS" \
    --suites fleurs_full && cp "$gate/out/ultra/fleurs_full.jsonl" "$gate/out/ultra/clean.jsonl" || echo "FAILED ultra clean"
fi

if [ "$step" = all ] || [ "$step" = rivals ]; then
  cd "$here/../teachers"
  pro=""
  for c in after15 after10 before15 far1_5 cross5; do pro="$pro,gate_${c}_en,gate_${c}_ru"; done
  quiet; nice -n 15 "$TRAIN_PY" fluid_pro.py --sets "${pro#,}" || echo "FAILED fluid-speech-pro"
  mini=""
  for c in far1_5 cross5; do [ -s "$teachers/out/fluid-speech-mini-onnx/gate_${c}_en.jsonl" ] || mini="$mini gate_${c}_en"; done
  if [ -n "$mini" ]; then
    quiet; nice -n 15 "$TRAIN_PY" mini_features.py $mini && nice -n 15 "$teachers/onnx-env/bin/python" fluid_mini_onnx.py $mini \
      || echo "FAILED fluid-speech-mini-onnx"
    for set in $mini; do rm -f "$teachers/out/fluid-speech-mini-onnx/features/$set.npz"; done
  fi
fi

if [ "$step" = all ] || [ "$step" = scores ]; then
  # One folder per model in the scorer's shape: <condition>.jsonl with both languages, and clean.jsonl.
  cd "$here/../teachers"
  python3 - "$gate" <<'PY'
import sys
from pathlib import Path
from common import CROWD, OUT
gate = Path(sys.argv[1])
for name in ("fluid-speech-pro", "fluid-speech-mini-onnx"):
    folder = gate / "out" / name
    folder.mkdir(parents=True, exist_ok=True)
    for condition in CROWD:
        lines = [line for language in ("en", "ru") if (OUT / name / f"gate_{condition}_{language}.jsonl").exists()
                 for line in (OUT / name / f"gate_{condition}_{language}.jsonl").read_text().splitlines() if line.strip()]
        if lines:
            (folder / f"{condition}.jsonl").write_text("\n".join(lines) + "\n")
    clean = [line for language in ("en", "ru") if (OUT / name / f"{language}_fleurs.jsonl").exists()
             for line in (OUT / name / f"{language}_fleurs.jsonl").read_text().splitlines() if line.strip()]
    if clean:
        (folder / "clean.jsonl").write_text("\n".join(clean) + "\n")
PY
  cd "$here/../train"
  uv run --quiet --with jiwer==4.0.0 --with numpy python ../boards/crowd_score.py --inputs "$gate/inputs.json" \
    "ultra=$gate/out/ultra" "fluid-speech-pro=$gate/out/fluid-speech-pro" "fluid-speech-mini=$gate/out/fluid-speech-mini-onnx" \
    --out "$here/results/crowd-gate.json"
fi
