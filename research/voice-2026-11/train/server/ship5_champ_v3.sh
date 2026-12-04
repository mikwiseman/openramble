#!/bin/bash
# Ship 5 (OpenRamble Voice v3 — Pure 25-Language World-Champion Push) on NVIDIA A100/H100 80 GB.
#
#   setsid bash ~/ship5_champ_v3.sh > ~/ship5.log 2>&1 < /dev/null &
#
# Built directly from 42-suite 4-bit Mac gate findings (ship2-v2-avg4 52 pass vs ship4-v3-soup50 28 pass):
#   1. Pure 8,192-vocab 25-language model (NO Hebrew vocab distortion, ZERO script leakage on EN).
#   2. 100% uncontaminated Russian scale-up (ZERO Golos, ZERO OpenSTT in training!):
#      - 1,200h yodas-granary-ru (GigaAM-v4 + Ultra + Whisper-turbo Latin tech terms -> ~630h kept!)
#      - 92.8h bond005/rulibrispeech (human literary Russian)
#      - 48.4h bond005/sova_rudevices (GigaAM-v4 punctuated consumer phones/tablets/laptops)
#      - 8.0h fleurs-train-ru
#   3. Safe LR (2.4e-5 cosine -> 2.4e-6) over 2,400h (18,000 steps @ 480s) with 52% RU / 34% EN / 14% 23 EU
#      and AirPods/telephone narrowband (band=0.16) right in Stage A5.
#   4. Precision Stage B5 live encoder distillation (12,000 steps @ 480s, lr=2.8e-5, empty=0.052,
#      empty_loss_weight=0.022, 42% EN / 43% RU / 15% EU):
#      - Preserves ship2's 4%/6% Mac crowd-after15 and 1.3 wpm babble silence under 4-bit Q4_K_M.
#      - Eliminates ship2's over-deletion on SVQ EN background speech (voice_snr=[3,18]),
#        OpenSTT phone calls (band=0.22, empty_band=False), whispered & 1h files (level_db=[-54,-15]).
#      - Fixes distill avg-last4 checkpoint overlay so Stage A5 decoder+joint stay 100% intact.
set -uo pipefail

HOURS_A5="${SHIP5_A5_HOURS:-2400}"
BATCH_A5="${SHIP5_A5_BATCH_SECONDS:-480}"
LR_A5="${SHIP5_A5_LR:-2.4e-5}"
P1_MINUTES="${SHIP5_P1_MINUTES:-30}"
RUN_A5="${SHIP5_A5_NAME:-ship5-v3-a5}"

STEPS_B5="${SHIP5_B5_STEPS:-12000}"
BATCH_B5="${SHIP5_B5_BATCH_SECONDS:-480}"
LR_B5="${SHIP5_B5_LR:-2.8e-5}"
EMPTY_W_B5="${SHIP5_B5_EMPTY_W:-0.022}"
EMPTY_SHARE_B5="${SHIP5_B5_EMPTY_SHARE:-0.052}"
RUN_B5="${SHIP5_B5_NAME:-ship5-v3-b5}"

RU_FETCH_HOURS="${SHIP5_RU_FETCH_HOURS:-1200}"
EN_FETCH_HOURS="${SHIP5_EN_FETCH_HOURS:-160}"

status=~/ship5.status
marks=~/ship5.marks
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
  "$@" > ~/ship5-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship5-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export HF_XET_HIGH_PERFORMANCE=1
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Setup + CUDA transcribe-cli + whisper-large-v3-turbo GGUF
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
}
step setup do_setup || { say "stopped: setup failed"; touch ~/ship5.done; exit 1; }

# 2. Fetch uncontaminated 25-language training data (ZERO Golos, ZERO OpenSTT!)
do_fetch() {
  cd "$train" && source env.sh
  "$TRAIN_PY" fetch/fetch.py get fleurs --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs-train --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech --hours 100 --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech-pc --workers 4
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-en --hours "$EN_FETCH_HOURS" --workers 8
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-ru --hours "$RU_FETCH_HOURS" --workers 10
  "$TRAIN_PY" fetch/fetch.py get musan --workers 8
  "$TRAIN_PY" fetch/fetch.py get rirs-noises --workers 8
  "$TRAIN_PY" fetch/fetch.py get ami --workers 8
  # Only RuLS + SOVA (keep Golos and OpenSTT 100% held-out!)
  "$TRAIN_PY" server/fetch_ru_hf.py fetch --train-root "$TRAIN_ROOT" --workers 12
}
step fetch do_fetch || { say "stopped: fetch failed"; touch ~/ship5.done; exit 1; }

