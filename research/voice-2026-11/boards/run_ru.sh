#!/bin/bash
# Measure the model the app ships and the two GigaAM-v3 teachers on the public
# Russian test sets fetched by fetch_ru.py, with the scorecard's own scoring.
#
#   ./boards/run_ru.sh
#   ./boards/run_ru.sh gate
#
# The shipped model runs through `asr-bench serve`, the app's own path. The
# teachers run through the fork's transcribe-cli, because the app has no adapter
# for them. Both were built by the pilot (see ../train/README.md).
# Results: ~/.openramble/voice/boards/ru/out/ and ./results/ru-<set>.json
#
# `gate` measures the model we ship on a second 600 clips of each set and stops. Those clips are
# the keys <set>_gate, made by `fetch_ru.py --limit 600 --gate 600`, and none of them is among
# the 600 above. The 600 above stay the test, and the gate clips decide the trials. They run
# through boards/gate_run.py, the build of the app's path the ship gate uses. The mirrors hold no
# speaker names, so a margin is drawn by sentence. For read books, where a few readers speak the
# whole set, that margin is a lower limit.
# Results: ~/.openramble/voice/boards/ru/out-gate/ultra/ and ./results/ru-gate.json, with margins
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../train"
source env.sh

if [ "${1:-}" = "gate" ]; then
  ru="$HOME/.openramble/voice/boards/ru"
  grep -q '"ruls_gate"' "$ru/inputs.json" || nice -n 15 python3 ../boards/fetch_ru.py --limit 600 --gate 600
  nice -n 15 python3 ../boards/gate_run.py --model-dir "${2:-$HOME/.openramble/voice/gate/models/shipped}" --out "$ru/out-gate/ultra" \
    --inputs "$ru/inputs.json" --suites ruls_gate,golos_farfield_gate,golos_crowd_gate,sova_devices_gate
  uv run --quiet --with jiwer==4.0.0 --with numpy python - "$ru" "$here/results/ru-gate.json" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, "../boards")
import margins
from score import scorecard
card, ru, out = scorecard(), Path(sys.argv[1]), Path(sys.argv[2])
inputs = json.loads((ru / "inputs.json").read_text())
result, every = {}, ([], [], [])
for suite in ("ruls_gate", "golos_farfield_gate", "golos_crowd_gate", "sova_devices_gate", "all four"):
    if suite != "all four":
        texts = {row["id"]: row["text"] for row in map(json.loads, (ru / "out-gate/ultra" / f"{suite}.jsonl").read_text().splitlines())}
        counts = [card.wer_counts([(clip["reference"], texts[clip["id"]])]) for clip in inputs[suite]]
        wrong = [c["substitutions"] + c["deletions"] + c["insertions"] for c in counts]
        words = [c["reference_words"] for c in counts]
        said = [card.norm(clip["reference"]) for clip in inputs[suite]]
        every[0].extend(wrong), every[1].extend(words), every[2].extend(said)
    else:
        wrong, words, said = every
    wer, wer_margin = margins.ratio(wrong, words, groups=said)
    bad, bad_margin = margins.ratio([w > 0.25 * n for w, n in zip(wrong, words)], [1] * len(words), groups=said)
    result[suite] = {"clips": len(words), "sentences": len(set(said)), "reference_words": sum(words), "wer": round(wer, 4),
                     "wer_margin": [round(x, 4) for x in wer_margin], "bad_takes": round(bad, 3),
                     "bad_takes_margin": [round(x, 3) for x in bad_margin]}
    print(f"{suite:22s} {len(words):5d} clips, {len(set(said)):4d} sentences  word errors {wer * 100:5.2f}% [{wer_margin[0] * 100:.2f}, {wer_margin[1] * 100:.2f}]"
          f"  bad takes {bad * 100:4.1f}% [{bad_margin[0] * 100:.1f}, {bad_margin[1] * 100:.1f}]")
out.write_text(json.dumps({"ultra": result}, ensure_ascii=False, indent=1) + "\n")
PY
  exit
fi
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
