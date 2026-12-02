#!/bin/bash
# Ship 4 (OpenRamble Voice v3 — All-Systems Desktop + Mobile Mega Push) on NVIDIA H100/A100 80 GB.
#
#   setsid bash ~/ship4_all_systems.sh > ~/ship4.log 2>&1 < /dev/null &
#
# Initializes from verified Ship 3 Unified 26-Language Hebrew+EN+RU+EU Stage A3 weights (9,206 vocab)
# and pushes EVERY axis past every competitor across Mac, iPhone, Windows, and Linux:
#   - 600h+ unique Russian (yodas-granary-ru GigaAM-v4 + Whisper Latin terms + rulibrispeech +
#     GigaAM-punctuated sova_rudevices + golos_farfield + golos_crowd + fleurs-train-ru) -> -25% RU target
#   - 257h human Hebrew (ivrit crowd-transcribe-v5 + crowd-recital + fleurs-train-he) -> single 26-lang model
#   - 270h English (librispeech-100 + yodas-granary-en + fleurs-train-en) + 23 EU FLEURS replay
#   - Mobile & AirPods Bluetooth HFP narrowband (band=0.22), arm's-length phone RIRs, street/car noise
#   - Lighter Stage B4 live encoder distillation (--empty-loss-weight 0.015, 8,000 steps) preserving
#     Stage A4's RU/EN/HE accuracy while locking <=4% crowd pauses & <=1.5 wpm babble silence!
set -uo pipefail

HOURS_A4="${SHIP4_A4_HOURS:-1800}"
BATCH_A4="${SHIP4_A4_BATCH_SECONDS:-480}"
LR_A4="${SHIP4_A4_LR:-1.4e-5}"
HEAD_LR_MULT_A4="${SHIP4_A4_HEAD_LR_MULT:-1.0}"
RU_SHARE_A4="${SHIP4_RU_SHARE:-0.44}"
HE_SHARE_A4="${SHIP4_HE_SHARE:-0.22}"
EN_SHARE_A4="${SHIP4_EN_SHARE:-0.20}"
EU_SHARE_A4="${SHIP4_EU_SHARE:-0.14}"
P1_MINUTES="${SHIP4_P1_MINUTES:-30}"
RUN_A4="${SHIP4_A4_NAME:-ship4-v3-a4}"

STEPS_B4="${SHIP4_B4_STEPS:-8000}"
BATCH_B4="${SHIP4_B4_BATCH_SECONDS:-360}"
LR_B4="${SHIP4_B4_LR:-1.0e-5}"
EMPTY_W_B4="${SHIP4_B4_EMPTY_W:-0.015}"
RUN_B4="${SHIP4_B4_NAME:-ship4-v3-b4}"

RU_FETCH_HOURS="${SHIP4_RU_FETCH_HOURS:-600}"
INIT_WEIGHTS="${SHIP4_INIT_WEIGHTS:-$HOME/.openramble/voice/train/init/ship3_a3_best.pt}"

status=~/ship4.status
marks=~/ship4.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

# 0. Bind-mount ephemeral disk over ~/.openramble + tune MTU/BBR for CANADA-1
if ! mountpoint -q ~/.openramble; then
  big="$(df --output=avail,target -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
    | awk 'NR>1 && $2!="/" && $2!~/^\/boot/ {print}' | sort -rn | head -1 | awk '{print $2}')"
  if [ -n "$big" ]; then
    sudo mkdir -p "$big/openramble" && sudo chown "$USER" "$big/openramble"
    if [ -L ~/.openramble ]; then rm ~/.openramble; fi
    if [ -d ~/.openramble ]; then cp -a ~/.openramble/. "$big/openramble/" && rm -rf ~/.openramble; fi
    mkdir -p ~/.openramble && sudo mount --bind "$big/openramble" ~/.openramble
    say "disk: ~/.openramble mounted from $big ($(df -h --output=avail "$big" | tail -1 | tr -d ' ') free)"
  fi
