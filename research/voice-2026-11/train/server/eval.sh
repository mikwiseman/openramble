#!/bin/bash
# Ultra, or trained weights, on test sets: PyTorch on the card, scored by score.py, one JSON per set.
#
#   bash server/eval.sh [--weights FILE] [--name NAME] [--device cuda] [--limit N] [--dry-run] SET...
#   bash server/eval.sh --part1        every set of money part 1 (see README.md), with Ultra
#   bash server/eval.sh --extend-vocab --weights FILE SET...   weights trained with train.py --extend-vocab
#                                      (T3): Ultra extended first, by trials/recognize_ext.py
#
# A SET is FILE (a JSON list or JSON lines of clips with id, language, path or audio, and
# reference or text) or FILE:KEY (the list under KEY of a scorecard-style file, such as
# ~/.openramble/voice/boards/ru/inputs.json:ruls). recognize.py loads the model once for all
# of them. Per set, in $TRAIN_ROOT/server/eval/NAME/:
#   <set>.jsonl          the transcripts
#   <set>.json           the score: score.py wer, the scorecard's normalization and WER (English and Russian)
#   <set>.summary.json   speed and memory
# NAME defaults to "ultra", or to the name of the weights file's folder.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(uname)" = Linux ]; then export TRAIN_THREADS="${TRAIN_THREADS:-$(nproc)}"; fi
export PATH="$HOME/.local/bin:$PATH"      # uv, for the scoring; a shell opened before setup.sh lacks it
source "$here/../env.sh"
weights="" name="" device=cuda limit=0 dry=0 sets=()
extend=0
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
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) sets+=("$1"); shift ;;
  esac
done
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
  if [ -e "$spec" ]; then label="$(basename "${spec%.*}")"; else label="${spec##*:}"; fi
  (cd "$here/.." && SCORECARD_INPUTS="$out/$label.clips.json" uv run --quiet --with jiwer==4.0.0 python score.py wer \
    "$name=$out/$label.jsonl" --suite "$label" --out "$out/$label.json" | sed "s/^/$label  /")
done
echo "scores: $out/*.json"
