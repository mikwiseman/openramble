#!/bin/bash
# Ship 2 (Model v2: Russian + EN<->RU Code-Switching + Crowd + Silence) on NVIDIA A100/H100 80 GB.
#
#   setsid bash ~/ship2_ru_cs.sh > ~/ship2.log 2>&1 < /dev/null &
#
# Phase-gated and resumable by stage marks (~/ship2.marks/*.ok):
#   1. setup         setup.sh + CUDA transcribe-cli + ONLY the 4 Russian-pipeline teacher GGUFs
#   2. fetch         Fast HF sources (~260 GB): musan, rirs-noises, ami, librispeech (100h)+pc,
#                    yodas-granary-en (300h), yodas-granary-ru (600h), fleurs + fleurs-train (23 EU)
#   3. build_raw     Build clean manifests + AMI SDM far-talker pool + fleurs-dev
#   4. label_ru      GigaAM-v3 plain + GigaAM-v3 e2e + Ultra + Whisper (Latin disagreements) -> merge_ru.py
#   5. assemble_mix  48% GigaAM-merged RU + 37% EN + 15% 23 EU replay; joined=0.15 (gap<=8 dB),
#                    crowd=0.55 (extend=0.5), empty=0.045 with empty_crowd_talkers=[3,8], empty_drr=[-30,-10],
#                    empty_band=false (fixes Ship 1's solo-speaker muting on phone calls & hour files!)
#   6. train_p1      CHECKPOINT 1 PILOT (--max-minutes 90, ~$2.10 on A100): --mode full from Ultra
#   7. eval_p1       6-axis audit: RU 6 sets, FLEURS EN/RU, code-switch step9, crowd pauses/silence, SVQ, nospeech
#                    STOPS cleanly after eval_p1 unless SHIP2_RUN_FULL=1 is set!
#   8. train_full    (Only when SHIP2_RUN_FULL=1) Resume exact cosine run to full 2,400h
#   9. eval_final    Average last 4 checkpoints + full gate eval on final & avg4
set -uo pipefail

HOURS="${SHIP2_HOURS:-2400}"
BATCH_SECONDS="${SHIP2_BATCH_SECONDS:-480}"
LR="${SHIP2_LR:-1.5e-5}"
P1_MINUTES="${SHIP2_P1_MINUTES:-90}"
RUN_NAME="${SHIP2_RUN_NAME:-ship2-v2}"
RU_FETCH_HOURS="${SHIP2_RU_FETCH_HOURS:-600}"
EN_FETCH_HOURS="${SHIP2_EN_FETCH_HOURS:-300}"
EMPTY_SHARE="${SHIP2_EMPTY_SHARE:-0.045}"
JOINED_SHARE="${SHIP2_JOINED_SHARE:-0.15}"
JOINED_GAP_DB="${SHIP2_JOINED_GAP_DB:-8.0}"

status=~/ship2.status
marks=~/ship2.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

# 0. Bind-mount the large ephemeral disk over ~/.openramble + tune TCP congestion control
if ! mountpoint -q ~/.openramble; then
  big="$(df --output=avail,target -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
    | awk 'NR>1 && $2!="/" && $2!~/^\/boot/ {print}' | sort -rn | head -1 | awk '{print $2}')"
  if [ -n "$big" ]; then
    sudo mkdir -p "$big/openramble" && sudo chown "$USER" "$big/openramble"
    if [ -L ~/.openramble ]; then rm ~/.openramble; fi
    if [ -d ~/.openramble ]; then cp -a ~/.openramble/. "$big/openramble/" && rm -rf ~/.openramble; fi
    mkdir -p ~/.openramble && sudo mount --bind "$big/openramble" ~/.openramble
    say "disk: ~/.openramble mounted from $big ($(df -h --output=avail "$big" | tail -1 | tr -d ' ') free)"
  else
    say "disk: no second disk found, ~/.openramble stays on system disk"
  fi
fi
sudo sysctl -qw net.ipv4.tcp_mtu_probing=1 net.ipv4.tcp_congestion_control=bbr 2>/dev/null || true

