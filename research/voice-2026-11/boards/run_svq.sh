#!/bin/bash
# The SVQ board (boards/svq.py): the model we ship on all four conditions in English and
# Russian, and Fluid Speech Pro, Fluid Speech Mini (English) and Apple (English) on the
# background-speech clips. Ultra's published weights at full precision run on the English
# sample too, because that is the model a vendor's "Parakeet Ultra" number is about.
#
#   ./boards/run_svq.sh [sample]
#   ./boards/run_svq.sh gate
#
# All 39,916 clips take the shipped model about 100 minutes on this Mac, so the work is ordered
# to give a whole board early. First the shipped model on every background-speech clip. Then the
# three others on a fixed random sample of 1,500 background-speech clips per language, and the
# shipped model on a sample of 1,500 clips of each other condition. The scores are written then,
# and `sample` stops there. Last the three others run on every background-speech clip, and the
# scores are written again.
#
# `gate` does one other thing and stops: the model we ship on the gate suites (boards/svq.py split).
# No speaker of a gate suite is in a test suite. The test suites are the test speakers' part of the
# samples, where the rivals are, and the gate suites decide the trials. They run through
# boards/gate_run.py, the build of the app's path the ship gate uses, and their scores carry margins
# drawn by speaker.
#
# One model at a time, and it waits while ~/.openramble/release-window exists, as run_crowd.sh does.
# Clips:       ~/.openramble/voice/boards/svq/{audio,inputs.json}, from train/fetch's source `svq`
# Transcripts: ~/.openramble/voice/boards/svq/out/<model>/<language>_<condition>[_sample].jsonl
# Scores:      boards/results/svq.json
# Gate:        ~/.openramble/voice/boards/svq/out-gate/ultra/<language>_<condition>_gate.jsonl, boards/results/svq-gate.json
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../train/env.sh"
teachers="$HOME/.openramble/voice/teachers"
svq="$HOME/.openramble/voice/boards/svq"

quiet() { while [ -e "$HOME/.openramble/release-window" ]; do echo "$(date '+%H:%M:%S') release window open, waiting"; sleep 60; done; }

cd "$here/../train"
if [ ! -s "$svq/inputs.json" ]; then
  quiet; "$TRAIN_PY" fetch/fetch.py get svq && "$TRAIN_PY" ../boards/svq.py build --sample 1500 || exit 1
fi

if [ "${1:-}" = "gate" ]; then
  suites=""
  for language in en ru; do for c in clean background_speech media_noise traffic_noise; do suites="$suites,${language}_${c}_gate"; done; done
  grep -q '"en_clean_test"' "$svq/inputs.json" || python3 ../boards/svq.py split || exit 1
  nice -n 15 python3 ../boards/gate_run.py --model-dir "${2:-$HOME/.openramble/voice/gate/models/shipped}" --out "$svq/out-gate/ultra" \
    --inputs "$svq/inputs.json" --suites "${suites#,}" || exit 1
  uv run --quiet --with jiwer==4.0.0 --with numpy --with whisper-normalizer==1.0.1 python ../boards/svq.py score \
    "ultra=$svq/out-gate/ultra" --out "$here/results/svq-gate.json"
  exit
fi

# The model we ship, through the app's own path.
ours() {
  mkdir -p "$svq/out/ultra"
  for suite in "$@"; do
    [ -s "$svq/out/ultra/$suite.jsonl" ] && continue
    quiet
    (cd "$here/../train" && SCORECARD_INPUTS="$svq/inputs.json" python3 engine_run.py asr-bench \
      --model-dir "$TRAIN_ROOT/shipped-link" --suite "$suite" --out "$svq/out/ultra/$suite.jsonl" > /dev/null) || echo "FAILED ultra $suite"
  done
}

# The others on background speech: $1 is "_sample" for the 1,500 clips, or empty for every clip.
others() {
  cd "$here/../teachers"
  quiet; "$TRAIN_PY" fluid_pro.py --sets "svq_background_speech${1}_en,svq_background_speech${1}_ru" || echo "FAILED fluid-speech-pro"
  local mini="$teachers/out/fluid-speech-mini-onnx" set="svq_background_speech${1}_en"
  if [ ! -s "$mini/$set.jsonl" ]; then
    quiet; "$TRAIN_PY" mini_features.py "$set" && "$teachers/onnx-env/bin/python" fluid_mini_onnx.py "$set" || echo "FAILED fluid-speech-mini-onnx"
    rm -f "$mini/features/$set.npz"    # the features of 7,027 clips are over a gigabyte
  fi
  quiet; python3 run.py --name phone-apple-speechtranscriber --model "$teachers/apple/apple-transcribe" --backend apple --sets "$set" || echo "FAILED apple"
}

# One folder per model in the scorer's shape, then the scores.
scores() {
  cd "$here/../teachers"
  python3 - "$svq" <<'PY'
import json, shutil, sys
from pathlib import Path
from common import OUT, SVQ
svq = Path(sys.argv[1])
for name in ("fluid-speech-pro", "fluid-speech-mini-onnx", "phone-apple-speechtranscriber", "parakeet-ultra-full"):
    for condition in SVQ:
        for language in ("en", "ru"):
            for sample in ("", "_sample"):
                source = OUT / name / f"svq_{condition}{sample}_{language}.jsonl"
                if source.exists():
                    (svq / "out" / name).mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, svq / "out" / name / f"{language}_{condition}{sample}.jsonl")
# The shipped model ran on every background-speech clip; its lines for the sample are among them.
inputs = json.loads((svq / "inputs.json").read_text())
for language in ("en", "ru"):
    whole = svq / "out" / "ultra" / f"{language}_background_speech.jsonl"
    if whole.exists():
        wanted = {row["id"] for row in inputs[f"{language}_background_speech_sample"]}
        lines = [line for line in whole.read_text().splitlines() if line.strip() and json.loads(line)["id"] in wanted]
        (svq / "out" / "ultra" / f"{language}_background_speech_sample.jsonl").write_text("\n".join(lines) + "\n")
# The test suites (boards/svq.py split) are the test speakers' part of each sample, so a model that ran a
# sample has its lines for the test suite among them.
for folder in sorted((svq / "out").iterdir()):
    for sample in sorted(folder.glob("*_sample.jsonl")):
        suite = sample.name.removesuffix("_sample.jsonl") + "_test"
        if suite in inputs:
            wanted = {row["id"] for row in inputs[suite]}
            lines = [line for line in sample.read_text().splitlines() if line.strip() and json.loads(line)["id"] in wanted]
            (folder / f"{suite}.jsonl").write_text("\n".join(lines) + "\n")
PY
  cd "$here/../train"
  uv run --quiet --with jiwer==4.0.0 --with numpy --with whisper-normalizer==1.0.1 python ../boards/svq.py score \
    "ultra=$svq/out/ultra" "fluid-speech-pro=$svq/out/fluid-speech-pro" \
    "fluid-speech-mini=$svq/out/fluid-speech-mini-onnx" "apple=$svq/out/phone-apple-speechtranscriber" \
    "ultra-full-precision=$svq/out/parakeet-ultra-full" \
    --out "$here/results/svq.json"
}

ours en_background_speech ru_background_speech
others _sample
quiet; (cd "$here/../teachers" && "$TRAIN_PY" ultra_full.py --sets svq_background_speech_sample_en) || echo "FAILED parakeet-ultra-full"
ours en_clean_sample en_media_noise_sample en_traffic_noise_sample ru_clean_sample ru_media_noise_sample ru_traffic_noise_sample
scores
[ "${1:-}" = "sample" ] && exit 0
others ""
scores
