#!/bin/zsh
# Every test set of this study through one asr-bench build.
#
#   research/level-2026-11/matrix.sh <build>/release/asr-bench <out-dir>
#   uv run --offline --quiet --with jiwer==4.0.0 python research/level-2026-11/score_all.py <out-dir> ...
#
# The builds measured (swift build -c release --product asr-bench in
# Packages/LocalASR, with a --scratch-path outside the repository):
#
#   base         1a47b349 (main)
#   quiet        12988b97 (quiet speech raised)
#   both         031378cc (and the stretches of a piece brought to one level)
#   split-all    031378cc + split-passes.patch, run with LEVEL_SPLIT=all
#   split-level  031378cc + split-passes.patch, run with LEVEL_SPLIT unset
#   floor        031378cc + planner-floor.patch (long-path sets only)
#
# Inputs are public FLEURS audio prepared on this Mac: the scorecard root
# (~/.openramble/voice/scorecard-root), the noise board
# (~/.openramble/voice/boards/noise), the joined clips of the training pilot's
# step 9 (~/.openramble/voice/train/out/step9), and copies prep.py makes in
# ~/.openramble/voice/level/data the first time. One engine at a time; Metal
# plus one thread.
set -e
bench=$1
out=$2
here=${0:A:h}
voice=$HOME/.openramble/voice
level=$voice/level
model=$voice/train/shipped-link
inputs=$voice/scorecard-root/scorecard-inputs.json
run() { PYTHONDONTWRITEBYTECODE=1 python3 $here/run.py --bench $bench --model-dir $model "$@" }
prep() { PYTHONDONTWRITEBYTECODE=1 python3 $here/prep.py "$@" }

if [[ ! -f $level/data/takes-gain-30/manifest.json ]]; then
  mkdir -p $level
  python3 - $inputs $level <<'EOF'
import json, sys
inputs, level = json.load(open(sys.argv[1])), sys.argv[2]
json.dump([r for r in inputs["generated"] if r["suite"] == "noise"], open(f"{level}/noise-11.json", "w"), indent=1)
json.dump([r for r in inputs["generated"] if r["suite"] == "takes"], open(f"{level}/takes.json", "w"), indent=1)
json.dump([r for r in inputs["hour"] if r["id"] in ("mixed-60s", "mixed-600s")], open(f"{level}/mixed.json", "w"), indent=1)
EOF
  prep $level/noise-11.json --rule gain:-30 --out-dir $level/data/noise11-gain-30
  prep $level/noise-11.json --rule gain:-50 --out-dir $level/data/noise11-gain-50
  prep $level/takes.json --rule gain:-30 --out-dir $level/data/takes-gain-30
fi

for condition in quiet30 quiet30up pink10 pink5 pink0 voice10 voice5 echo; do
  run --manifest $voice/boards/noise/inputs.json --key $condition --out $out/noise-$condition.jsonl
done
run --manifest $voice/train/out/step9/manifest.json --out $out/step9.jsonl
run --manifest $voice/train/out/step9/levels-manifest.json --out $out/step9-levels.jsonl
run --manifest $level/noise-11.json --out $out/nospeech.jsonl
run --manifest $level/data/noise11-gain-30/manifest.json --out $out/nospeech-30.jsonl
run --manifest $level/data/noise11-gain-50/manifest.json --out $out/nospeech-50.jsonl
run --manifest $level/takes.json --out $out/takes.jsonl
run --manifest $level/data/takes-gain-30/manifest.json --out $out/takes-quiet30.jsonl
run --manifest $level/mixed.json --mode file --out $out/mixed.jsonl
run --manifest $inputs --key fleurs --out $out/fleurs.jsonl
run --manifest $inputs --key fleurs_full --out $out/fleurs_full.jsonl
echo "matrix done: $out"
