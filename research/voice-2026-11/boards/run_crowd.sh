#!/bin/bash
# The crowd board for the model we ship and the models we must pass.
#
#   python3 boards/crowd_conditions.py     # once: the clips
#   ./boards/run_crowd.sh                  # every model, then the scores
#
# One model at a time. While ~/.openramble/release-window exists a release is being
# built on this Mac, and its timing gate needs a quiet machine, so this waits.
# Transcripts: ~/.openramble/voice/teachers/out/<model>/<condition>_<language>.jsonl
# Scores:      boards/results/crowd.json
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../train/env.sh"
teachers="$HOME/.openramble/voice/teachers"
crowd="$HOME/.openramble/voice/boards/crowd"
cd "$here/../teachers"

quiet() { while [ -e "$HOME/.openramble/release-window" ]; do echo "$(date '+%H:%M:%S') release window open, waiting"; sleep 60; done; }
conditions="far1_5 cross5 babble4_10 babble4_5 babble4_0 babble8_5 only_far1 only_babble4 after15 after10 before15"

# The model we ship, through the app's own path.
ultra="$crowd/out/ultra"
mkdir -p "$ultra"
if [ ! -s "$ultra/clean.jsonl" ]; then quiet; (cd "$here/../train" && python3 engine_run.py asr-bench --model-dir "$TRAIN_ROOT/shipped-link" --suite fleurs --out "$ultra/clean.jsonl" > /dev/null); fi
for c in $conditions; do
  [ -s "$ultra/$c.jsonl" ] && continue
  quiet
  (cd "$here/../train" && SCORECARD_INPUTS="$crowd/inputs.json" python3 engine_run.py asr-bench \
    --model-dir "$TRAIN_ROOT/shipped-link" --suite "$c" --out "$ultra/$c.jsonl" > /dev/null) || echo "FAILED ultra $c"
done

quiet; "$TRAIN_PY" fluid_pro.py --sets crowd_en,crowd_ru || echo "FAILED fluid-speech-pro"
# Mini is English only, and its two scripts do not skip a set that is done, so only the missing ones are named.
english=""
for c in $conditions; do [ -s "$teachers/out/fluid-speech-mini-onnx/${c}_en.jsonl" ] || english="$english ${c}_en"; done
if [ -n "$english" ]; then
  quiet; "$TRAIN_PY" mini_features.py $english && "$teachers/onnx-env/bin/python" fluid_mini_onnx.py $english || echo "FAILED fluid-speech-mini-onnx"
fi
quiet; python3 run.py --name phone-apple-speechtranscriber --model "$teachers/apple/apple-transcribe" --backend apple --sets crowd_en || echo "FAILED apple"
quiet; python3 run.py --name thewhisper-large-v3-turbo --model "$teachers/thewhisper-large-v3-turbo/thewhisper-large-v3-turbo-Q8_0.gguf" --sets crowd_en,crowd_ru || echo "FAILED thewhisper"
quiet; python3 run.py --name whisper-large-v3-turbo --model "$teachers/whisper-large-v3-turbo/whisper-large-v3-turbo-Q8_0.gguf" --sets crowd_en,crowd_ru || echo "FAILED whisper turbo"

# One folder per model in the scorer's shape: <condition>.jsonl with both languages, and clean.jsonl.
python3 - "$crowd" <<'EOF'
import json, sys
from pathlib import Path
from common import CROWD, OUT, VOICE
crowd = Path(sys.argv[1])
# A model's clean transcripts are of the full FLEURS test, whose ids differ from the frozen 200's.
# The same recording has the same file name in both, so that name carries a clean line over.
scorecard = json.loads((VOICE / "scorecard-root/scorecard-inputs.json").read_text())
by_file = {Path(c["path"]).name: c["id"] for c in scorecard["fleurs"]}
frozen = {c["id"]: by_file[Path(c["path"]).name] for c in scorecard["fleurs_full"] if Path(c["path"]).name in by_file}
for name in ("fluid-speech-pro", "fluid-speech-mini-onnx", "phone-apple-speechtranscriber",
             "thewhisper-large-v3-turbo", "whisper-large-v3-turbo"):
    folder = crowd / "out" / name
    folder.mkdir(parents=True, exist_ok=True)
    for condition in CROWD:
        lines = [line for language in ("en", "ru") if (OUT / name / f"{condition}_{language}.jsonl").exists()
                 for line in (OUT / name / f"{condition}_{language}.jsonl").read_text().splitlines() if line.strip()]
        if lines:
            (folder / f"{condition}.jsonl").write_text("\n".join(lines) + "\n")
    clean = [json.dumps({**json.loads(line), "id": frozen[json.loads(line)["id"]]}, ensure_ascii=False)
             for language in ("en", "ru") if (OUT / name / f"{language}_fleurs.jsonl").exists()
             for line in (OUT / name / f"{language}_fleurs.jsonl").read_text().splitlines()
             if line.strip() and json.loads(line)["id"] in frozen]
    if clean:
        (folder / "clean.jsonl").write_text("\n".join(clean) + "\n")
EOF

cd "$here/../train"
uv run --quiet --with jiwer==4.0.0 --with numpy python ../boards/crowd_score.py \
  "ultra=$crowd/out/ultra" "fluid-speech-pro=$crowd/out/fluid-speech-pro" \
  "fluid-speech-mini=$crowd/out/fluid-speech-mini-onnx" "apple=$crowd/out/phone-apple-speechtranscriber" \
  "thewhisper-turbo=$crowd/out/thewhisper-large-v3-turbo" "whisper-turbo=$crowd/out/whisper-large-v3-turbo" \
  --out "$here/results/crowd.json"
