#!/usr/bin/env bash
# On the rented machine, from memory: starts the teacher, asks it for the texts, stops it.   run.sh WEIGHTS|small ENV PLACE...
# With "small" the small teachers of small.json write the texts, in a program that serves nobody.
# PLACE is where the shared disk belongs, by every name the teacher's environment knows it under. It is mounted for reading only.
# Leaves with a number that says which step failed. Everything it writes lies beside it in memory, the server's log too.
set -uo pipefail
D=$(cd "$(dirname "$0")" && pwd); W=$1; V=$2; first=$3; P=${PORT:-8000}; mkdir -p "$D/tmp"
for place in "${@:3}"; do
  sudo mkdir -p "$place"
  mountpoint -q "$place" || if [ "$place" = "$first" ]; then sudo mount -t virtiofs -o ro shared "$place"; else sudo mount --bind "$first" "$place"; fi || exit 11
  case ",$(findmnt -nro FS-OPTIONS "$place")," in *,ro,*) ;; *) exit 11 ;; esac      # caches, logs, anything: nothing of ours may land there
done
export TMPDIR=$D/tmp PYTHONDONTWRITEBYTECODE=1 HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1 HF_MODULES_CACHE=$D/tmp/modules
if [ "$W" = small ]; then
  [ -x "$V/bin/python" ] || exit 13
  "$V/bin/python" "$D/small.py" "$D" 2> "$D/server.log"; exit
fi
[ -s "$W/config.json" ] || exit 12
[ -x "$V/bin/vllm" ] || exit 13
export VLLM_NO_USAGE_STATS=1 DO_NOT_TRACK=1       # nothing is reported to anyone
N=$(echo "$V"/lib/python3*/site-packages/nvidia/cu13); [ -d "$N" ] || N=/usr/local/cuda       # the compiler that fits this environment
export CUDA_HOME=$N PATH=$N/bin:$V/bin:$PATH VLLM_PLUGINS=nemo_speechlm VLLM_USE_V2_MODEL_RUNNER=0 VLLM_USE_FLASHINFER_SAMPLER=0
K=$HOME/kernels; export FLASHINFER_WORKSPACE_BASE=$K VLLM_CACHE_ROOT=$K/vllm TORCHINDUCTOR_CACHE_DIR=$K/inductor TRITON_CACHE_DIR=$K/triton     # built once, kept on the machine's own disk
# An L40S has no kernels for --use-replayssm and --mamba-backend flashinfer, which the model's card recommends.
"$V/bin/vllm" serve "$W" --served-model-name teacher --host 127.0.0.1 --port "$P" --trust-remote-code --dtype bfloat16 --kv-cache-dtype auto \
  --gpu-memory-utilization 0.9 --max-model-len 8192 --max-num-batched-tokens 4096 --max-num-seqs 16 --enable-chunked-prefill \
  --no-enable-prefix-caching --mamba-cache-mode none --mm-processor-cache-gb 0 --no-async-scheduling \
  --limit-mm-per-prompt '{"audio":{"count":1,"length":480000}}' --reasoning-parser nemotron_v3 > "$D/server.log" 2>&1 < /dev/null &
S=$!
trap 'kill $S 2> /dev/null; wait $S 2> /dev/null' EXIT
for _ in $(seq 180); do
  curl -sf "http://127.0.0.1:$P/health" > /dev/null && break
  kill -0 $S 2> /dev/null || exit 14      # the server fell over
  sleep 5
done
curl -sf "http://127.0.0.1:$P/health" > /dev/null || exit 15
python3 "$D/ask.py" "$D" "$W" "http://127.0.0.1:$P/v1/chat/completions" || exit 16