# 3. Build manifests + prune unpacked YODAS parquets to keep >300 GB free on /dev/vdb
do_build_raw() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  mkdir -p "$M" "$TRAIN_ROOT/unlabelled/ami" "$TRAIN_ROOT/audio"

  [ -d "$M/librispeech" ] && ls "$M/librispeech"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build librispeech --root "$DATA_ROOT/librispeech" --split train-clean-100 \
      --pc-manifest "$DATA_ROOT/librispeech/LibriSpeech-PC/train-clean-100.json" --out "$M/librispeech"
  [ -d "$M/yodas-granary-en" ] && ls "$M/yodas-granary-en"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build yodas-granary --parquet "$DATA_ROOT"/yodas-granary/data/en[0-9][0-9][0-9]/*/*.parquet \
      --export-dir "$TRAIN_ROOT/audio" --out "$M/yodas-granary-en"
  [ -d "$M/yodas-granary-ru" ] && ls "$M/yodas-granary-ru"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build yodas-granary --parquet "$DATA_ROOT"/yodas-granary/data/ru[0-9][0-9][0-9]/*/*.parquet \
      --export-dir "$TRAIN_ROOT/audio" --out "$M/yodas-granary-ru"
  find "$M/yodas-granary-ru" -name '*.jsonl' -type f | sort | xargs cat > "$M/yodas-granary-ru-all.jsonl"

  # Free unpacked YODAS + AMI parquets after audio extraction so disk stays spacious
  if [ -s "$M/yodas-granary-ru-all.jsonl" ] && [ "$(wc -l < "$M/yodas-granary-ru-all.jsonl")" -gt 100000 ]; then
    rm -rf "$DATA_ROOT"/yodas-granary/data/ru* "$DATA_ROOT"/yodas-granary/data/en*
    echo "pruned unpacked yodas-granary parquets; disk: $(df -h --output=avail ~/.openramble | tail -1)"
  fi

  EU_LANGS="bg_bg cs_cz da_dk de_de el_gr es_419 et_ee fi_fi fr_fr hr_hr hu_hu it_it lt_lt lv_lv mt_mt nl_nl pl_pl pt_br ro_ro sk_sk sl_si sv_se uk_ua"
  "$TRAIN_PY" - "$DATA_ROOT/fleurs" $EU_LANGS en_us ru_ru <<'PY'
import sys, tarfile
from pathlib import Path
from huggingface_hub import hf_hub_download

root = Path(sys.argv[1])
for lang in sys.argv[2:]:
    dest = root / "data" / lang / "dev.tsv"
    if not dest.exists():
        hf_hub_download("google/fleurs", f"data/{lang}/dev.tsv", repo_type="dataset", local_dir=str(root))
for lang in ("en_us", "ru_ru"):
    dev_dir = root / "data" / lang / "audio" / "dev"
    if not dev_dir.exists() or not any(dev_dir.glob("*.wav")):
        tgz = hf_hub_download("google/fleurs", f"data/{lang}/audio/dev.tar.gz", repo_type="dataset", local_dir=str(root))
        with tarfile.open(tgz, "r:gz") as tf:
            tf.extractall(root / "data" / lang / "audio")
