# Source this before any command in README.md:  source env.sh
# Everything the pilot creates lives under $TRAIN_ROOT, outside both repositories.
export TRAIN_ROOT="${TRAIN_ROOT:-$HOME/.openramble/voice/train}"
export TRAIN_CODE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
export OPENRAMBLE_REPO="$(cd "$TRAIN_CODE/../../.." && pwd)"
export TCPP_FORK="${TCPP_FORK:-$HOME/Documents/Code/transcribe.cpp}"
export TCPP_BUILD="$TRAIN_ROOT/tcpp-build"
export SCORECARD_INPUTS="${SCORECARD_INPUTS:-$HOME/.openramble/voice/scorecard-root/scorecard-inputs.json}"

# Downloads and caches stay inside the pilot folder.
export HF_HOME="$TRAIN_ROOT/hf"
export NEMO_CACHE_DIR="$TRAIN_ROOT/cache/nemo"
export NUMBA_CACHE_DIR="$TRAIN_ROOT/cache/numba"
export MPLCONFIGDIR="$TRAIN_ROOT/cache/mpl"
export HF_HUB_DISABLE_TELEMETRY=1
export WANDB_MODE=disabled
# Bytecode goes to the pilot folder, so neither repository gains a __pycache__.
export PYTHONPYCACHEPREFIX="$TRAIN_ROOT/cache/pycache"

# The owner works on this Mac: six threads, no more.
export TRAIN_THREADS="${TRAIN_THREADS:-6}"
export OMP_NUM_THREADS="$TRAIN_THREADS"
export MKL_NUM_THREADS="$TRAIN_THREADS"
export VECLIB_MAXIMUM_THREADS="$TRAIN_THREADS"
export NUMBA_NUM_THREADS="$TRAIN_THREADS"

# The Python of the pilot environment (a copy of the fork's scripts/envs/parakeet).
export TRAIN_PY="$TRAIN_ROOT/env/.venv/bin/python"
