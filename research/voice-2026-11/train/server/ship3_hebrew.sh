#!/bin/bash
# Ship 3 (Unified Hebrew + Ship 2 RU/EN/CS + Crowd/Silence) on NVIDIA A100 80 GB.
#
#   setsid bash ~/ship3_hebrew.sh > ~/ship3.log 2>&1 < /dev/null &
#
# Two-stage decoupled architecture (proven in Ship 2):
#   Stage A3 (--mode full --extend-vocab --head-lr-mult 10 --init-weights soup70.pt):
#     50% human Hebrew (ivrit crowd-transcribe-v5 ~204h + crowd-recital ~43h + fleurs-train-he ~10h)
#     + 20% EN (librispeech 100h + yodas-granary-en 150h + fleurs-train-en)
#     + 15% RU (rulibrispeech 92.8h + fleurs-train-ru)
#     + 15% 23 EU languages (fleurs-train), joined=0.15 (gap<=8 dB), mild aug only.
#     Pauses at Checkpoint 1 (35 min, ~$0.80) for 7-axis audit before finishing full 1,000h cosine!
#   Stage B3 (--mode distill --teacher live --extend-vocab --init-weights StageA3_best.pt):
#     Live clean-teacher encoder distillation with Ship 2's solo-speaker-safe crowd+silence aug
#     (crowd=0.60, extend=0.50, empty=0.045, empty_crowd_talkers=[3,8], empty_drr=[-30,-10], empty_band=false)
#     across HE + EN + RU + 23 EU so Hebrew inherits <5% pauses and <2 wpm babble silence too!
set -uo pipefail

HOURS_A3="${SHIP3_A3_HOURS:-1200}"
BATCH_A3="${SHIP3_A3_BATCH_SECONDS:-480}"
LR_A3="${SHIP3_A3_LR:-1.5e-5}"
HEAD_LR_MULT_A3="${SHIP3_A3_HEAD_LR_MULT:-30}"
P1_MINUTES="${SHIP3_P1_MINUTES:-25}"
RUN_A3="${SHIP3_A3_NAME:-ship3-he-a3}"

STEPS_B3="${SHIP3_B3_STEPS:-9000}"
BATCH_B3="${SHIP3_B3_BATCH_SECONDS:-360}"
LR_B3="${SHIP3_B3_LR:-1.2e-5}"
EMPTY_W_B3="${SHIP3_B3_EMPTY_W:-0.020}"
RUN_B3="${SHIP3_B3_NAME:-ship3-he-b3}"

INIT_WEIGHTS="${SHIP3_INIT_WEIGHTS:-$HOME/.openramble/voice/train/init/soup70.pt}"

status=~/ship3.status
marks=~/ship3.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

# 0. Bind-mount the large ephemeral disk over ~/.openramble + tune MTU/BBR for CANADA-1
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
sudo ip link set dev ens3 mtu 1280 2>/dev/null || true