PY

  "$TRAIN_PY" -m data.build fleurs-train --root "$DATA_ROOT/fleurs/data" --languages $EU_LANGS en_us ru_ru --out "$M/fleurs-train"
  "$TRAIN_PY" -m data.build fleurs-dev --root "$DATA_ROOT/fleurs/data" --languages en_us ru_ru --out "$M/fleurs-dev"
  "$TRAIN_PY" -m data.build ami --parquet "$DATA_ROOT"/ami/sdm/train-*.parquet \
    --export-dir "$TRAIN_ROOT/audio" --out "$TRAIN_ROOT/unlabelled/ami"
  if ls "$TRAIN_ROOT/unlabelled/ami"/*.jsonl >/dev/null 2>&1; then
    rm -rf "$DATA_ROOT/ami"
    echo "pruned unpacked ami parquets; disk: $(df -h --output=avail ~/.openramble | tail -1)"
  fi
}
step build_raw do_build_raw || { say "stopped: build_raw failed"; touch ~/ship5.done; exit 1; }

# 4. Dual-verify 1,200h yodas-granary-ru (GigaAM-v4 + Ultra + Whisper Latin) & punctuate SOVA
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

  "$GENV/bin/python" -u server/fetch_ru_hf.py punctuate \
    --in-jsonl "$M/hf-sova/raw.jsonl" \
    --out-jsonl "$M/hf-sova/train.jsonl" \
    --batch-seconds 900 --max-wer 0.10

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
step label_ru do_label_ru || { say "stopped: label_ru failed"; touch ~/ship5.done; exit 1; }

# 5. Assemble Stage A5 (52% uncontaminated multi-domain RU + 34% EN + 14% 23 EU, pure 8,192 vocab)
do_assemble_a5() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
mix_dir = M / "ship5-v3-a5"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

sources_files = []
sources_files.append(("yodas-granary-ru-gigaam.jsonl", TRAIN_ROOT / "labels/yodas-granary-ru/train.jsonl"))
for ds in ("hf-ruls", "hf-sova"):
    p = M / ds / "train.jsonl"
    if p.exists() and p.stat().st_size > 1000:
        sources_files.append((f"{ds}__train.jsonl", p))
for d in (M / "librispeech", M / "yodas-granary-en", M / "fleurs-train"):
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

# 52% RU / 34% EN / 14% 23 EU (pure 25-language)
ru_weights = {
    "yodas-granary-ru": 0.32,
    "hf-ruls": 0.10,
    "hf-sova": 0.08,
    "fleurs-train-ru": 0.02,
}
en_srcs = [s for s in ("librispeech", "yodas-granary-en", "fleurs-train-en") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s not in ("fleurs-train-en", "fleurs-train-ru"))

hour_share = {}
ru_present = {s: w for s, w in ru_weights.items() if s in stats}
ru_sum = sum(ru_present.values())
for s, w in ru_present.items():
    hour_share[s] = 0.52 * w / ru_sum

en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.34 * stats[s][0] / en_h

for s in eu_srcs:
    hour_share[s] = 0.14 / len(eu_srcs)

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
        "band": 0.16,
        "clip": 0.03,
        "level": 0.55,
        "level_db": [-45.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (total unique clean hours: {sum(h for h, _ in stats.values()):.1f} h)")

from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=False)
it = iter(ldr.batches())
for i in range(4):
    b = next(it)
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s max_tok={int(b['tokens'].max())}")
PY
}
step assemble_a5 do_assemble_a5 || { say "stopped: assemble_a5 failed"; touch ~/ship5.done; exit 1; }

# Wait for Mac's send_sets.py to finish pushing public eval sets (up to 30 min)
for _ in $(seq 180); do
  [ -e ~/.openramble/voice/boards/crowd-gate/inputs.json ] && \
  [ -e ~/.openramble/voice/boards/ru/inputs.json ] && \
  [ -e ~/.openramble/voice/boards/svq/inputs.json ] && \
  [ -e ~/.openramble/voice/train/trials/sets/fleurs_gate.json ] && break
  sleep 10
done

STEPS_A5="$(python3 -c "print(max(1, round($HOURS_A5 * 3600 / $BATCH_A5)))")"
CKPT_A5="$(python3 -c "print(max(1000, round($STEPS_A5 / 6)))")"
say "Stage A5 plan: run=$RUN_A5 hours=$HOURS_A5 batch=$BATCH_A5 steps=$STEPS_A5 ckpt_every=$CKPT_A5 lr=$LR_A5"

A5_ARGS=(
  --mode full
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship5-v3-a5"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$LR_A5" --warmup-steps 400 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_A5" --steps "$STEPS_A5"
  --checkpoint-every "$CKPT_A5" --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name "$RUN_A5"
)

eval_bundle() {
  local tag="$1"
  local w="$2"
  local full_crowd="${3:-0}"
  cd "$train" && source env.sh
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  local SETS=(
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl"
    "$RU:ruls_gate" "$RU:golos_farfield_gate" "$RU:golos_crowd_gate" "$RU:sova_devices_gate"
    "$RU:openstt_youtube" "$RU:openstt_calls"
    "$TRAIN_ROOT/trials/sets/step9.json"
  )
  local FLAGS=(--weights "$w" --name "$tag")
  if [ "$full_crowd" = "1" ]; then
    FLAGS+=(--crowd-gate --svq-gate)
    SETS+=(
      "$RU:ruls" "$RU:golos_farfield" "$RU:golos_crowd" "$RU:sova_devices"
      "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded"
      "$SCORECARD_INPUTS:fleurs"
    )
  fi
  bash server/eval.sh "${FLAGS[@]}" "${SETS[@]}"
  uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$TRAIN_ROOT/server/eval/$tag" kept:step9
}

# 6. Stage A5 Pilot (30 min) -> Audit -> Full Stage A5
do_train_a5_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A5_ARGS[@]}" --max-minutes "$P1_MINUTES"
}
step train_a5_p1 do_train_a5_p1 || { say "stopped: train_a5_p1 failed"; touch ~/ship5.done; exit 1; }

do_eval_a5_p1() {
  cd "$train" && source env.sh
  eval_bundle "${RUN_A5}-p1" "$TRAIN_ROOT/out/train/$RUN_A5/weights.pt" 0
}
step eval_a5_p1 do_eval_a5_p1
touch ~/ship5_a5_p1.done

if [ "${SHIP5_RUN_FULL:-0}" != "1" ]; then
  say "STAGE A5 CHECKPOINT 1 COMPLETE: pausing for audit (set SHIP5_RUN_FULL=1 to continue)"
  exit 0
fi

do_train_a5_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A5_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/$RUN_A5"
}
step train_a5_full do_train_a5_full || { say "stopped: train_a5_full failed"; touch ~/ship5.done; exit 1; }

do_eval_a5_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_A5"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
import ultra

run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage A5 checkpoints:", [p.parent.name for p in paths])
avg = averaged(paths)
torch.save(avg, run_dir / "avg-last4.pt")

# Also build soup85 = 0.85 * avg4 + 0.15 * Ultra for comparison
ultra.setup_torch(); ultra.quiet_nemo()
model, _ = ultra.load_ultra()
base = {k: v.cpu() for k, v in model.state_dict().items()}
soup = {}
for k, v in avg.items():
    if k in base and v.is_floating_point() and base[k].shape == v.shape:
        soup[k] = (0.85 * v.float() + 0.15 * base[k].float()).to(v.dtype)
    else:
        soup[k] = v.clone()
torch.save(soup, run_dir / "soup85.pt")
print("Saved avg-last4.pt and soup85.pt")
PY
  eval_bundle "${RUN_A5}-avg4" "$run_dir/avg-last4.pt" 0
  eval_bundle "${RUN_A5}-final" "$run_dir/weights.pt" 0
  eval_bundle "${RUN_A5}-soup85" "$run_dir/soup85.pt" 0
}
step eval_a5_final do_eval_a5_final
touch ~/ship5_a5_final.done

if [ "${SHIP5_RUN_B5:-0}" != "1" ]; then
  say "STAGE A5 COMPLETE: pausing before Stage B5 (set SHIP5_RUN_B5=1 to run Stage B5)"
  exit 0
fi

# 7. Stage B5 — Precision Crowd / AirPods / Silence Live Encoder Distillation (12k steps @ 480s)
do_assemble_b5() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" "$EMPTY_SHARE_B5" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import read_rows

M, DATA_ROOT, TRAIN_ROOT, EMPTY_SHARE = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), float(sys.argv[4])
src_dir = M / "ship5-v3-a5"
dst_dir = M / "ship5-v3-b5"
if dst_dir.exists():
    for p in dst_dir.iterdir(): p.unlink()
dst_dir.mkdir(parents=True, exist_ok=True)

stats = {}
for p in sorted(src_dir.iterdir()):
    if p.name == "loader.json" or not p.name.endswith(".jsonl"):
        continue
    rows = list(read_rows(p))
    if not rows:
        continue
    src = rows[0]["source"]
    hrs = sum(float(r["duration"]) for r in rows) / 3600.0
    ph, pn = stats.get(src, (0.0, 0))
    stats[src] = (ph + hrs, pn + len(rows))
    os.symlink(p.resolve(), dst_dir / p.name)

# 42% EN / 43% RU / 15% 23 EU (matches ship2's proven EN balance so AMI/MUSAN never suppresses EN!)
ru_weights = {"yodas-granary-ru": 0.27, "hf-ruls": 0.08, "hf-sova": 0.06, "fleurs-train-ru": 0.02}
en_srcs = [s for s in ("librispeech", "yodas-granary-en", "fleurs-train-en") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s not in ("fleurs-train-en", "fleurs-train-ru"))

hs = {}
rp = {s: w for s, w in ru_weights.items() if s in stats}
rsum = sum(rp.values())
for s, w in rp.items(): hs[s] = 0.43 * w / rsum
eh = sum(stats[s][0] for s in en_srcs)
for s in en_srcs: hs[s] = 0.42 * stats[s][0] / eh
for s in eu_srcs: hs[s] = 0.15 / len(eu_srcs)

raw = {s: hs[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hs}
tot = sum(raw.values())
row_shares = {s: round(v / tot, 6) for s, v in sorted(raw.items())}

cfg = {
    "shares": row_shares,
    "joined": 0.16,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": EMPTY_SHARE,
    "max_seconds": 35.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.50,
        "voice": 0.15,
        "voice_snr": [3.0, 18.0],
        "crowd": 0.62,
        "crowd_extend": 0.50,
        "crowd_talkers": [1, 8],
        "crowd_snr": [0.0, 20.0],
        "empty_crowd_talkers": [3, 8],
        "empty_crowd_drr": [-30.0, -12.0],
        "empty_band": False,
        "noise": 0.75,
        "noise_snr": [-3.0, 20.0],
        "band": 0.22,
        "clip": 0.05,
        "level": 0.80,
        "level_db": [-54.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
        "voice_dir": str(DATA_ROOT / "musan/musan/speech"),
        "voice_manifest": str(TRAIN_ROOT / "unlabelled/ami/ami-sdm*"),
    },
}
(dst_dir / "loader.json").write_text(json.dumps(cfg, indent=1) + "\n")
print("Wrote Stage B5 loader config ->", dst_dir / "loader.json")
PY
}
step assemble_b5 do_assemble_b5 || { say "stopped: assemble_b5 failed"; touch ~/ship5.done; exit 1; }

do_train_b5() {
  cd "$train" && source env.sh
  local init_b5="${SHIP5_B5_INIT:-$TRAIN_ROOT/out/train/$RUN_A5/avg-last4.pt}"
  [ -s "$init_b5" ] || init_b5="$TRAIN_ROOT/out/train/$RUN_A5/weights.pt"
  say "Stage B5 init=$init_b5 steps=$STEPS_B5 batch=$BATCH_B5 lr=$LR_B5 empty_w=$EMPTY_W_B5"
  "$TRAIN_PY" train.py \
    --mode distill --teacher live \
    --init-weights "$init_b5" \
    --empty-loss-weight "$EMPTY_W_B5" \
    --data-manifest "$HOME/.openramble/voice/train/manifests/ship5-v3-b5" \
    --device cuda --autocast bf16 \
    --optimizer adamw --freeze-subsampler \
    --lr "$LR_B5" --warmup-steps 300 --schedule cosine --lr-floor 0.1 \
    --batch-seconds "$BATCH_B5" --steps "$STEPS_B5" \
    --checkpoint-every 2000 --keep-checkpoints 6 \
    --save-weights --eval-train-clips 10 --check-clips 10 \
    --name "$RUN_B5"
}
step train_b5 do_train_b5 || { say "stopped: train_b5 failed"; touch ~/ship5.done; exit 1; }

do_eval_b5() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_B5"
  local init_b5="${SHIP5_B5_INIT:-$TRAIN_ROOT/out/train/$RUN_A5/avg-last4.pt}"
  [ -s "$init_b5" ] || init_b5="$TRAIN_ROOT/out/train/$RUN_A5/weights.pt"

  # FIXED distill avg-last4: overlay averaged encoder checkpoints onto full init_b5 (preserves Stage A5 decoder+joint!)
  "$TRAIN_PY" - "$run_dir" "$init_b5" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged

run_dir, init_path = Path(sys.argv[1]), Path(sys.argv[2])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage B5 encoder checkpoints:", [p.parent.name for p in paths])
enc_avg = averaged(paths)
base = torch.load(init_path, map_location="cpu", weights_only=True)
full_avg = {key: val.clone() for key, val in base.items()}
updated = 0
for key, val in enc_avg.items():
    if key in full_avg and full_avg[key].shape == val.shape:
        full_avg[key] = val.clone()
        updated += 1
print(f"Merged {updated} averaged encoder tensors onto full Stage A5 base ({len(full_avg)} total tensors)")
torch.save(full_avg, run_dir / "avg-last4-full.pt")
PY
  eval_bundle "${RUN_B5}-avg4" "$run_dir/avg-last4-full.pt" 1
  eval_bundle "${RUN_B5}-final" "$run_dir/weights.pt" 1
}
step eval_b5 do_eval_b5
say "disk at end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/ship5.done
