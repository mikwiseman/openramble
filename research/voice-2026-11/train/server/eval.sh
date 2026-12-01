#!/bin/bash
# Ultra, or trained weights, on test sets: PyTorch on the card, scored by score.py, one JSON per set.
#
#   bash server/eval.sh [--weights FILE] [--name NAME] [--device cuda] [--limit N] [--dry-run] SET...
#   bash server/eval.sh --part1        every set of money part 1 (see README.md), with Ultra
#   bash server/eval.sh --crowd        the eleven conditions of the crowd test (boards/crowd_conditions.py),
#                                      then their measures: <condition>.crowd.measure.json (trials/measure.py)
#   bash server/eval.sh --crowd-gate   the same eleven conditions on the crowd gate's 1,029 clips, as gate_<condition>
#   bash server/eval.sh --svq-gate     the gate part of Google's recorded questions: four conditions, English and Russian
#   bash server/eval.sh --same [FILE]  the same-text check of part 1: Ultra on the 200 frozen FLEURS clips, and on how many
#                                      of them the words are the ones in FILE, which is our engine's text on the
#                                      full-precision file (send_sets.py sends it; default $TRAIN_ROOT/out/step4/
#                                      asr-bench-roundtrip-f32.jsonl). The words are compared after the scorecard's
#                                      norm: PyTorch writes a mark for a piece it does not know and the engine leaves
#                                      it out, so character for character the pilot's own two transcripts agree on 180
#                                      of 200 clips and in their words on 200. It writes same.json and exits 4 under 198.
#   bash server/eval.sh --extend-vocab --weights FILE SET...   weights trained with train.py --extend-vocab
#                                      (T3): Ultra extended first, by trials/recognize_ext.py
#
# A SET is FILE (a JSON list or JSON lines of clips with id, language, path or audio, and
# reference or text) or FILE:KEY (the list under KEY of a scorecard-style file, such as
# ~/.openramble/voice/boards/ru/inputs.json:ruls), or either after LABEL=, which names the set
# (trials/run.py names every set as trials.json does). recognize.py loads the model once for all
# of them. Per set, in $TRAIN_ROOT/server/eval/NAME/:
#   <set>.jsonl          the transcripts
#   <set>.json           the score: score.py wer, the scorecard's normalization and WER (English and Russian).
#                        A set where the speaker says nothing has no words to score: its file says so.
#   <set>.summary.json   speed and memory
# NAME defaults to "ultra", or to the name of the weights file's folder.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(uname)" = Linux ]; then export TRAIN_THREADS="${TRAIN_THREADS:-$(nproc)}"; fi
export PATH="$HOME/.local/bin:$PATH"      # uv, for the scoring; a shell opened before setup.sh lacks it
source "$here/../env.sh"
weights="" name="" device=cuda limit=0 dry=0 sets=() crowd=()
extend=0 same=""
conditions="far1_5 cross5 babble4_10 babble4_5 babble4_0 babble8_5 only_far1 only_babble4 after15 after10 before15"
while [ $# -gt 0 ]; do
  case "$1" in
    --weights) weights="$2"; shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --device) device="$2"; shift 2 ;;
    --limit) limit="$2"; shift 2 ;;
    --dry-run) dry=1; shift ;;
    --extend-vocab) extend=1; shift ;;
    --part1)
      boards="$HOME/.openramble/voice/boards"
      sets+=("$SCORECARD_INPUTS:fleurs" "$SCORECARD_INPUTS:fleurs_full")
      for set in ruls golos_farfield golos_crowd sova_devices; do sets+=("$boards/ru/inputs.json:$set"); done
      for set in pink10 pink5 pink0 voice10 voice5 echo quiet30 quiet30up; do sets+=("$boards/noise/inputs.json:$set"); done
      shift ;;
    --crowd)
      for set in $conditions; do
        sets+=("$HOME/.openramble/voice/boards/crowd/inputs.json:$set"); crowd+=("crowd:$set")
      done
      shift ;;
    --crowd-gate)
      for set in $conditions; do
        sets+=("gate_$set=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:$set"); crowd+=("crowd:gate_$set")
      done
      shift ;;
    --svq-gate)
      for language in en ru; do for condition in clean background_speech media_noise traffic_noise; do
        sets+=("$HOME/.openramble/voice/boards/svq/inputs.json:${language}_${condition}_gate")
      done; done
      shift ;;
    --same)
      same="$TRAIN_ROOT/out/step4/asr-bench-roundtrip-f32.jsonl"
      if [ $# -gt 1 ] && [ -f "$2" ]; then same="$2"; shift; fi
      [ -f "$same" ] || { echo "--same: $same is missing (server/send_sets.py sends it from the Mac)" >&2; exit 2; }
      shift ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) sets+=("$1"); shift ;;
  esac