step() {
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  "$@" > ~/ship2-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship2-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export HF_XET_HIGH_PERFORMANCE=1
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Lean setup + CUDA transcribe-cli + ONLY the 4 Russian-pipeline teachers (~2.5 GB)
do_setup() {
  local code=0
  bash ~/setup.sh || code=$?
  if [ $code -ne 0 ] && [ $code -ne 3 ]; then return $code; fi

  cd "$train" && source env.sh
  # Build CUDA transcribe-cli if missing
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
  "$TCPP_BUILD/bin/transcribe-cli" --list-devices

  # Fetch ONLY the 4 Russian teacher GGUFs with SHA-256 verification
  "$TRAIN_PY" - <<'PY'
import sys
sys.path.insert(0, "label")
import teachers
from huggingface_hub import hf_hub_download

want = ("gigaam-v3-rnnt", "gigaam-v3-e2e-rnnt", "parakeet-ultra", "whisper-large-v3-turbo")
for name in want:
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
step setup do_setup || { say "stopped: setup failed"; touch ~/ship2.done; exit 1; }

# 2. Fetch fast Hugging Face sources ONLY (~260 GB)
do_fetch() {
  cd "$train" && source env.sh
  "$TRAIN_PY" fetch/fetch.py get musan --workers 8
  "$TRAIN_PY" fetch/fetch.py get rirs-noises --workers 8
  "$TRAIN_PY" fetch/fetch.py get ami --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech --hours 100 --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech-pc --workers 4
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-en --hours "$EN_FETCH_HOURS" --workers 8
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-ru --hours "$RU_FETCH_HOURS" --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs-train --workers 8
}
step fetch do_fetch || { say "stopped: fetch failed"; touch ~/ship2.done; exit 1; }

# 3. Build clean manifests + AMI SDM far-talker pool + fleurs-dev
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

  "$TRAIN_PY" -m data.build fleurs-train --root "$DATA_ROOT/fleurs/data" --languages $EU_LANGS --out "$M/fleurs-train"
  "$TRAIN_PY" -m data.build fleurs-dev --root "$DATA_ROOT/fleurs/data" --languages en_us ru_ru --out "$M/fleurs-dev"
  "$TRAIN_PY" -m data.build ami --parquet "$DATA_ROOT"/ami/sdm/train-*.parquet \
    --export-dir "$TRAIN_ROOT/audio" --out "$TRAIN_ROOT/unlabelled/ami"

  # Combine sharded yodas-granary-ru manifests into one file for label_ru.py
  cat "$M/yodas-granary-ru/"*.jsonl > "$M/yodas-granary-ru-all.jsonl"
  wc -l "$M/yodas-granary-ru-all.jsonl"
}
step build_raw do_build_raw || { say "stopped: build_raw failed"; touch ~/ship2.done; exit 1; }

# 4. Teacher-label Russian with batched CUDA GigaAM-v4 (raw+e2e) + vectorized Ultra + parallel Whisper -> merge_ru.py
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

  "$GENV/bin/python" -u label/label_ru_v4.py gigaam \
    --manifest "$M/yodas-granary-ru-all.jsonl" \
    --out "$LOUT" --batch-seconds 900
  "$TRAIN_PY" -u label/label_ru_v4.py ultra \
    --out "$LOUT" --batch-seconds 600
  "$TRAIN_PY" -u label/label_ru_v4.py english \
    --out "$LOUT" --workers 10

  "$TRAIN_PY" label/merge_ru.py --dir "$LOUT" --max-diff 0.05
  cat "$LOUT/merge-summary.json"
  # Verify kept hours >= 150h
  "$TRAIN_PY" - "$LOUT/train.jsonl" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
hrs = sum(float(r["duration"]) for r in rows) / 3600.0
eng = sum(1 for r in rows if r.get("english"))
print(f"Kept Russian GigaAM-v4 teacher labels: {len(rows)} clips, {hrs:.1f} h, {eng} clips with Latin English words")
assert hrs >= 150.0, f"too few Russian hours kept: {hrs:.1f}"
PY
}
step label_ru do_label_ru || { say "stopped: label_ru failed"; touch ~/ship2.done; exit 1; }

# 5. Assemble Ship 2 mix & loader.json (with Ship 1 solo-speaker fix + bounded joined level gap!)
do_assemble_mix() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" "$EMPTY_SHARE" "$JOINED_SHARE" "$JOINED_GAP_DB" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
empty_share, joined_share, joined_gap = float(sys.argv[4]), float(sys.argv[5]), float(sys.argv[6])