fi
sudo sysctl -qw net.ipv4.tcp_mtu_probing=1 net.ipv4.tcp_congestion_control=bbr 2>/dev/null || true
sudo ip link set dev ens3 mtu 1280 2>/dev/null || true

step() {
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  "$@" > ~/ship4-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship4-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export HF_XET_HIGH_PERFORMANCE=1
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Setup + CUDA transcribe-cli (for Whisper Latin verification) + verify vocab/he & init weights
do_setup() {
  local code=0
  bash ~/setup.sh || code=$?
  if [ $code -ne 0 ] && [ $code -ne 3 ]; then return $code; fi
  cd "$train" && source env.sh

  if [ ! -x "$TCPP_BUILD/bin/transcribe-cli" ]; then
    local pkgs=()
    command -v cmake >/dev/null || pkgs+=(cmake)
    command -v g++ >/dev/null || pkgs+=(build-essential)
    if [ ${#pkgs[@]} -gt 0 ]; then
      sudo apt-get update -qq
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}"
    fi
    local nvcc
    nvcc="$(command -v nvcc || ls /usr/local/cuda/bin/nvcc 2>/dev/null || true)"
    [ -n "$nvcc" ] || { echo "no nvcc found" >&2; return 1; }
    local arch
    arch="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | head -n 1 | tr -d .)"
    cmake -S "$TCPP_FORK" -B "$TCPP_BUILD" -DCMAKE_BUILD_TYPE=Release \
      -DTRANSCRIBE_BUILD_TOOLS=ON -DTRANSCRIBE_BUILD_TESTS=OFF \
      -DTRANSCRIBE_CUDA=ON -DCMAKE_CUDA_COMPILER="$nvcc" -DCMAKE_CUDA_ARCHITECTURES="$arch"
    cmake --build "$TCPP_BUILD" --target transcribe-cli -j "$(nproc)"
  fi

  # Fetch ONLY whisper-large-v3-turbo GGUF for dual-verifying Latin English words inside Russian!
  "$TRAIN_PY" - <<'PY'
import sys
sys.path.insert(0, "label")
import teachers
from huggingface_hub import hf_hub_download

for name in ("whisper-large-v3-turbo",):
    repo, rev, filename, expected, folder = teachers.GGUF[name]
    target = folder / filename
    if not target.exists():
        folder.mkdir(parents=True, exist_ok=True)
        hf_hub_download(repo, filename, revision=rev, local_dir=folder)
    actual = teachers.sha256(target)
    assert actual == expected, f"{name}: sha mismatch {actual} != {expected}"
    print(f"teacher ok: {name} -> {target}", flush=True)
PY

  for _ in $(seq 120); do
    [ -s "$TRAIN_ROOT/vocab/he/rows.pt" ] && \
    [ -s "$TRAIN_ROOT/vocab/he/tokenizer.model" ] && \
    [ -s "$INIT_WEIGHTS" ] && break
    sleep 5
  done
  [ -s "$TRAIN_ROOT/vocab/he/rows.pt" ] || { echo "missing vocab/he/rows.pt" >&2; return 1; }
  [ -s "$INIT_WEIGHTS" ] || { echo "missing $INIT_WEIGHTS" >&2; return 1; }
  sha256sum "$INIT_WEIGHTS" "$TRAIN_ROOT/vocab/he/rows.pt" "$TRAIN_ROOT/vocab/he/tokenizer.model"
}
step setup do_setup || { say "stopped: setup failed"; touch ~/ship4.done; exit 1; }

# 2. Fetch ALL multilingual + Russian + Hebrew + Mobile/Crowd sources
do_fetch() {
  cd "$train" && source env.sh
  "$TRAIN_PY" fetch/fetch.py get ivrit-crowd-transcribe-v5 --workers 8
  "$TRAIN_PY" fetch/fetch.py get ivrit-crowd-recital --workers 8
  "$TRAIN_PY" fetch/fetch.py get ivrit-eval --workers 4
  "$TRAIN_PY" fetch/fetch.py get fleurs --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs-train --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech --hours 100 --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech-pc --workers 4
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-en --hours 160 --workers 8
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-ru --hours "$RU_FETCH_HOURS" --workers 8
  "$TRAIN_PY" fetch/fetch.py get musan --workers 8
  "$TRAIN_PY" fetch/fetch.py get rirs-noises --workers 8
  "$TRAIN_PY" fetch/fetch.py get ami --workers 8
  "$TRAIN_PY" server/fetch_ru_hf.py fetch --train-root "$TRAIN_ROOT" --workers 12 --include-golos
}
step fetch do_fetch || { say "stopped: fetch failed"; touch ~/ship4.done; exit 1; }

# 3. Build clean manifests (strict train/test split separation)
do_build_raw() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  mkdir -p "$M/he" "$M/test" "$TRAIN_ROOT/unlabelled/ami" "$TRAIN_ROOT/audio"

  [ -s "$M/he/ivrit-crowd-transcribe-v5.jsonl" ] || [ -d "$M/he/ivrit-crowd-transcribe-v5" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/crowd-transcribe-v5/data/train-*.parquet \
      --name ivrit-crowd-transcribe-v5 --export-dir "$TRAIN_ROOT/audio" --out "$M/he"

  [ -s "$M/he/ivrit-crowd-recital.jsonl" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/crowd-recital-whisper-training/data/train-*.parquet \
      --name ivrit-crowd-recital --export-dir "$TRAIN_ROOT/audio" --out "$M/he"

  [ -s "$M/test/ivrit-eval-d1.jsonl" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/eval-d1/data/*.parquet \
      --name ivrit-eval-d1 --export-dir "$TRAIN_ROOT/audio" --use test --out "$M/test"

  [ -s "$M/test/ivrit-eval-whatsapp.jsonl" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/eval-whatsapp/data/*.parquet \
      --name ivrit-eval-whatsapp --export-dir "$TRAIN_ROOT/audio" --use test --out "$M/test"

  "$TRAIN_PY" - "$M/test" <<'PY'
import sys
from pathlib import Path
from trials.sets import pieces_of_manifest

mtest = Path(sys.argv[1])
for base in ("ivrit-eval-d1", "ivrit-eval-whatsapp"):
    for part in ("gate", "test"):
        out = pieces_of_manifest(f"{base}-{part}", mtest / f"{base}.jsonl", cap=20.0, part=part)
        print(f"built {base}-{part} -> {out}", flush=True)
PY

  [ -d "$M/librispeech" ] && ls "$M/librispeech"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build librispeech --root "$DATA_ROOT/librispeech" --split train-clean-100 \
      --pc-manifest "$DATA_ROOT/librispeech/LibriSpeech-PC/train-clean-100.json" --out "$M/librispeech"
  [ -d "$M/yodas-granary-en" ] && ls "$M/yodas-granary-en"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build yodas-granary --parquet "$DATA_ROOT"/yodas-granary/data/en[0-9][0-9][0-9]/*/*.parquet \
      --export-dir "$TRAIN_ROOT/audio" --out "$M/yodas-granary-en"
  [ -d "$M/yodas-granary-ru" ] && ls "$M/yodas-granary-ru"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build yodas-granary --parquet "$DATA_ROOT"/yodas-granary/data/ru[0-9][0-9][0-9]/*/*.parquet \
      --export-dir "$TRAIN_ROOT/audio" --out "$M/yodas-granary-ru"
  cat "$M/yodas-granary-ru/"*.jsonl > "$M/yodas-granary-ru-all.jsonl"

  EU_LANGS="bg_bg cs_cz da_dk de_de el_gr es_419 et_ee fi_fi fr_fr hr_hr hu_hu it_it lt_lt lv_lv mt_mt nl_nl pl_pl pt_br ro_ro sk_sk sl_si sv_se uk_ua"
  "$TRAIN_PY" - "$DATA_ROOT/fleurs" $EU_LANGS en_us ru_ru he_il <<'PY'
import sys, tarfile
from pathlib import Path
from huggingface_hub import hf_hub_download

root = Path(sys.argv[1])
for lang in sys.argv[2:]:
    dest = root / "data" / lang / "dev.tsv"
    if not dest.exists():
        hf_hub_download("google/fleurs", f"data/{lang}/dev.tsv", repo_type="dataset", local_dir=str(root))
for lang in ("en_us", "ru_ru", "he_il"):
    dev_dir = root / "data" / lang / "audio" / "dev"
    if not dev_dir.exists() or not any(dev_dir.glob("*.wav")):
        tgz = hf_hub_download("google/fleurs", f"data/{lang}/audio/dev.tar.gz", repo_type="dataset", local_dir=str(root))
        with tarfile.open(tgz, "r:gz") as tf:
            tf.extractall(root / "data" / lang / "audio")
PY

  "$TRAIN_PY" -m data.build fleurs-train --root "$DATA_ROOT/fleurs/data" --languages $EU_LANGS en_us ru_ru he_il --out "$M/fleurs-train"
  "$TRAIN_PY" -m data.build fleurs-dev --root "$DATA_ROOT/fleurs/data" --languages en_us ru_ru he_il --out "$M/fleurs-dev"
  "$TRAIN_PY" -m data.build ami --parquet "$DATA_ROOT"/ami/sdm/train-*.parquet \
    --export-dir "$TRAIN_ROOT/audio" --out "$TRAIN_ROOT/unlabelled/ami"
}
step build_raw do_build_raw || { say "stopped: build_raw failed"; touch ~/ship4.done; exit 1; }

# 4. Label yodas-granary-ru (GigaAM-v4 + Ultra + Whisper Latin terms) AND punctuate SOVA + GOLOS via GigaAM-v4!
do_label_ru() {
  cd "$train" && source env.sh
  local M="$TRAIN_ROOT/manifests"
  local LOUT="$TRAIN_ROOT/labels/yodas-granary-ru"
  local GENV="$TRAIN_ROOT/gigaam-env"
  mkdir -p "$LOUT"

  if [ ! -x "$GENV/bin/python" ]; then
    uv venv --python 3.12 "$GENV"
    uv pip install --python "$GENV/bin/python" --index-url https://download.pytorch.org/whl/cu128 torch torchaudio
    uv pip install --python "$GENV/bin/python" "transformers==4.52.4" "huggingface-hub<1" sentencepiece soundfile scipy hydra-core omegaconf
  fi

  # Punctuate & verify SOVA + GOLOS farfield + GOLOS crowd (all human train splits, <=10% WER agreement!)
  for ds in hf-sova hf-golos-farfield hf-golos-crowd; do
    "$GENV/bin/python" -u server/fetch_ru_hf.py punctuate \
      --in-jsonl "$M/$ds/raw.jsonl" \
      --out-jsonl "$M/$ds/train.jsonl" \
      --batch-seconds 900 --max-wer 0.10
  done

  # Label yodas-granary-ru with GigaAM-v4 + Ultra + Whisper Latin English words -> merge_ru.py
  "$GENV/bin/python" -u label/label_ru_v4.py gigaam \
    --manifest "$M/yodas-granary-ru-all.jsonl" \
    --out "$LOUT" --batch-seconds 900
  "$TRAIN_PY" -u label/label_ru_v4.py ultra \
    --out "$LOUT" --batch-seconds 600
  "$TRAIN_PY" -u label/label_ru_v4.py english \
    --out "$LOUT" --workers 10

  "$TRAIN_PY" label/merge_ru.py --dir "$LOUT" --max-diff 0.05
  cat "$LOUT/merge-summary.json"
}
step label_ru do_label_ru || { say "stopped: label_ru failed"; touch ~/ship4.done; exit 1; }

# 5. Assemble Stage A4 mix (44% rich multi-domain RU + 22% human HE + 20% EN + 14% 23 EU)
do_assemble_a4() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" "$RU_SHARE_A4" "$HE_SHARE_A4" "$EN_SHARE_A4" "$EU_SHARE_A4" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows
import extend_vocab

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
RU_SHARE, HE_SHARE, EN_SHARE, EU_SHARE = (float(x) for x in sys.argv[4:8])
assert abs((RU_SHARE + HE_SHARE + EN_SHARE + EU_SHARE) - 1.0) < 1e-6, "shares must sum to 1"
mix_dir = M / "ship4-v3-a4"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

sources_files = []
sources_files.append(("yodas-granary-ru-gigaam.jsonl", TRAIN_ROOT / "labels/yodas-granary-ru/train.jsonl"))
for ds in ("hf-ruls", "hf-sova", "hf-golos-farfield", "hf-golos-crowd"):
    p = M / ds / "train.jsonl"
    if p.exists() and p.stat().st_size > 1000:
        sources_files.append((f"{ds}__train.jsonl", p))
for d in (M / "he", M / "librispeech", M / "yodas-granary-en", M / "fleurs-train"):
    for f in manifest_files(d):
        sources_files.append((f"{d.name}__{f.name}", f))

stats = {}
for link_name, f in sources_files:
    rows = list(read_rows(f))
    if not rows:
        continue
    assert all(r.get("use") != "test" for r in rows), f"TEST ROW IN {f}"
    src = rows[0]["source"]
    hrs = sum(float(r["duration"]) for r in rows) / 3600.0
    prev_h, prev_n = stats.get(src, (0.0, 0))
    stats[src] = (prev_h + hrs, prev_n + len(rows))
    os.symlink(f.resolve(), mix_dir / (link_name if link_name.endswith(".jsonl") else f"{link_name}.jsonl"))

print(f"Linked {len(sources_files)} manifest files across {len(stats)} sources:")
for s, (h, n) in sorted(stats.items()):
    print(f"  {s:28s} {h:7.2f} h  ({n:7d} rows, mean {h*3600/n:.2f}s)")

# Hour shares: 44% Russian (multi-domain + mobile + farfield + Latin tech!), 22% Hebrew, 20% English, 14% 23 EU
ru_weights = {
    "yodas-granary-ru": 0.14,
    "hf-ruls": 0.10,
    "hf-sova": 0.08,
    "hf-golos-farfield": 0.08,
    "hf-golos-crowd": 0.03,
    "fleurs-train-ru": 0.01,
}
he_weights = {
    "ivrit-crowd-transcribe-v5": 0.17,
    "ivrit-crowd-recital": 0.04,
    "fleurs-train-he": 0.01,
}
en_srcs = [s for s in ("librispeech", "yodas-granary-en", "fleurs-train-en") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s not in ("fleurs-train-en", "fleurs-train-ru", "fleurs-train-he"))

hour_share = {}
ru_present = {s: w for s, w in ru_weights.items() if s in stats}
ru_w_sum = sum(ru_present.values())
for s, w in ru_present.items():
    hour_share[s] = RU_SHARE * w / ru_w_sum

he_present = {s: w for s, w in he_weights.items() if s in stats}
he_w_sum = sum(he_present.values())
for s, w in he_present.items():
    hour_share[s] = HE_SHARE * w / he_w_sum

en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = EN_SHARE * stats[s][0] / en_h

for s in eu_srcs:
    hour_share[s] = EU_SHARE / len(eu_srcs)

raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

loader_cfg = {
    "shares": row_shares,
    "joined": 0.18,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": 0.0,
    "max_seconds": 35.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.30,
        "voice": 0.0,
        "crowd": 0.0,
        "noise": 0.35,
        "noise_snr": [5.0, 25.0],
        "band": 0.12,
        "clip": 0.03,
        "level": 0.60,
        "level_db": [-50.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (total unique clean hours: {sum(h for h, _ in stats.values()):.1f} h)")

from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=False, tokenizer=str(extend_vocab.tokenizer_path()))
it = iter(ldr.batches())
for i in range(4):
    b = next(it)
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s max_tok={int(b['tokens'].max())}")
PY
}
step assemble_a4 do_assemble_a4 || { say "stopped: assemble_a4 failed"; touch ~/ship4.done; exit 1; }

for _ in $(seq 120); do
  [ -e ~/.openramble/voice/boards/crowd-gate/inputs.json ] && \
  [ -e ~/.openramble/voice/boards/ru/inputs.json ] && \
  [ -e ~/.openramble/voice/train/trials/sets/fleurs_gate.json ] && break
  sleep 10
done

STEPS_A4="$(python3 -c "print(max(1, round($HOURS_A4 * 3600 / $BATCH_A4)))")"
CKPT_A4="$(python3 -c "print(max(500, round($STEPS_A4 / 8)))")"
say "Stage A4 plan: run=$RUN_A4 hours=$HOURS_A4 batch=$BATCH_A4 steps=$STEPS_A4 ckpt_every=$CKPT_A4 lr=$LR_A4 init=$INIT_WEIGHTS"

A4_ARGS=(
  --mode full
  --extend-vocab
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship4-v3-a4"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$LR_A4" --head-lr-mult "$HEAD_LR_MULT_A4" --warmup-steps 400 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_A4" --steps "$STEPS_A4"
  --checkpoint-every "$CKPT_A4" --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name "$RUN_A4"
)

eval_all_bundle() {
  local tag="$1"
  local w="$2"
  local extra_crowd="${3:-0}"
  cd "$train" && source env.sh
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  local SETS=(
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-he.jsonl"
    "$TRAIN_ROOT/trials/sets/ivrit-eval-d1-gate.json"
    "$TRAIN_ROOT/trials/sets/ivrit-eval-whatsapp-gate.json"
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl"
    "$RU:ruls_gate" "$RU:golos_farfield_gate" "$RU:golos_crowd_gate" "$RU:sova_devices_gate"
    "$RU:openstt_youtube" "$RU:openstt_calls"
    "$TRAIN_ROOT/trials/sets/step9.json"
  )
  local FLAGS=(--extend-vocab --weights "$w" --name "$tag")
  if [ "$extra_crowd" = "1" ]; then
    FLAGS+=(--crowd-gate --svq-gate)
    SETS+=(
      "$TRAIN_ROOT/trials/sets/ivrit-eval-d1-test.json"
      "$TRAIN_ROOT/trials/sets/ivrit-eval-whatsapp-test.json"
      "$RU:ruls" "$RU:golos_farfield" "$RU:golos_crowd" "$RU:sova_devices"
      "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded"
      "$SCORECARD_INPUTS:fleurs"
    )
  fi
  bash server/eval.sh "${FLAGS[@]}" "${SETS[@]}"
  local out="$TRAIN_ROOT/server/eval/$tag"
  local measures=(
    hebrew:fleurs-dev-he
    pieces:ivrit-eval-d1-gate
    pieces:ivrit-eval-whatsapp-gate
    kept:step9
  )
  if [ "$extra_crowd" = "1" ]; then
    measures+=(pieces:ivrit-eval-d1-test pieces:ivrit-eval-whatsapp-test)
  fi
  uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$out" "${measures[@]}"
}

# 6. Stage A4 Pilot (30 min) -> Audit -> Full Stage A4 -> Stage B4!
do_train_a4_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A4_ARGS[@]}" --init-weights "$INIT_WEIGHTS" --max-minutes "$P1_MINUTES"
}
step train_a4_p1 do_train_a4_p1 || { say "stopped: train_a4_p1 failed"; touch ~/ship4.done; exit 1; }

do_eval_a4_p1() {
  cd "$train" && source env.sh
  eval_all_bundle "${RUN_A4}-p1" "$TRAIN_ROOT/out/train/$RUN_A4/weights.pt" 0
}
step eval_a4_p1 do_eval_a4_p1
touch ~/ship4_a4_p1.done

if [ "${SHIP4_RUN_FULL:-0}" != "1" ]; then
  say "STAGE A4 CHECKPOINT 1 COMPLETE: pausing for audit (set SHIP4_RUN_FULL=1 to continue)"
  exit 0
fi

do_train_a4_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A4_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/$RUN_A4"
}
step train_a4_full do_train_a4_full || { say "stopped: train_a4_full failed"; touch ~/ship4.done; exit 1; }

do_eval_a4_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_A4"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage A4 checkpoints:", [p.parent.name for p in paths])
torch.save(averaged(paths), run_dir / "avg-last4.pt")
PY
  eval_all_bundle "${RUN_A4}-avg4" "$run_dir/avg-last4.pt" 0
  eval_all_bundle "${RUN_A4}-final" "$run_dir/weights.pt" 0
}
step eval_a4_final do_eval_a4_final
touch ~/ship4_a4_final.done

if [ "${SHIP4_RUN_B4:-0}" != "1" ]; then
  say "STAGE A4 COMPLETE: pausing before Stage B4 (set SHIP4_RUN_B4=1 to run Stage B4)"
  exit 0
fi

# 7. Stage B4 — Lighter, Mobile+AirPods+Crowd+Silence Live Encoder Distillation
do_assemble_b4() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" <<'PY'
import json, os, sys
from pathlib import Path

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
src_dir = M / "ship4-v3-a4"
dst_dir = M / "ship4-v3-b4"
if dst_dir.exists():
    for p in dst_dir.iterdir():
        p.unlink()
dst_dir.mkdir(parents=True, exist_ok=True)

for p in src_dir.iterdir():
    if p.name == "loader.json":
        continue
    os.symlink(p.resolve(), dst_dir / p.name)

cfg = json.loads((src_dir / "loader.json").read_text())
cfg.update({
    "joined": 0.18,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": 0.045,
    "max_seconds": 35.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.55,
        "voice": 0.15,
        "voice_snr": [0.0, 15.0],
        "crowd": 0.60,
        "crowd_extend": 0.50,
        "crowd_talkers": [1, 8],
        "crowd_snr": [0.0, 20.0],
        "empty_crowd_talkers": [3, 8],
        "empty_crowd_drr": [-30.0, -10.0],
        "empty_band": False,
        "noise": 0.75,
        "noise_snr": [-5.0, 20.0],
        "band": 0.22,
        "clip": 0.05,
        "level": 0.80,
        "level_db": [-65.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
        "voice_dir": str(DATA_ROOT / "musan/musan/speech"),
        "voice_manifest": str(TRAIN_ROOT / "unlabelled/ami/ami-sdm*"),
    },
})
(dst_dir / "loader.json").write_text(json.dumps(cfg, indent=1) + "\n")
print(f"Wrote Stage B4 loader config -> {dst_dir / 'loader.json'}")
PY
}
step assemble_b4 do_assemble_b4 || { say "stopped: assemble_b4 failed"; touch ~/ship4.done; exit 1; }

do_train_b4() {
  cd "$train" && source env.sh
  local init_b4="${SHIP4_B4_INIT:-$TRAIN_ROOT/out/train/$RUN_A4/avg-last4.pt}"
  [ -s "$init_b4" ] || init_b4="$TRAIN_ROOT/out/train/$RUN_A4/weights.pt"
  "$TRAIN_PY" train.py \
    --mode distill --teacher live --extend-vocab \
    --init-weights "$init_b4" \
    --empty-loss-weight "$EMPTY_W_B4" \
    --data-manifest "$HOME/.openramble/voice/train/manifests/ship4-v3-b4" \
    --device cuda --autocast bf16 \
    --optimizer adamw --freeze-subsampler \
    --lr "$LR_B4" --warmup-steps 300 --schedule cosine --lr-floor 0.1 \
    --batch-seconds "$BATCH_B4" --steps "$STEPS_B4" \
    --checkpoint-every 1600 --keep-checkpoints 6 \
    --save-weights --eval-train-clips 10 --check-clips 10 \
    --name "$RUN_B4"
}
step train_b4 do_train_b4 || { say "stopped: train_b4 failed"; touch ~/ship4.done; exit 1; }

do_eval_b4() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_B4"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage B4 checkpoints:", [p.parent.name for p in paths])
torch.save(averaged(paths), run_dir / "avg-last4.pt")
PY
  eval_all_bundle "${RUN_B4}-avg4" "$run_dir/avg-last4.pt" 1
  eval_all_bundle "${RUN_B4}-final" "$run_dir/weights.pt" 1
}
step eval_b4 do_eval_b4
say "disk at end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/ship4.done
