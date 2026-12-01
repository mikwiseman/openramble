#!/bin/bash
# Ship 1 (Model v1: Crowd + Silence) end-to-end on a rented NVIDIA A100/H100 VM.
#
#   nohup bash ~/ship1_crowd.sh > ~/ship1.log 2>&1 &
#
# Lean, self-contained, resumable by stage marks (~/ship1.marks/*.ok):
#   1. setup       setup.sh (NO --labels: ~3 min, zero teacher GGUFs or CUDA cmake)
#   2. fetch       ONLY Ship 1 data (~155 GB): musan, rirs-noises, ami, librispeech (100h),
#                  ruls (98h), yodas-granary-en (250h), yodas-granary-ru (250h), fleurs, fleurs-train
#   3. build       build manifests + leak check + $M/ship1-crowd/loader.json
#   4. probe_eval  wait for send_sets.py public sets, baseline Ultra on gate sets (fast batched GPU)
#   5. train_p1    first ~300h (--max-minutes 100) -> quick gate check (proves loss & crowd drop early!)
#   6. train_full  resume exact cosine run to 1,500h (9,000 steps at batch_seconds=600)
#   7. eval_final  average last 4 checkpoints + full gate eval on both final & averaged weights
#
# Mounts the VM's large /ephemeral disk over ~/.openramble automatically.
# Reads ~/.cache/huggingface/token if present; never prints secrets.
set -uo pipefail

HOURS="${SHIP1_HOURS:-1500}"
if [ -n "${SHIP1_BATCH_SECONDS:-}" ]; then
  BATCH_SECONDS="$SHIP1_BATCH_SECONDS"
else
  vram_mb="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -n 1 | tr -d ' ' || echo 80000)"
  if [ "${vram_mb:-0}" -ge 70000 ]; then BATCH_SECONDS=600; else BATCH_SECONDS=360; fi
fi
EMPTY_SHARE="${SHIP1_EMPTY_SHARE:-0.035}"
EMPTY_WEIGHT="${SHIP1_EMPTY_WEIGHT:-0.01}"
LR="${SHIP1_LR:-2e-5}"
P1_MINUTES="${SHIP1_P1_MINUTES:-100}"
RUN_NAME="${SHIP1_RUN_NAME:-ship1-v1}"

status=~/ship1.status
marks=~/ship1.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

# 0. Bind-mount the large ephemeral disk over ~/.openramble (system disk is only 100 GB)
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