mix_dir = M / "ship2-ru-cs"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

# Russian uses GigaAM-merged written+Latin labels; English uses librispeech + yodas-granary-en; 23 EU from fleurs-train
ru_label_file = TRAIN_ROOT / "labels/yodas-granary-ru/train.jsonl"
assert ru_label_file.exists(), f"missing {ru_label_file}"

sources_files = []
sources_files.append(("yodas-granary-ru-gigaam", ru_label_file))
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

en_srcs = [s for s in ("librispeech", "yodas-granary-en") if s in stats]
ru_srcs = [s for s in ("yodas-granary-ru",) if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-"))
assert en_srcs and ru_srcs and len(eu_srcs) >= 20, f"missing sources: en={en_srcs} ru={ru_srcs} eu={len(eu_srcs)}"

# Hour shares: 48% GigaAM-merged Russian, 37% English, 15% 23 EU languages
hour_share = {}
en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.37 * stats[s][0] / en_h
ru_h = sum(stats[s][0] for s in ru_srcs)
for s in ru_srcs:
    hour_share[s] = 0.48 * stats[s][0] / ru_h
for s in eu_srcs:
    hour_share[s] = 0.15 / len(eu_srcs)

raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

loader_cfg = {
    "shares": row_shares,
    "joined": joined_share,
    "joined_level_gap_db": joined_gap,
    "cut": 0.0,
    "empty": empty_share,
    "max_seconds": 40.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.5,
        "voice": 0.15,
        "voice_snr": [0.0, 15.0],
        "crowd": 0.55,
        "crowd_extend": 0.5,
        "crowd_talkers": [1, 8],
        "crowd_snr": [0.0, 20.0],
        "empty_crowd_talkers": [3, 8],
        "empty_crowd_drr": [-30.0, -10.0],
        "empty_band": False,
        "noise": 0.75,
        "noise_snr": [-5.0, 20.0],
        "band": 0.15,
        "clip": 0.05,
        "level": 0.8,
        "level_db": [-65.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
        "voice_dir": str(DATA_ROOT / "musan/musan/speech"),
        "voice_manifest": str(TRAIN_ROOT / "unlabelled/ami/ami-sdm*"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (total unique clean hours: {sum(h for h, _ in stats.values()):.1f} h)")

from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=False)
it = iter(ldr.batches())
for i in range(3):
    b = next(it)
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s kinds={set(b['kinds'])}")
PY
}
step assemble_mix do_assemble_mix || { say "stopped: assemble_mix failed"; touch ~/ship2.done; exit 1; }

# Wait for Mac's send_sets.py to finish pushing public eval sets
for _ in $(seq 120); do
  [ -e ~/.openramble/voice/boards/crowd-gate/inputs.json ] && \
  [ -e ~/.openramble/voice/boards/ru/inputs.json ] && \
  [ -e ~/.openramble/voice/train/trials/sets/fleurs_gate.json ] && break
  sleep 10
done

STEPS="$(python3 -c "print(max(1, round($HOURS * 3600 / $BATCH_SECONDS)))")"
CKPT_EVERY="$(python3 -c "print(max(500, round($STEPS / 8)))")"
say "training plan: run=$RUN_NAME hours=$HOURS batch_seconds=$BATCH_SECONDS steps=$STEPS ckpt_every=$CKPT_EVERY lr=$LR joined=$JOINED_SHARE(gap=$JOINED_GAP_DB) empty=$EMPTY_SHARE"

TRAIN_ARGS=(
  --mode full
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship2-ru-cs"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$LR" --warmup-steps 300 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_SECONDS" --steps "$STEPS"
  --checkpoint-every "$CKPT_EVERY" --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name "$RUN_NAME"
)

# 6. Checkpoint 1 Pilot (--max-minutes 90, ~$2.10 on A100)
do_train_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${TRAIN_ARGS[@]}" --max-minutes "$P1_MINUTES"
}
step train_p1 do_train_p1 || { say "stopped: train_p1 failed"; touch ~/ship2.done; exit 1; }

# 7. Checkpoint 1 6-axis Audit (RU 6 sets, clean EN/RU, code-switching, crowd pauses/silence, SVQ, nospeech)
do_eval_p1() {
  cd "$train" && source env.sh
  local w="$TRAIN_ROOT/out/train/$RUN_NAME/weights.pt"
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  local SVQ="$HOME/.openramble/voice/boards/svq/inputs.json"
  local CG="$HOME/.openramble/voice/boards/crowd-gate/inputs.json"
  local SETS=(
    "$RU:ruls_gate" "$RU:golos_farfield_gate" "$RU:golos_crowd_gate" "$RU:sova_devices_gate"
    "$RU:openstt_youtube" "$RU:openstt_calls"
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl"
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl"
    "$TRAIN_ROOT/trials/sets/step9.json"
    "$TRAIN_ROOT/trials/sets/step9_levels.json"
    "gate_after15=$CG:after15" "gate_after10=$CG:after10" "gate_before15=$CG:before15"
    "gate_only_babble4=$CG:only_babble4" "gate_only_far1=$CG:only_far1"
    "gate_cross5=$CG:cross5" "gate_far1_5=$CG:far1_5" "gate_babble4_5=$CG:babble4_5"
    "$SVQ:en_clean_gate" "$SVQ:en_background_speech_gate"
    "$SVQ:ru_clean_gate" "$SVQ:ru_background_speech_gate"
    "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded"
  )
  bash server/eval.sh --weights "$w" --name "${RUN_NAME}-p1" "${SETS[@]}"
  uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$TRAIN_ROOT/server/eval/${RUN_NAME}-p1" \
    crowd:gate_after15 crowd:gate_after10 crowd:gate_before15 crowd:gate_only_babble4 \
    crowd:gate_only_far1 crowd:gate_cross5 crowd:gate_far1_5 crowd:gate_babble4_5

  # Baseline Ultra on RU 6 sets + step9 + crowd-gate + svq for direct paired comparison
  if [ ! -e "$TRAIN_ROOT/server/eval/ultra/openstt_calls.json" ]; then
    bash server/eval.sh --name ultra "${SETS[@]}"
    uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$TRAIN_ROOT/server/eval/ultra" \
      crowd:gate_after15 crowd:gate_after10 crowd:gate_before15 crowd:gate_only_babble4 \
      crowd:gate_only_far1 crowd:gate_cross5 crowd:gate_far1_5 crowd:gate_babble4_5
  fi
}
step eval_p1 do_eval_p1
touch ~/ship2_p1.done

if [ "${SHIP2_RUN_FULL:-0}" != "1" ]; then
  say "CHECKPOINT 1 COMPLETE: pausing for human/agent audit before full run (set SHIP2_RUN_FULL=1 to continue)"
  exit 0
fi

# 8. Phase 2: resume exact cosine run to full HOURS (only after Checkpoint 1 audit passes!)
do_train_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${TRAIN_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/$RUN_NAME"
}
step train_full do_train_full || { say "stopped: train_full failed"; touch ~/ship2.done; exit 1; }

# 9. Average last 4 checkpoints + full gate eval on final & avg4
do_eval_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_NAME"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1, f"no checkpoints in {run_dir}"
paths = found[-k:]
print("Averaging checkpoints:", [p.parent.name for p in paths])
torch.save(averaged(paths), run_dir / "avg-last4.pt")
PY
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  for tag_w in "${RUN_NAME}-final:$run_dir/weights.pt" "${RUN_NAME}-avg4:$run_dir/avg-last4.pt"; do
    tag="${tag_w%%:*}"
    w="${tag_w#*:}"
    bash server/eval.sh --weights "$w" --name "$tag" \
      --crowd-gate --svq-gate \
      "$RU:ruls" "$RU:golos_farfield" "$RU:golos_crowd" "$RU:sova_devices" \
      "$RU:openstt_youtube" "$RU:openstt_calls" \
      "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl" \
      "$TRAIN_ROOT/trials/sets/step9.json" \
      "$TRAIN_ROOT/trials/sets/step9_levels.json" \
      "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded" \
      "$SCORECARD_INPUTS:fleurs"
  done
}
step eval_final do_eval_final
say "disk at end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/ship2.done
