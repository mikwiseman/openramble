#!/bin/sh
# run.sh MODEL_DIR LIST_OF_WAVS WORK_DIR: the whole count, two processes. Words
# and sound stay in WORK_DIR; the counts are printed.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
model=$1 list=$2 work=$3
mkdir -p "$work"
turn="$work/smart-turn-v3.2-cpu.onnx"
[ -f "$turn" ] || curl -fsSL -o "$turn" \
    https://huggingface.co/pipecat-ai/smart-turn-v3/resolve/f766f81d3cfdf7737ac64aad813d91bbfd56bf93/smart-turn-v3.2-cpu.onnx
echo "2bb026316b14a660486a75b1733cd3fbab8c2fd0314dc9af7be49f8cca967e4f  $turn" | shasum -a 256 -c - >/dev/null
export CARGO_TARGET_DIR="$work/target"
(cd "$here/listen" && cargo build --release)
for k in 0 1; do
    (THREADS=1 "$work/target/release/listen" "$model" "$list" "$work/heard.$k.jsonl" --part $k/2 &&
        python3 "$here/turn.py" "$turn" "$work/heard.$k.jsonl" "$work/turn.$k.jsonl") &
done
wait
python3 "$here/pauses.py" "$work/turn.0.jsonl" "$work/turn.1.jsonl"