done
if [ -n "$same" ] && [[ " ${sets[*]-} " != *":fleurs "* ]]; then sets+=("$SCORECARD_INPUTS:fleurs"); fi
[ ${#sets[@]} -gt 0 ] || { echo "no set given" >&2; exit 2; }
[ -n "$name" ] || name="$([ -n "$weights" ] && basename "$(dirname "$weights")" || echo ultra)"
out="$TRAIN_ROOT/server/eval/$name"

options=(--out-dir "$out" --device "$device" --limit "$limit")
[ -n "$weights" ] && options+=(--weights "$weights")
[ "$dry" = 1 ] && options+=(--dry-run)
if [ "$extend" = 1 ]; then
  "$TRAIN_PY" "$here/../trials/recognize_ext.py" "${options[@]}" "${sets[@]}"
else
"$TRAIN_PY" "$here/recognize.py" "${options[@]}" "${sets[@]}"
fi
[ "$dry" = 1 ] && exit 0

# score.py reads a set's clips from SCORECARD_INPUTS under the set's name: recognize.py wrote that file.
for spec in "${sets[@]}"; do
  if [ -e "$spec" ]; then label="$(basename "${spec%.*}")"
  elif [[ "$spec" =~ ^[A-Za-z0-9_.-]+= ]]; then label="${spec%%=*}"
  else label="${spec##*:}"; fi
  # English and Russian clips that all have an empty reference: the speaker says nothing (the crowd test's
  # only_* conditions). There are no words to count errors against, and trials/measure.py counts what was written.
  if "$TRAIN_PY" -c 'import json, sys
clips = [c for c in json.load(open(sys.argv[1]))[sys.argv[2]] if c.get("language") in ("en", "ru")]
sys.exit(0 if clips and not any((c.get("reference") or "").strip() for c in clips) else 1)' "$out/$label.clips.json" "$label"; then
    printf '{"%s": {"en": null, "ru": null, "note": "every reference is empty: no word errors to count"}}\n' "$name" > "$out/$label.json"
    echo "$label  no reference words: not scored for word errors"
    continue
  fi
  (cd "$here/.." && SCORECARD_INPUTS="$out/$label.clips.json" uv run --quiet --with jiwer==4.0.0 python score.py wer \
    "$name=$out/$label.jsonl" --suite "$label" --out "$out/$label.json" | sed "s/^/$label  /")
done
if [ ${#crowd[@]} -gt 0 ]; then
  (cd "$here/.." && uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$out" "${crowd[@]}")
fi
echo "scores: $out/*.json"
if [ -n "$same" ]; then
  # EVAL.md, stage 1: the card writes the same text as our engine on at least 198 of the 200 frozen clips
  (cd "$here/.." && uv run --quiet --with jiwer==4.0.0 python score.py same "card=$out/fleurs.jsonl" "engine=$same" \
    --suite fleurs --show 5 --out "$out/same.json")
  "$TRAIN_PY" -c 'import json, sys
result = json.load(open(sys.argv[1]))
same, exact, compared = result["normalized_identical"], result["exact_identical"], result["compared"]
print(f"the same words on {same} of {compared} clips (it passes at 198 of 200); the same text, character for character, on {exact}")
sys.exit(0 if compared == 200 and same >= 198 else 4)' "$out/same.json"
fi
