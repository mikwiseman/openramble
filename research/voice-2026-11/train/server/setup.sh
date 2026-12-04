#!/bin/bash
# Set up a rented Ubuntu machine with one NVIDIA card for training Parakeet Ultra.
#
#   bash setup.sh            the pilot's environment, Ultra and v3, and the TDT loss checked on the card
#   bash setup.sh --labels   also what labelling needs: transcribe-cli built for CUDA, the GGUF teachers
#                            (GigaAM-v3 twice, Whisper turbo and Qwen3-ASR at F16, the Hebrew Parakeet),
#                            TheStage's Whisper converted to an F16 GGUF, and ivrit.ai's Whisper with
#                            faster-whisper in an environment of its own
#
# Safe to run twice: every step looks at what is already there. Everything lands where the
# pilot's env.sh looks on the Mac, so nothing needs configuring afterwards:
#   ~/Documents/Code/openramble       this repository, branch $OPENRAMBLE_BRANCH (default claude/voice-2026-11)
#   ~/Documents/Code/transcribe.cpp   the fork, at the commit the pilot used
#   ~/.openramble/voice/train         $TRAIN_ROOT: the environment, Ultra and v3, outputs, server/setup.json
# Both repositories and every model are public: no key, token or password is needed. An
# HF_TOKEN in the environment, if set, is used by huggingface_hub (faster downloads).
set -euo pipefail

OPENRAMBLE_URL=https://github.com/mikwiseman/openramble.git
OPENRAMBLE_BRANCH="${OPENRAMBLE_BRANCH:-claude/voice-2026-11}"
TCPP_URL=https://github.com/mikwiseman/transcribe.cpp.git
TCPP_COMMIT=53f327e463bafaefb2c766cb860897f8277d956c        # branch parakeet-longform-quiet-speech, the pilot's checkout
LOCK_SHA256=55f807183992d47f116e317273090a2359b3dad6a0f2556ad4489c821755d706   # the pilot's uv.lock (scripts/envs/parakeet)
UV_VERSION=0.7.21                                            # the uv the pilot used
CODE="$HOME/Documents/Code"
labels=0
[ "${1:-}" = "--labels" ] && labels=1
started=$(date +%s)
step() { printf '\n== %s  (%d s)\n' "$*" "$(( $(date +%s) - started ))"; }

step "the machine"
command -v nvidia-smi >/dev/null || { echo "no nvidia-smi: this machine has no NVIDIA driver"; exit 1; }
nvidia-smi --query-gpu=name,driver_version,memory.total,compute_cap --format=csv,noheader
echo "$(nproc) cores, $(free -g | awk '/^Mem:/ {print $2}') GB of memory"
free_gb=$(df -Pk "$HOME" | awk 'NR == 2 {print int($4 / 1048576)}')
echo "$free_gb GB free under $HOME"
[ "$free_gb" -ge 50 ] || { echo "need 50 GB free under $HOME (environment, models, test sets, one checkpoint)"; exit 1; }

step "system packages"
packages=()
command -v git >/dev/null || packages+=(git)
command -v curl >/dev/null || packages+=(curl)
if [ "$labels" = 1 ]; then
  command -v cmake >/dev/null || packages+=(cmake)
  command -v g++ >/dev/null || packages+=(build-essential)