step() {
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  "$@" > ~/ship3-"$name".log 2>&1
  local code=$?
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship3-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export HF_XET_HIGH_PERFORMANCE=1
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Lean setup (no CUDA transcribe-cli or teacher GGUFs needed — 100% human-labeled Hebrew + RU/EN/EU!)
do_setup() {
  local code=0
  bash ~/setup.sh || code=$?
  if [ $code -ne 0 ] && [ $code -ne 3 ]; then return $code; fi
  cd "$train" && source env.sh
  # Wait briefly if Mac is still finishing rsync of vocab/he and soup70.pt
  for _ in $(seq 120); do
    [ -s "$TRAIN_ROOT/vocab/he/rows.pt" ] && \
    [ -s "$TRAIN_ROOT/vocab/he/tokenizer.model" ] && \
    [ -s "$INIT_WEIGHTS" ] && break
    sleep 5
  done
  [ -s "$TRAIN_ROOT/vocab/he/rows.pt" ] || { echo "missing $TRAIN_ROOT/vocab/he/rows.pt" >&2; return 1; }
  [ -s "$INIT_WEIGHTS" ] || { echo "missing $INIT_WEIGHTS" >&2; return 1; }
  sha256sum "$INIT_WEIGHTS" "$TRAIN_ROOT/vocab/he/rows.pt" "$TRAIN_ROOT/vocab/he/tokenizer.model"
}
step setup do_setup || { say "stopped: setup failed"; touch ~/ship3.done; exit 1; }

# 2. Fetch human Hebrew + EN/RU/23 EU replay + crowd/noise assets (~65 GB total)
do_fetch() {
  cd "$train" && source env.sh
  "$TRAIN_PY" fetch/fetch.py get ivrit-crowd-transcribe-v5 --workers 8
  "$TRAIN_PY" fetch/fetch.py get ivrit-crowd-recital --workers 8
  "$TRAIN_PY" fetch/fetch.py get ivrit-eval --workers 4
  "$TRAIN_PY" fetch/fetch.py get fleurs --workers 8
  "$TRAIN_PY" fetch/fetch.py get fleurs-train --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech --hours 100 --workers 8
  "$TRAIN_PY" fetch/fetch.py get librispeech-pc --workers 4
  "$TRAIN_PY" fetch/fetch.py get yodas-granary-en --hours 150 --workers 8
  "$TRAIN_PY" fetch/fetch.py get musan --workers 8
  "$TRAIN_PY" fetch/fetch.py get rirs-noises --workers 8
  "$TRAIN_PY" fetch/fetch.py get ami --workers 8
}
step fetch do_fetch || { say "stopped: fetch failed"; touch ~/ship3.done; exit 1; }

# 3. Build clean train + eval manifests (strict train/test split separation!)
do_build_raw() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  mkdir -p "$M/he" "$M/test" "$TRAIN_ROOT/unlabelled/ami" "$TRAIN_ROOT/audio"

  # Human Hebrew train sets (ONLY train-*.parquet — NEVER test-* or eval-*!)
  [ -s "$M/he/ivrit-crowd-transcribe-v5.jsonl" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/crowd-transcribe-v5/data/train-*.parquet \
      --name ivrit-crowd-transcribe-v5 --export-dir "$TRAIN_ROOT/audio" --out "$M/he"

  [ -s "$M/he/ivrit-crowd-recital.jsonl" ] || \
    "$TRAIN_PY" -m data.build ivrit \
      --parquet "$DATA_ROOT"/ivrit/crowd-recital-whisper-training/data/train-*.parquet \
      --name ivrit-crowd-recital --export-dir "$TRAIN_ROOT/audio" --out "$M/he"

  # Hebrew held-out eval sets (gate vs test split by recording CRC32)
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

  # English train sets
  [ -d "$M/librispeech" ] && ls "$M/librispeech"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build librispeech --root "$DATA_ROOT/librispeech" --split train-clean-100 \
      --pc-manifest "$DATA_ROOT/librispeech/LibriSpeech-PC/train-clean-100.json" --out "$M/librispeech"
  [ -d "$M/yodas-granary-en" ] && ls "$M/yodas-granary-en"/*.jsonl >/dev/null 2>&1 || \
    "$TRAIN_PY" -m data.build yodas-granary --parquet "$DATA_ROOT"/yodas-granary/data/en[0-9][0-9][0-9]/*/*.parquet \
      --export-dir "$TRAIN_ROOT/audio" --out "$M/yodas-granary-en"

  # Human punctuated Russian replay (bond005/rulibrispeech train split, ~92.8h, ~20s download)
  "$TRAIN_PY" - "$TRAIN_ROOT" "$M/ru-hf" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "server")
from fetch_ru_hf import export_dataset

root, out_dir = Path(sys.argv[1]), Path(sys.argv[2])
export_dataset(
    "bond005/rulibrispeech",
    "rulibrispeech",
    "CC-BY-4.0",
    root / "audio/rulibrispeech",
    out_dir / "rulibrispeech.jsonl",
    workers=8,
)
PY

  # FLEURS dev + train across 23 EU + en_us + ru_ru + he_il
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
step build_raw do_build_raw || { say "stopped: build_raw failed"; touch ~/ship3.done; exit 1; }

# 4. Assemble Stage A3 clean/mild mix & verify Hebrew extended tokenization!
do_assemble_a3() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows
import extend_vocab

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
mix_dir = M / "ship3-he-a3"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

sources_files = []
for d in (M / "he", M / "librispeech", M / "yodas-granary-en", M / "ru-hf", M / "fleurs-train"):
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

he_srcs = [s for s in ("ivrit-crowd-transcribe-v5", "ivrit-crowd-recital", "fleurs-train-he") if s in stats]
en_srcs = [s for s in ("librispeech", "yodas-granary-en", "fleurs-train-en") if s in stats]
ru_srcs = [s for s in ("rulibrispeech", "fleurs-train-ru") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s not in ("fleurs-train-en", "fleurs-train-ru", "fleurs-train-he"))
assert len(he_srcs) >= 2 and en_srcs and ru_srcs and len(eu_srcs) >= 20, f"missing sources: he={he_srcs} en={en_srcs} ru={ru_srcs} eu={len(eu_srcs)}"

# Hour shares: 50% human Hebrew, 20% English, 15% Russian, 15% 23 EU replay
hour_share = {}
he_weights = {"ivrit-crowd-transcribe-v5": 0.40, "ivrit-crowd-recital": 0.08, "fleurs-train-he": 0.02}
he_w_sum = sum(he_weights[s] for s in he_srcs)
for s in he_srcs:
    hour_share[s] = 0.50 * he_weights[s] / he_w_sum
en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.20 * stats[s][0] / en_h
ru_h = sum(stats[s][0] for s in ru_srcs)
for s in ru_srcs:
    hour_share[s] = 0.15 * stats[s][0] / ru_h
for s in eu_srcs:
    hour_share[s] = 0.15 / len(eu_srcs)

raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

# Stage A3: mild acoustic aug ONLY (crowd/silence handled cleanly in Stage B3 live distillation!)
loader_cfg = {
    "shares": row_shares,
    "joined": 0.15,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": 0.0,
    "max_seconds": 35.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.25,
        "voice": 0.0,
        "crowd": 0.0,
        "noise": 0.30,
        "noise_snr": [5.0, 25.0],
        "band": 0.05,
        "clip": 0.02,
        "level": 0.50,
        "level_db": [-45.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (total unique clean hours: {sum(h for h, _ in stats.values()):.1f} h)")

# Verify Loader produces Hebrew tokens in extended range [8192, 9205]
from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=False, tokenizer=str(extend_vocab.tokenizer_path()))
it = iter(ldr.batches())
max_tok = 0
he_tokens = 0
for i in range(5):
    b = next(it)
    toks = b["tokens"]
    max_tok = max(max_tok, int(toks.max()))
    he_tokens += int((toks >= 8192).sum())
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s max_tok={int(toks.max())} he_toks={int((toks>=8192).sum())}")
assert he_tokens > 0 and max_tok < 9206, f"bad extended tokenization: max_tok={max_tok} he_tokens={he_tokens}"
PY
}
step assemble_a3 do_assemble_a3 || { say "stopped: assemble_a3 failed"; touch ~/ship3.done; exit 1; }

# Wait for Mac's send_sets.py to finish pushing public eval sets
for _ in $(seq 120); do
  [ -e ~/.openramble/voice/boards/crowd-gate/inputs.json ] && \
  [ -e ~/.openramble/voice/boards/ru/inputs.json ] && \
  [ -e ~/.openramble/voice/train/trials/sets/fleurs_gate.json ] && break
  sleep 10
done

STEPS_A3="$(python3 -c "print(max(1, round($HOURS_A3 * 3600 / $BATCH_A3)))")"
CKPT_A3="$(python3 -c "print(max(500, round($STEPS_A3 / 8)))")"
say "Stage A3 plan: run=$RUN_A3 hours=$HOURS_A3 batch=$BATCH_A3 steps=$STEPS_A3 ckpt_every=$CKPT_A3 lr=$LR_A3 init=$INIT_WEIGHTS"

A3_ARGS=(
  --mode full
  --extend-vocab --head-lr-mult "$HEAD_LR_MULT_A3"
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship3-he-a3"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$LR_A3" --warmup-steps 500 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_A3" --steps "$STEPS_A3"
  --checkpoint-every "$CKPT_A3" --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name "$RUN_A3"
)

# 5. Stage A3 Checkpoint 1 Pilot (--max-minutes 35, ~$0.80 on A100)
do_train_a3_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A3_ARGS[@]}" --init-weights "$INIT_WEIGHTS" --max-minutes "$P1_MINUTES"
}
step train_a3_p1 do_train_a3_p1 || { say "stopped: train_a3_p1 failed"; touch ~/ship3.done; exit 1; }

