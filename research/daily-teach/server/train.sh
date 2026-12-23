#!/usr/bin/env bash
# On the rented machine, from memory, after the teacher: the lessons of one person become three trainings and their texts.   train.sh ENV SCRIPTS SETTINGS
# ENV: the training's Python environment. SCRIPTS: the folder of the training code (voice_addon.py, harm.jsonl). SETTINGS: its env.sh. All three lie on the
# shared disk, which run.sh mounted for reading only. The lessons lie beside this script in train/, and what comes out in train/out. Leaves with the number of the failed step.
set -uo pipefail
D=$(cd "$(dirname "$0")" && pwd); V=$1; S=$2
[ -x "$V/bin/python" ] || exit 13
[ -s "$S/voice_addon.py" ] && [ -s "$3" ] || exit 17
. "$3"
export TMPDIR=$D/tmp XDG_CACHE_HOME=$D/tmp NUMBA_CACHE_DIR=$D/tmp MPLCONFIGDIR=$D/tmp HF_MODULES_CACHE=$D/tmp/modules PYTHONDONTWRITEBYTECODE=1 HF_HUB_DISABLE_TELEMETRY=1
export OMP_NUM_THREADS=1 PYTHONPATH="${PYTHONPATH:-}:/mnt/v5data/code/crowded-rooms-train"
rm -rf "$D/train/out"; mkdir -p "$D/tmp" "$D/train/out"; cd "$D" || exit 17
"$V/bin/python" "$D/learn.py" "$D/train" "$S" 2> "$D/train.log" | tail -n 1      # the training code prints much; only our last line leaves
exit "${PIPESTATUS[0]}"
