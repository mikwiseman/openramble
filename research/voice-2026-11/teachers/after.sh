#!/bin/bash
# Everything in the order it was asked for: the GGUF teachers, TheStage's Whisper once it is
# converted, Fluid Speech Pro in PyTorch, then the phone class. One model at a time.
#
#   nohup ./after.sh >> ~/.openramble/voice/teachers/bakeoff.log 2>&1 &
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"
source ../train/env.sh
teachers="$HOME/.openramble/voice/teachers"
tally() { uv run --quiet --with jiwer==4.0.0 python "$here/tally.py" "$@"; }
wait_memory() {  # GB needed
  for _ in $(seq 60); do
    python3 -c "from common import free_gb; import sys; sys.exit(free_gb() < $1)" && return 0
    echo "$(date +%T) waiting for $1 GB of free memory"; sleep 30
  done
  return 1
}

python3 bakeoff.py ultra-q4km-cpu whisper-large-v3 qwen3-asr-1.7b gigaam-v3-rnnt gigaam-v3-e2e-rnnt canary-1b-v2 \
  cohere-transcribe canary-qwen-2.5b whisper-large-v3-turbo hebrew-parakeet granite-speech-4.1-2b voxtral-mini-4b-realtime

until [ -f "$teachers/thewhisper-large-v3-turbo/thewhisper-large-v3-turbo-Q8_0.gguf" ] && ! pgrep -f thestage.sh >/dev/null; do
  pgrep -f thestage.sh >/dev/null || break
  sleep 30
done
python3 bakeoff.py thewhisper-large-v3-turbo

echo "$(date +%T) fluid-speech-pro: check"
wait_memory 6 && "$TRAIN_PY" fluid_pro.py --check && tally fluid-speech-pro-check
if python3 -c "
import json, sys
d = json.load(open('results/fluid-speech-pro-check.json'))['sets']
sys.exit(not (d['en_fleurs']['wer'] < 0.15 and d['ru_fleurs']['wer'] < 0.15))"; then
  echo "$(date +%T) fluid-speech-pro: full run"
  wait_memory 6 && "$TRAIN_PY" fluid_pro.py --sets en,ru && tally fluid-speech-pro
else
  echo "$(date +%T) fluid-speech-pro: check failed, no full run"
fi

python3 bakeoff.py phone-moonshine-streaming-small phone-moonshine-streaming-medium phone-moonshine-base \
  phone-whisper-base phone-whisper-small phone-parakeet-tdt_ctc-110m phone-canary-180m-flash \
  phone-nemotron-3.5-asr-streaming-0.6b phone-apple-speechtranscriber
# NVIDIA's card lists Hebrew for this model, handy-computer's does not; try it.
python3 run.py --name phone-nemotron-3.5-asr-streaming-0.6b \
  --model "$teachers/phone-nemotron-3.5-asr-streaming-0.6b/nemotron-3.5-asr-streaming-0.6b-Q8_0.gguf" --sets he --backend cpu
tally phone-nemotron-3.5-asr-streaming-0.6b

echo "$(date +%T) fluid-speech-mini-onnx"
wait_memory 2 && "$teachers/onnx-env/bin/python" fluid_mini_onnx.py pink5_en voice5_en en_fleurs && tally fluid-speech-mini-onnx
echo "$(date +%T) after.sh done"
