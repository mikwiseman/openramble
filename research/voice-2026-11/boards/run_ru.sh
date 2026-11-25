#!/bin/bash
# Measure the model the app ships and the two GigaAM-v3 teachers on the public
# Russian test sets fetched by fetch_ru.py, with the scorecard's own scoring.
#
#   ./boards/run_ru.sh
#
# The shipped model runs through `asr-bench serve`, the app's own path. The
# teachers run through the fork's transcribe-cli, because the app has no adapter
# for them. Both were built by the pilot (see ../train/README.md).
# Results: ~/.openramble/voice/boards/ru/out/ and ./results/ru-<set>.json
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../train"
source env.sh
export SCORECARD_INPUTS="$HOME/.openramble/voice/boards/ru/inputs.json"
out="$HOME/.openramble/voice/boards/ru/out"
teachers="$HOME/.openramble/voice/teachers"
mkdir -p "$out" "$here/results"

for suite in ruls golos_farfield golos_crowd sova_devices; do
  python3 engine_run.py asr-bench --model-dir "$TRAIN_ROOT/shipped-link" --suite "$suite" \
    --out "$out/ultra-$suite.jsonl" > /dev/null
  python3 engine_run.py cli --model "$teachers/gigaam-v3-rnnt/gigaam-v3-rnnt-Q8_0.gguf" --backend auto \
    --suite "$suite" --out "$out/gigaam-$suite.jsonl" > /dev/null
  python3 engine_run.py cli --model "$teachers/gigaam-v3-e2e-rnnt/gigaam-v3-e2e-rnnt-Q8_0.gguf" --backend auto \
    --suite "$suite" --out "$out/gigaam-e2e-$suite.jsonl" > /dev/null
  echo "== $suite"
  uv run --quiet --with jiwer==4.0.0 python score.py wer \
    "ultra=$out/ultra-$suite.jsonl" "gigaam-v3=$out/gigaam-$suite.jsonl" "gigaam-v3-e2e=$out/gigaam-e2e-$suite.jsonl" \
    --suite "$suite" --out "$here/results/ru-$suite.json"
done