fi
if [ ${#packages[@]} -gt 0 ]; then
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${packages[@]}"
fi

step "uv $UV_VERSION"
export PATH="$HOME/.local/bin:$PATH"
if ! command -v uv >/dev/null; then
  curl -LsSf "https://astral.sh/uv/$UV_VERSION/install.sh" | sh
fi
uv --version

step "this repository, $OPENRAMBLE_BRANCH"
mkdir -p "$CODE"
repo="$CODE/openramble"
if [ ! -d "$repo/.git" ]; then
  git clone --depth 1 --branch "$OPENRAMBLE_BRANCH" "$OPENRAMBLE_URL" "$repo" \
    || { echo "could not clone $OPENRAMBLE_BRANCH: push the branch from the Mac first"; exit 1; }
elif [ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ]; then
  git -C "$repo" fetch --depth 1 origin "$OPENRAMBLE_BRANCH"
  git -C "$repo" reset -q --hard FETCH_HEAD
else
  echo "the checkout has local changes (results the scripts wrote); leaving it as it is"
fi
git -C "$repo" log -1 --format='%h %s'

step "the transcribe.cpp fork at ${TCPP_COMMIT:0:8}"
fork="$CODE/transcribe.cpp"
if [ "$(git -C "$fork" rev-parse -q --verify HEAD 2>/dev/null || true)" != "$TCPP_COMMIT" ]; then
  [ -d "$fork/.git" ] || { git init -q "$fork"; git -C "$fork" remote add origin "$TCPP_URL"; }
  git -C "$fork" fetch --depth 1 origin "$TCPP_COMMIT"
  git -C "$fork" checkout -q --detach FETCH_HEAD
fi
git -C "$fork" log -1 --format='%h %s'

# The pilot's paths, with every core of this machine instead of the Mac's six.
export TRAIN_THREADS="${TRAIN_THREADS:-$(nproc)}"
export TCPP_FORK="$fork"
source "$repo/research/voice-2026-11/train/env.sh"
out="$TRAIN_ROOT/server"
mkdir -p "$out"

step "the Python environment from the pilot's lock"
mkdir -p "$TRAIN_ROOT/env"
cp "$fork/scripts/envs/parakeet/pyproject.toml" "$fork/scripts/envs/parakeet/uv.lock" "$TRAIN_ROOT/env/"
echo "$LOCK_SHA256  $TRAIN_ROOT/env/uv.lock" | sha256sum -c --quiet - \
  || { echo "the fork's uv.lock is not the pilot's"; exit 1; }
(cd "$TRAIN_ROOT/env" && uv sync --frozen --python 3.12)
"$TRAIN_PY" - <<'PY'
import torch
assert torch.cuda.is_available(), (f"torch {torch.__version__} sees no CUDA device: the driver may be older than "
                                   f"CUDA {torch.version.cuda} needs")
print(f"torch {torch.__version__}, CUDA {torch.version.cuda}, {torch.cuda.get_device_name(0)}, "
      f"bfloat16 {'yes' if torch.cuda.is_bf16_supported() else 'no'}")
PY

step "Ultra and v3 (fetch.py)"
(cd "$TRAIN_CODE" && HF_XET_HIGH_PERFORMANCE=1 "$TRAIN_PY" fetch.py)

step "the TDT loss on the card (check_tdt_loss.py)"
# NeMo's own loss, the second reference, compiles through numba, which looks for CUDA's NVVM here.
[ -d /usr/local/cuda ] && export CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
loss_status=0
(cd "$TRAIN_CODE" && "$TRAIN_PY" check_tdt_loss.py) 2>&1 | tee "$out/check_tdt_loss.log" || loss_status=${PIPESTATUS[0]}

if [ "$labels" = 1 ]; then
  step "transcribe-cli for CUDA"
  nvcc="$(command -v nvcc || true)"
  [ -n "$nvcc" ] || nvcc="$(ls /usr/local/cuda/bin/nvcc 2>/dev/null || true)"
  [ -n "$nvcc" ] || { echo "no nvcc: pick a machine image with the CUDA toolkit, or install NVIDIA's cuda-toolkit"; exit 1; }
  arch="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | head -n 1 | tr -d .)"
  if [ ! -x "$TCPP_BUILD/bin/transcribe-cli" ]; then
    cmake -S "$fork" -B "$TCPP_BUILD" -DCMAKE_BUILD_TYPE=Release -DTRANSCRIBE_BUILD_TOOLS=ON -DTRANSCRIBE_BUILD_TESTS=OFF \
      -DTRANSCRIBE_CUDA=ON -DCMAKE_CUDA_COMPILER="$nvcc" -DCMAKE_CUDA_ARCHITECTURES="$arch"
    cmake --build "$TCPP_BUILD" --target transcribe-cli transcribe-quantize -j "$(nproc)"
  fi
  "$TCPP_BUILD/bin/transcribe-cli" --list-devices

  # English and Russian run through transcribe-cli, so they need no environment of their own: the
  # pilot's Python downloads them, and converts TheStage's Whisper with the fork's convert-whisper.py.
  step "the teachers (label/teachers.py fetch --whisper)"
  (cd "$TRAIN_CODE/label" && HF_XET_HIGH_PERFORMANCE=1 "$TRAIN_PY" teachers.py fetch --whisper)

  step "faster-whisper in \$TRAIN_ROOT/whisper-env"
  [ -x "$TRAIN_ROOT/whisper-env/bin/python" ] || uv venv --python 3.12 "$TRAIN_ROOT/whisper-env"
  # cuBLAS and cuDNN as the training environment has them; label_he.py puts them on LD_LIBRARY_PATH.
  # av 14.2.0, not the Mac's 14.4.0: 14.4.0 has no wheel for Linux, and its source build needs ffmpeg 7.
  # Any av below 15 still has the argument faster-whisper passes (PyAV 19 removed it).
  uv pip install --python "$TRAIN_ROOT/whisper-env/bin/python" faster-whisper==1.2.1 ctranslate2==4.9.1 av==14.2.0 \
    rapidfuzz==3.14.5 soundfile==0.13.1 scipy numpy nvidia-cublas-cu12==12.9.1.4 nvidia-cudnn-cu12==9.17.1.4
fi

step "summary"
"$TRAIN_PY" - "$out/setup.json" "$loss_status" "$labels" "$repo" "$fork" <<'PY'
import json, subprocess, sys
import torch
path, loss_status, labels, repo, fork = sys.argv[1], int(sys.argv[2]), sys.argv[3] == "1", sys.argv[4], sys.argv[5]
git = lambda folder: subprocess.run(["git", "-C", folder, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
gpu = subprocess.run(["nvidia-smi", "--query-gpu=name,driver_version,memory.total,compute_cap", "--format=csv,noheader"],
                     capture_output=True, text=True).stdout.strip()
summary = {"gpu": gpu, "torch": torch.__version__, "cuda": torch.version.cuda, "openramble": git(repo),
           "transcribe.cpp": git(fork), "check_tdt_loss_exit": loss_status, "labels": labels}
open(path, "w").write(json.dumps(summary, indent=1) + "\n")
print(json.dumps(summary, indent=1))
PY
echo "set up in $(( $(date +%s) - started )) s"
if [ "$loss_status" != 0 ]; then
  echo "check_tdt_loss.py failed: read $out/check_tdt_loss.log. If it stopped at \"against NeMo's numba CUDA"
  echo "loss\", only NeMo's own loss is missing (no numba-cuda in the lock); tdt_loss.py, which training uses,"
  echo "was already compared with NeMo's reference above it. Anything earlier is a real failure."
  exit 3
fi