# Build helper function for evaluating any extended-vocab weights on Hebrew + EN + RU + CS
eval_he_bundle() {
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
    "$RU:ruls_gate" "$RU:sova_devices_gate"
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

# 6. Evaluate Stage A3 Checkpoint 1
do_eval_a3_p1() {
  cd "$train" && source env.sh
  eval_he_bundle "${RUN_A3}-p1" "$TRAIN_ROOT/out/train/$RUN_A3/weights.pt" 0
}
step eval_a3_p1 do_eval_a3_p1
touch ~/ship3_a3_p1.done

if [ "${SHIP3_RUN_FULL:-0}" != "1" ]; then
  say "STAGE A3 CHECKPOINT 1 COMPLETE: pausing for audit before full Stage A3 + Stage B3 (set SHIP3_RUN_FULL=1 to continue)"
  exit 0
fi

# 7. Stage A3 Full Resume + avg-last4 + Eval
do_train_a3_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${A3_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/$RUN_A3"
}
step train_a3_full do_train_a3_full || { say "stopped: train_a3_full failed"; touch ~/ship3.done; exit 1; }

do_eval_a3_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_A3"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage A3 checkpoints:", [p.parent.name for p in paths])
torch.save(averaged(paths), run_dir / "avg-last4.pt")
PY
  eval_he_bundle "${RUN_A3}-final" "$run_dir/weights.pt" 0
  eval_he_bundle "${RUN_A3}-avg4" "$run_dir/avg-last4.pt" 0
}
step eval_a3_final do_eval_a3_final
touch ~/ship3_a3_final.done

