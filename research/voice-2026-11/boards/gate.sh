#!/bin/bash
# The ship gate: one model file through the app's own path on every test set.
#
#   ./boards/gate.sh MODEL_DIR [--name NAME]
#   uv run --quiet --with jiwer==4.0.0 --with numpy python boards/gate_report.py NAME
#
# MODEL_DIR holds exactly one GGUF file, the file that would ship. NAME is the folder its
# results go to, ~/.openramble/voice/gate/NAME, and it defaults to the model folder's name.
# The model we ship is run once as `shipped`, and gate_report.py compares every other
# NAME with it.
#
# The path is asr-bench built from the release the app ships (boards/gate_run.py says which
# build), with the network denied. A take goes through the call a finished dictation reaches,
# and the hour files go through file import. The sets, all test sets, never tuned on:
#
#   full FLEURS in English and Russian, and the frozen 200 clips
#   the eight noise sets and the eleven conditions of the 200-clip crowd test
#   four public Russian sets, and two that no training of ours or of the teacher has seen, 600 clips each
#   Google's recorded questions, the test speakers' part of each condition's sample
#   2,000 recorded sounds without speech, and the eleven made clips of silence and noise
#   Hebrew FLEURS, which gate_report.py shows only for a model that writes Hebrew
#   whispered and normal speech of the same people
#   the scorecard's five long files
#   the Dictation Bench's 151 clips, then the app's own text pipeline in both modes
#   Mik's private clips, kept as totals in NAME/private.json and never as text
#
# Each set records its speed and peak memory in NAME/run.json, next to the model file's size.
# A set that is already whole is skipped, so the script can be run again after a stop.
# It runs one set at a time at low priority and waits while ~/.openramble/release-window exists.
#
# The builds. gate_run.py runs ~/.openramble/voice/gate/asr-bench-0.45.0/asr-bench, and the text
# pipeline is ~/.openramble/voice/gate/generator-0.45.0/GenerateFixtures. Both are copies of what
# the release worktree built at the commit of release 0.45.0, and the file SOURCE_COMMIT beside
# each names that commit. The first is Packages/LocalASR/.build/out/Products/Release with its
# framework and bundles, and the second is core/conformance/generator's build with its bundle.
# After a release that changes Packages/LocalASR or the text pipeline, copy the new builds to
# folders of their own and name them in GATE_ASR_BENCH and GATE_GENERATOR.
# The model we ship is ~/.openramble/voice/gate/models/shipped, a link to the folder that holds the
# GGUF file whose hash is in Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json. Its
# run is made with: ./boards/gate.sh ~/.openramble/voice/gate/models/shipped --name shipped
#
# Judging the Dictation Bench drafts is a separate step, because it sends the public clips'
# text to a judge model. The drafts are NAME/drafts-prose.json. Put the judge's answers in
# NAME/judge/out-*.json, in the form boards/dictation_bench_score.py reads, and run this
# script again: it then writes NAME/dictation-score.json, which the report picks up.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] || { sed -n '2,6p' "$0"; exit 2; }
model="$(cd "$1" && pwd)"; shift
name="$(basename "$model")"
while [ $# -gt 0 ]; do
  case "$1" in
    --name) name="$2"; shift 2 ;;
    *) echo "unknown argument $1"; exit 2 ;;
  esac
done
voice="$HOME/.openramble/voice"
out="$voice/gate/$name"
scorecard="$voice/scorecard-root/scorecard-inputs.json"
generator="${GATE_GENERATOR:-$voice/gate/generator-0.45.0/GenerateFixtures}"
bench="$voice/boards/dictation-bench"
mkdir -p "$out"
[ "$(cd "$out" && pwd -P)" != "$(cd "$model" && pwd -P)" ] || { echo "the results folder $out is the model folder: name the run with --name"; exit 2; }
failed=0
# GATE_LIMIT=3 takes three clips of each set, to try this script in two minutes. Such a run is not a score.
run() { nice -n 15 python3 "$here/gate_run.py" --model-dir "$model" --out "$out" ${GATE_LIMIT:+--limit "$GATE_LIMIT"} "$@" || { echo "FAILED: $*"; failed=1; }; }

run --inputs "$scorecard" --suites fleurs_full,fleurs
run --inputs "$voice/boards/noise/inputs.json" --prefix noise- --suites pink10,pink5,pink0,voice10,voice5,echo,quiet30,quiet30up
run --inputs "$voice/boards/crowd/inputs.json" --prefix crowd- \
    --suites far1_5,cross5,babble4_10,babble4_5,babble4_0,babble8_5,only_far1,only_babble4,after15,after10,before15
run --inputs "$voice/boards/ru/inputs.json" --prefix ru- --suites ruls,golos_farfield,golos_crowd,sova_devices,openstt_youtube,openstt_calls
run --inputs "$voice/boards/svq/inputs.json" --prefix svq- \
    --suites en_clean_test,en_background_speech_test,en_media_noise_test,en_traffic_noise_test,ru_clean_test,ru_background_speech_test,ru_media_noise_test,ru_traffic_noise_test
run --inputs "$voice/boards/nospeech/inputs.json" --prefix nospeech- --suites recorded,made
run --inputs "$voice/boards/he/inputs.json" --suites he_fleurs
run --inputs "$voice/boards/whispered/inputs.json" --prefix whispered- --suites whisper,regular
run --inputs "$scorecard" --suites hour --mode file
if python3 -c "import json,sys; sys.exit(0 if json.load(open('$scorecard')).get('langbug') else 1)"; then
  run --inputs "$scorecard" --suites langbug --private
fi

# The Dictation Bench: the model's text, then the app's text pipeline in both modes.
run --inputs "$bench/inputs.json" --suites dictation_bench
if [ -s "$out/dictation_bench.jsonl" ] && [ ! -s "$out/drafts-prose.json" -o "$out/dictation_bench.jsonl" -nt "$out/drafts-prose.json" ]; then
  for mode in prose verbatim; do
    python3 - "$out" "$mode" <<'PY'
import json, sys
from pathlib import Path
folder, mode = Path(sys.argv[1]), sys.argv[2]
rows = [json.loads(line) for line in (folder / "dictation_bench.jsonl").read_text().splitlines() if line.strip()]
cases = [{"name": r["id"], "dictionary": [], "allowPressReturnCommand": False, "phoneticMatching": True,
          "mode": mode, "input": r.get("text", "")} for r in rows]
(folder / f"corpus-{mode}.json").write_text(json.dumps(cases, ensure_ascii=False))
PY
    "$generator" "$out/corpus-$mode.json" "$out/drafts-$mode.json" 2>/dev/null || { echo "FAILED: the text pipeline, $mode"; failed=1; }
    rm -f "$out/corpus-$mode.json"
  done
fi
if ls "$out"/judge/out-*.json > /dev/null 2>&1; then
  "$bench/amend-env/bin/python" "$here/dictation_bench_score.py" --root "$out" --out "$out/dictation-score.json" > /dev/null \
    || { echo "FAILED: scoring the judged drafts"; failed=1; }
else
  echo "The Dictation Bench drafts are not judged: see the top of this script. Drafts: $out/drafts-prose.json"
fi
[ "$failed" = 0 ] && echo "gate run for $name is whole: $out" || echo "gate run for $name has failures"
exit "$failed"