step() {
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  "$@" > ~/ship1-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship1-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export HF_XET_HIGH_PERFORMANCE=1
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Lean setup (no --labels needed for live Ultra distillation)
step setup bash ~/setup.sh
code=$?
if [ $code -ne 0 ] && [ $code -ne 3 ]; then
  say "stopped: setup failed"
  touch ~/ship1.done
  exit 1
fi
[ $code -eq 3 ] && touch "$marks/setup.ok" && say "setup: ok (exit 3 = optional numba CUDA check skipped)"

in_train() { cd "$train" && source env.sh && "$@"; }

# 2. Fetch ONLY fast Hugging Face Ship 1 sources (~155 GB, zero slow openslr.org waits)
do_fetch() {
  cd "$train" && source env.sh
  "$TRAIN_PY" fetch/fetch.py get musan --workers 8
  "$TRAIN_PY" fetch/fetch.py get rirs-noises --workers 8
  "$TRAIN_PY" fetch/fetch.py get ami --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech --hours 100 --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech-pc --workers 4
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-en --hours 250 --workers 8
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-ru --hours 350 --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs-train --workers 8
}
step fetch do_fetch || { say "stopped: fetch failed"; touch ~/ship1.done; exit 1; }

# 3. Build manifests + Ship 1 mix + loader.json
do_build() {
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

  # Fetch google/fleurs dev.tsv for all 25 langs (needed for fleurs-train leak check) + en_us/ru_ru dev audio
  EU_LANGS="bg_bg cs_cz da_dk de_de el_gr es_419 et_ee fi_fi fr_fr hr_hr hu_hu it_it lt_lt lv_lv mt_mt nl_nl pl_pl pt_br ro_ro sk_sk sl_si sv_se uk_ua"
  "$TRAIN_PY" - "$DATA_ROOT/fleurs" $EU_LANGS en_us ru_ru <<'PY'
import sys, tarfile
from pathlib import Path
from huggingface_hub import hf_hub_download

root = Path(sys.argv[1])
langs = sys.argv[2:]
for lang in langs:
    dest = root / "data" / lang / "dev.tsv"
    if not dest.exists():
        p = hf_hub_download("google/fleurs", f"data/{lang}/dev.tsv", repo_type="dataset", local_dir=str(root))
        print("fetched", p)
for lang in ("en_us", "ru_ru"):
    dev_dir = root / "data" / lang / "audio" / "dev"
    if not dev_dir.exists() or not any(dev_dir.glob("*.wav")):
        tgz = hf_hub_download("google/fleurs", f"data/{lang}/audio/dev.tar.gz", repo_type="dataset", local_dir=str(root))
        with tarfile.open(tgz, "r:gz") as tf:
            tf.extractall(root / "data" / lang / "audio")
        print("unpacked", tgz)
PY

  # 23 EU replay languages from FLEURS train (en_us and ru_ru excluded — dedicated sources above)
  "$TRAIN_PY" -m data.build fleurs-train --root "$DATA_ROOT/fleurs/data" --languages $EU_LANGS --out "$M/fleurs-train"
  "$TRAIN_PY" -m data.build fleurs-dev --root "$DATA_ROOT/fleurs/data" --languages en_us ru_ru --out "$M/fleurs-dev"

  # AMI SDM far-talker background pool (single distant mic only)
  "$TRAIN_PY" -m data.build ami --parquet "$DATA_ROOT"/ami/sdm/train-*.parquet \
    --export-dir "$TRAIN_ROOT/audio" --out "$TRAIN_ROOT/unlabelled/ami"

  # Assemble $M/ship1-crowd with exact hour->row shares and crowd+silence loader.json
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" "$EMPTY_SHARE" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows

M, DATA_ROOT, TRAIN_ROOT, empty_share = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), float(sys.argv[4])
mix_dir = M / "ship1-crowd"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

sources_dirs = [d for d in (M / "librispeech", M / "ruls", M / "yodas-granary-en", M / "yodas-granary-ru", M / "fleurs-train") if d.exists()]
stats = {}  # source -> (hours, rows)
linked = 0
for d in sources_dirs:
    for f in manifest_files(d):
        rows = list(read_rows(f))
        if not rows:
            continue
        assert all(r.get("use") != "test" for r in rows), f"TEST ROW IN {f}"
        src = rows[0]["source"]
        hrs = sum(float(r["duration"]) for r in rows) / 3600.0
        prev_h, prev_n = stats.get(src, (0.0, 0))
        stats[src] = (prev_h + hrs, prev_n + len(rows))
        link = mix_dir / f"{d.name}__{f.name}"
        os.symlink(f.resolve(), link)
        linked += 1

print(f"Linked {linked} manifest files across {len(stats)} sources:")
for s, (h, n) in sorted(stats.items()):
    print(f"  {s:28s} {h:7.2f} h  ({n:7d} rows, mean {h*3600/n:.2f}s)")

# Hour shares: 45% EN (split by hours), 40% RU (split by hours), 15% 23 EU langs (equal per lang)
en_srcs = [s for s in ("librispeech", "yodas-granary-en") if s in stats]
ru_srcs = [s for s in ("ruls", "yodas-granary-ru") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-"))
assert en_srcs and ru_srcs and len(eu_srcs) >= 20, f"missing sources: en={en_srcs} ru={ru_srcs} eu={len(eu_srcs)}"

hour_share = {}
en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.45 * stats[s][0] / en_h
ru_h = sum(stats[s][0] for s in ru_srcs)
for s in ru_srcs:
    hour_share[s] = 0.40 * stats[s][0] / ru_h
for s in eu_srcs:
    hour_share[s] = 0.15 / len(eu_srcs)

# Convert hour shares to row shares: row_share_i ~ hour_share_i / mean_seconds_i
raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

loader_cfg = {
    "shares": row_shares,
    "joined": 0.0,
    "cut": 0.0,
    "empty": empty_share,
    "max_seconds": 40.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.5,
        "voice": 0.15,
        "voice_snr": [0.0, 15.0],
        "crowd": 0.6,
        "crowd_extend": 0.5,
        "crowd_talkers": [1, 8],
        "crowd_snr": [0.0, 20.0],
        "noise": 0.8,
        "noise_snr": [-5.0, 20.0],
        "band": 0.15,
        "clip": 0.05,
        "level": 0.8,
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
        "voice_dir": str(DATA_ROOT / "musan/musan/speech"),
        "voice_manifest": str(TRAIN_ROOT / "unlabelled/ami/ami-sdm*"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (total unique clean hours: {sum(h for h, _ in stats.values()):.1f} h)")

# Quick 2-batch loader sanity check
from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=True)
it = iter(ldr.batches())
for i in range(2):
    b = next(it)
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s kinds={set(b['kinds'])}")
PY
}
step build do_build || { say "stopped: build failed"; touch ~/ship1.done; exit 1; }

# Wait for Mac's send_sets.py to finish pushing public eval sets (up to 20 min)
for _ in $(seq 120); do
  [ -e ~/.openramble/voice/boards/crowd-gate/inputs.json ] && [ -e ~/.openramble/voice/train/trials/sets/fleurs_gate.json ] && break
  sleep 10
done

# 4. Compute steps & checkpoint cadence for target hours
STEPS="$(python3 -c "print(max(1, round($HOURS * 3600 / $BATCH_SECONDS)))")"
CKPT_EVERY="$(python3 -c "print(max(200, round($STEPS / 6)))")"
say "training plan: run=$RUN_NAME hours=$HOURS batch_seconds=$BATCH_SECONDS steps=$STEPS ckpt_every=$CKPT_EVERY empty_share=$EMPTY_SHARE empty_weight=$EMPTY_WEIGHT lr=$LR"

TRAIN_ARGS=(
  --mode distill --teacher live
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship1-crowd"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$LR" --warmup-steps 300 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_SECONDS" --steps "$STEPS"
  --empty-loss-weight "$EMPTY_WEIGHT"
  --checkpoint-every "$CKPT_EVERY" --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name "$RUN_NAME"
)

# 5. Phase 1 (~300h early check) -> fast GPU gate check so we see crowd & silence drop early!
do_train_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${TRAIN_ARGS[@]}" --max-minutes "$P1_MINUTES"
}
step train_p1 do_train_p1 || { say "stopped: train_p1 failed"; touch ~/ship1.done; exit 1; }

do_eval_p1() {
  cd "$train" && source env.sh
  local w="$TRAIN_ROOT/out/train/$RUN_NAME/weights.pt"
  bash server/eval.sh --weights "$w" --name "${RUN_NAME}-p1" \
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
    "gate_after15=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:after15" \
    "gate_after10=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:after10" \
    "gate_before15=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:before15" \
    "gate_only_babble4=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:only_babble4" \
    "gate_only_far1=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:only_far1" \
    "gate_babble4_5=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:babble4_5" \
    "gate_cross5=$HOME/.openramble/voice/boards/crowd-gate/inputs.json:cross5"
  uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$TRAIN_ROOT/server/eval/${RUN_NAME}-p1" \
    crowd:gate_after15 crowd:gate_after10 crowd:gate_before15 crowd:gate_only_babble4 crowd:gate_only_far1 crowd:gate_babble4_5 crowd:gate_cross5
}
step eval_p1 do_eval_p1

# 6. Phase 2: resume exact cosine run to full 1,500h (9,000 steps)
do_train_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${TRAIN_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/$RUN_NAME"
}
step train_full do_train_full || { say "stopped: train_full failed"; touch ~/ship1.done; exit 1; }

# 7. Average last 4 checkpoints (encoder weights only, saved as avg-last4.pt) & evaluate final + averaged on ALL gates!
do_eval_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_NAME"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import checkpoints, averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1, f"no checkpoints in {run_dir}"
paths = found[-k:]
print("Averaging checkpoints:", [p.parent.name for p in paths])
avg = averaged(paths)
torch.save(avg, run_dir / "avg-last4.pt")
print("Saved", run_dir / "avg-last4.pt")
PY

  for tag_w in "${RUN_NAME}-final:$run_dir/weights.pt" "${RUN_NAME}-avg4:$run_dir/avg-last4.pt"; do
    tag="${tag_w%%:*}"
    w="${tag_w#*:}"
    bash server/eval.sh --weights "$w" --name "$tag" \
      --crowd-gate --svq-gate \
      "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl" \
      "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded" \
      "$SCORECARD_INPUTS:fleurs"
  done

  # Also evaluate Ultra baseline on crowd-gate & svq-gate & fleurs_gate for direct paired comparison
  bash server/eval.sh --name ultra \
    --crowd-gate --svq-gate \
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl" \
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl" \
    "$HOME/.openramble/voice/boards/nospeech/inputs.json:recorded"
}
step eval_final do_eval_final

say "disk at end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/ship1.done