if [ "${SHIP3_RUN_B3:-0}" != "1" ]; then
  say "STAGE A3 COMPLETE: pausing before Stage B3 live distillation (set SHIP3_RUN_B3=1 to run Stage B3)"
  exit 0
fi

# 8. Stage B3 — Live Clean-Teacher Encoder Distillation with Crowd + Silence across HE + EN + RU + 23 EU
do_assemble_b3() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" <<'PY'
import json, os, sys
from pathlib import Path

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
src_dir = M / "ship3-he-a3"
dst_dir = M / "ship3-he-b3"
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
    "joined": 0.15,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": 0.045,
    "max_seconds": 35.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.50,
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
        "band": 0.15,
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
print(f"Wrote Stage B3 loader config -> {dst_dir / 'loader.json'}")
PY
}
step assemble_b3 do_assemble_b3 || { say "stopped: assemble_b3 failed"; touch ~/ship3.done; exit 1; }

do_train_b3() {
  cd "$train" && source env.sh
  local init_b3="${SHIP3_B3_INIT:-$TRAIN_ROOT/out/train/$RUN_A3/avg-last4.pt}"
  [ -s "$init_b3" ] || init_b3="$TRAIN_ROOT/out/train/$RUN_A3/weights.pt"
  "$TRAIN_PY" train.py \
    --mode distill --teacher live --extend-vocab \
    --init-weights "$init_b3" \
    --empty-loss-weight "$EMPTY_W_B3" \
    --data-manifest "$HOME/.openramble/voice/train/manifests/ship3-he-b3" \
    --device cuda --autocast bf16 \
    --optimizer adamw --freeze-subsampler \
    --lr "$LR_B3" --warmup-steps 300 --schedule cosine --lr-floor 0.1 \
    --batch-seconds "$BATCH_B3" --steps "$STEPS_B3" \
    --checkpoint-every 1500 --keep-checkpoints 6 \
    --save-weights --eval-train-clips 10 --check-clips 10 \
    --name "$RUN_B3"
}
step train_b3 do_train_b3 || { say "stopped: train_b3 failed"; touch ~/ship3.done; exit 1; }

do_eval_b3() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/$RUN_B3"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Averaging Stage B3 checkpoints:", [p.parent.name for p in paths])
torch.save(averaged(paths), run_dir / "avg-last4.pt")
PY
  eval_he_bundle "${RUN_B3}-avg4" "$run_dir/avg-last4.pt" 1
  eval_he_bundle "${RUN_B3}-final" "$run_dir/weights.pt" 1
}
step eval_b3 do_eval_b3
say "disk at end: $(df -h --output=used,avail ~/.openramble/ | tail -1)"
say "finished"
touch ~/ship3.done
