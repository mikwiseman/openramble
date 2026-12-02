#!/bin/bash
# Ship 2 (Two-Stage Best-in-Class: Stage A Clean/Mild RU+CS -> Stage B Live-Distill Crowd+Silence)
#
#   setsid bash ~/ship2_two_stage.sh > ~/ship2_ts.log 2>&1 < /dev/null &
#
# Stage A (ship2-stageA): --mode full, clean/mild aug ONLY, GigaAM-v4 RU with ultra_diff draw_more
#                         + fleurs-train-ru + EN + 23 EU + joined=0.20 (gap<=8 dB).
#                         Pauses cleanly after 75m pilot (eval_stageA_p1) unless RUN_STAGEA_FULL=1.
# Stage B (ship2-stageB): --mode distill --teacher live --init-weights STAGEA_WEIGHTS
#                         --empty-loss-weight 0.025 with crowd=0.60, crowd_extend=0.50,
#                         empty=0.055, empty_crowd_talkers=[3,8], empty_crowd_drr=[-30,-10],
#                         empty_band=False, joined=0.15 (gap<=8 dB).
#                         Runs only when RUN_STAGEB=1.
set -euo pipefail

STAGEA_STEPS="${STAGEA_STEPS:-7000}"
STAGEA_LR="${STAGEA_LR:-2.0e-5}"
STAGEA_P1_MIN="${STAGEA_P1_MIN:-75}"
STAGEB_STEPS="${STAGEB_STEPS:-12000}"
STAGEB_LR="${STAGEB_LR:-3.0e-5}"
STAGEB_EMPTY_LOSS="${STAGEB_EMPTY_LOSS:-0.025}"
STAGEB_EMPTY_SHARE="${STAGEB_EMPTY_SHARE:-0.055}"
BATCH_SECONDS="${BATCH_SECONDS:-480}"

status=~/ship2_ts.status
marks=~/ship2_ts.marks
mkdir -p "$marks"
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$status"; }

step() {
  local name="$1"; shift
  if [ -e "$marks/$name.ok" ]; then say "$name: done before"; return 0; fi
  local started=$SECONDS
  say "$name: started"
  set +e
  "$@" > ~/ship2_ts-"$name".log 2>&1
  local code=$?
  set -e
  local minutes=$(( (SECONDS - started) / 60 ))
  if [ $code -eq 0 ]; then
    touch "$marks/$name.ok"
    say "$name: ok in ${minutes}m ($((SECONDS - started))s)"
  else
    say "$name: FAILED exit=$code after ${minutes}m (see ~/ship2_ts-$name.log)"
  fi
  return $code
}

[ -r ~/.cache/huggingface/token ] && export HF_TOKEN="$(cat ~/.cache/huggingface/token)"
export TRAIN_THREADS="${TRAIN_THREADS:-4}"
export OMP_WAIT_POLICY="${OMP_WAIT_POLICY:-passive}"
export PATH="$HOME/.local/bin:$PATH"
train=~/Documents/Code/openramble/research/voice-2026-11/train

# 1. Build fleurs-train-ru manifest from already-fetched fleurs/data/ru_ru/train.tsv
do_build_fleurs_ru() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  if [ ! -e "$M/fleurs-train-ru/fleurs-train-ru.jsonl" ]; then
    "$TRAIN_PY" -m data.build fleurs-train --root "$DATA_ROOT/fleurs/data" --languages ru_ru --out "$M/fleurs-train-ru"
  fi
  wc -l "$M/fleurs-train-ru/"*.jsonl
}
step build_fleurs_ru do_build_fleurs_ru

# 2. Assemble Stage A mix (clean/mild aug + ultra_diff draw_more + fleurs-train-ru + joined=0.20)
do_assemble_stageA() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" <<'PY'
import json, os, re, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows, write_rows

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
mix_dir = M / "ship2-stageA"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

ru_src = TRAIN_ROOT / "labels/yodas-granary-ru/train.jsonl"
assert ru_src.exists(), f"missing {ru_src}"

# Upweight Russian clips where Ultra errs against GigaAM-v4 (draw_more: per=0.05, max=4, dur>=1.5s)
# and give >=2 copies to verified Latin-in-Russian clips so code-switching tech terms stick.
weighted_rows = []
raw_n = 0
raw_h = 0.0
lat_n = 0
for r in read_rows(ru_src):
    raw_n += 1
    dur = float(r["duration"])
    raw_h += dur / 3600.0
    ud = float(r.get("ultra_diff") or 0.0)
    has_lat = bool(re.search(r"[A-Za-z]{2,}", r.get("text", "")))
    if has_lat:
        lat_n += 1
    if dur < 1.5:
        c = 1
    else:
        c = min(4, 1 + int(ud / 0.05))
        if has_lat and c < 2:
            c = 2
    for _ in range(c):
        weighted_rows.append(r)

ru_weighted = mix_dir / "yodas-granary-ru-weighted.jsonl"
write_rows(ru_weighted, weighted_rows)
w_h = sum(float(r["duration"]) for r in weighted_rows) / 3600.0
print(f"Russian weighted: {raw_n} unique ({raw_h:.1f}h, {lat_n} Latin) -> {len(weighted_rows)} rows ({w_h:.1f}h)")

stats = {"yodas-granary-ru": (w_h, len(weighted_rows))}

sources_files = []
for d in (M / "fleurs-train-ru", M / "librispeech", M / "yodas-granary-en", M / "fleurs-train"):
    for f in manifest_files(d):
        sources_files.append((f"{d.name}__{f.name}", f))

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

en_srcs = [s for s in ("librispeech", "yodas-granary-en") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s != "fleurs-train-ru")
assert "fleurs-train-ru" in stats and en_srcs and len(eu_srcs) >= 20, f"missing sources: {list(stats)}"

# Hour shares: 52% GigaAM-v4 weighted RU + 4% clean read fleurs-train-ru (=56% RU), 29% EN, 15% 23 EU
hour_share = {"yodas-granary-ru": 0.52, "fleurs-train-ru": 0.04}
en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.29 * stats[s][0] / en_h
for s in eu_srcs:
    hour_share[s] = 0.15 / len(eu_srcs)

raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

# LIGHT augmentation ONLY so --mode full gets crystal-clear Russian & CS TDT gradients
loader_cfg = {
    "shares": row_shares,
    "joined": 0.20,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": 0.0,
    "max_seconds": 40.0,
    "workers": 8,
    "buffer_size": 20000,
    "corrupt": {
        "room": 0.20,
        "voice": 0.0,
        "crowd": 0.0,
        "noise": 0.25,
        "noise_snr": [5.0, 25.0],
        "band": 0.05,
        "clip": 0.02,
        "level": 0.50,
        "level_db": [-55.0, -15.0],
        "noise_dir": str(DATA_ROOT / "musan/musan/noise"),
        "rir_dir": str(DATA_ROOT / "rirs-noises/RIRS_NOISES/simulated_rirs"),
    },
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'}: RU=56% (52% GigaAM-v4 weighted + 4% FLEURS-RU), EN=29%, 23 EU=15%, joined=0.20")

from data.loader import Loader
ldr = Loader(mix_dir, seed=0, batch_seconds=120, pairs=False)
it = iter(ldr.batches())
for i in range(3):
    b = next(it)
    print(f"  smoke batch {i}: B={len(b['audio_lens'])} max_s={b['audio'].shape[1]/16000:.1f}s kinds={set(b['kinds'])}")
PY
}
step assemble_stageA do_assemble_stageA

STAGEA_ARGS=(
  --mode full
  --data-manifest "$HOME/.openramble/voice/train/manifests/ship2-stageA"
  --device cuda --autocast bf16
  --optimizer adamw --freeze-subsampler
  --lr "$STAGEA_LR" --warmup-steps 300 --schedule cosine --lr-floor 0.1
  --batch-seconds "$BATCH_SECONDS" --steps "$STAGEA_STEPS"
  --checkpoint-every 1000 --keep-checkpoints 6
  --save-weights --eval-train-clips 10 --check-clips 10
  --name ship2-stageA
)

# 3. Stage A Checkpoint 1 Pilot (75 min, ~$1.75)
do_train_stageA_p1() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${STAGEA_ARGS[@]}" --max-minutes "$STAGEA_P1_MIN"
}
step train_stageA_p1 do_train_stageA_p1

# 4. Stage A Pilot Audit (RU 6 sets + FLEURS EN/RU + step9/step9_levels + SVQ clean)
do_eval_stageA_p1() {
  cd "$train" && source env.sh
  local w="$TRAIN_ROOT/out/train/ship2-stageA/weights.pt"
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  local SVQ="$HOME/.openramble/voice/boards/svq/inputs.json"
  bash server/eval.sh --weights "$w" --name ship2-stageA-p1 \
    "$RU:ruls_gate" "$RU:golos_farfield_gate" "$RU:golos_crowd_gate" "$RU:sova_devices_gate" \
    "$RU:openstt_youtube" "$RU:openstt_calls" \
    "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl" \
    "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl" \
    "$TRAIN_ROOT/trials/sets/step9.json" \
    "$TRAIN_ROOT/trials/sets/step9_levels.json" \
    "$SVQ:en_clean_gate" "$SVQ:ru_clean_gate"
}
step eval_stageA_p1 do_eval_stageA_p1
touch ~/ship2_stageA_p1.done

if [ "${RUN_STAGEA_FULL:-0}" != "1" ]; then
  say "STAGE A PILOT COMPLETE: pausing for audit (set RUN_STAGEA_FULL=1 to finish Stage A)"
  exit 0
fi

# 5. Stage A Full Finish (resume exact cosine to STAGEA_STEPS + avg last 4 checkpoints)
do_train_stageA_full() {
  cd "$train" && source env.sh
  "$TRAIN_PY" train.py "${STAGEA_ARGS[@]}" --resume "$TRAIN_ROOT/out/train/ship2-stageA"
}
step train_stageA_full do_train_stageA_full

do_eval_stageA_final() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/ship2-stageA"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Stage A averaging:", [p.parent.name for p in paths])
base = torch.load(run_dir / "weights.pt", map_location="cpu", weights_only=True)
avg = averaged(paths)
base.update(avg)
torch.save(base, run_dir / "avg-last4.pt")
PY
  local RU="$HOME/.openramble/voice/boards/ru/inputs.json"
  local SVQ="$HOME/.openramble/voice/boards/svq/inputs.json"
  for tag_w in "ship2-stageA-final:$run_dir/weights.pt" "ship2-stageA-avg4:$run_dir/avg-last4.pt"; do
    tag="${tag_w%%:*}"
    w="${tag_w#*:}"
    bash server/eval.sh --weights "$w" --name "$tag" \
      "$RU:ruls_gate" "$RU:golos_farfield_gate" "$RU:golos_crowd_gate" "$RU:sova_devices_gate" \
      "$RU:openstt_youtube" "$RU:openstt_calls" \
      "$TRAIN_ROOT/trials/sets/fleurs_gate.json" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-en.jsonl" \
      "$TRAIN_ROOT/manifests/fleurs-dev/fleurs-dev-ru.jsonl" \
      "$TRAIN_ROOT/trials/sets/step9.json" \
      "$TRAIN_ROOT/trials/sets/step9_levels.json" \
      "$SVQ:en_clean_gate" "$SVQ:ru_clean_gate"
  done
}
step eval_stageA_final do_eval_stageA_final
touch ~/ship2_stageA_final.done

if [ "${RUN_STAGEB:-0}" != "1" ]; then
  say "STAGE A FINAL COMPLETE: pausing for audit (set RUN_STAGEB=1 STAGEA_WEIGHTS=... to run Stage B)"
  exit 0
fi

# 6. Assemble Stage B mix (live distill from Stage A: crowd + extended pauses + solo-safe empty + joined)
do_assemble_stageB() {
  cd "$train" && source env.sh
  DATA_ROOT="${DATA_ROOT:-$TRAIN_ROOT/data}"
  M="$TRAIN_ROOT/manifests"
  "$TRAIN_PY" - "$M" "$DATA_ROOT" "$TRAIN_ROOT" "$STAGEB_EMPTY_SHARE" <<'PY'
import json, os, sys
from pathlib import Path
from data.manifest import manifest_files, read_rows

M, DATA_ROOT, TRAIN_ROOT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
empty_share = float(sys.argv[4])

mix_dir = M / "ship2-stageB"
if mix_dir.exists():
    for p in mix_dir.iterdir():
        p.unlink()
mix_dir.mkdir(parents=True, exist_ok=True)

ru_src = TRAIN_ROOT / "labels/yodas-granary-ru/train.jsonl"
sources_files = [("yodas-granary-ru", ru_src)]
for d in (M / "fleurs-train-ru", M / "librispeech", M / "yodas-granary-en", M / "fleurs-train"):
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

en_srcs = [s for s in ("librispeech", "yodas-granary-en") if s in stats]
eu_srcs = sorted(s for s in stats if s.startswith("fleurs-train-") and s != "fleurs-train-ru")

hour_share = {"yodas-granary-ru": 0.42, "fleurs-train-ru": 0.03}
en_h = sum(stats[s][0] for s in en_srcs)
for s in en_srcs:
    hour_share[s] = 0.40 * stats[s][0] / en_h
for s in eu_srcs:
    hour_share[s] = 0.15 / len(eu_srcs)

raw_rows = {s: hour_share[s] / (stats[s][0] * 3600.0 / stats[s][1]) for s in hour_share}
tot_rows = sum(raw_rows.values())
row_shares = {s: round(v / tot_rows, 6) for s, v in sorted(raw_rows.items())}

loader_cfg = {
    "shares": row_shares,
    "joined": 0.15,
    "joined_level_gap_db": 8.0,
    "cut": 0.0,
    "empty": empty_share,
    "max_seconds": 40.0,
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
}
(mix_dir / "loader.json").write_text(json.dumps(loader_cfg, indent=1) + "\n")
print(f"Wrote {mix_dir / 'loader.json'} (Stage B distill, empty={empty_share}, solo-speaker-safe)")
PY
}
step assemble_stageB do_assemble_stageB

# 7. Stage B Live Distillation from Stage A (dense per-frame crowd/pause + solo-safe empty loss)
do_train_stageB() {
  cd "$train" && source env.sh
  local init_w="${STAGEA_WEIGHTS:-$TRAIN_ROOT/out/train/ship2-stageA/avg-last4.pt}"
  [ -r "$init_w" ] || { echo "missing STAGEA_WEIGHTS: $init_w" >&2; return 1; }
  "$TRAIN_PY" train.py \
    --mode distill --teacher live --init-weights "$init_w" \
    --empty-loss-weight "$STAGEB_EMPTY_LOSS" \
    --data-manifest "$HOME/.openramble/voice/train/manifests/ship2-stageB" \
    --device cuda --autocast bf16 \
    --optimizer adamw --freeze-subsampler \
    --lr "$STAGEB_LR" --warmup-steps 300 --schedule cosine --lr-floor 0.1 \
    --batch-seconds "$BATCH_SECONDS" --steps "$STAGEB_STEPS" \
    --checkpoint-every 2000 --keep-checkpoints 6 \
    --save-weights --eval-train-clips 10 --check-clips 10 \
    --name ship2-stageB
}
step train_stageB do_train_stageB

# 8. Stage B Full 6-Axis Audit (final + avg4 merged with Stage A frozen head)
do_eval_stageB() {
  cd "$train" && source env.sh
  local run_dir="$TRAIN_ROOT/out/train/ship2-stageB"
  "$TRAIN_PY" - "$run_dir" <<'PY'
import sys, torch
from pathlib import Path
from average import averaged
run_dir = Path(sys.argv[1])
found = sorted((run_dir / "checkpoints").glob("step-*/weights.pt"))
k = min(4, len(found))
assert k >= 1
paths = found[-k:]
print("Stage B averaging encoder checkpoints:", [p.parent.name for p in paths])
base = torch.load(run_dir / "weights.pt", map_location="cpu", weights_only=True)
avg = averaged(paths)
base.update(avg)
torch.save(base, run_dir / "avg-last4.pt")
PY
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
  for tag_w in "ship2-stageB-final:$run_dir/weights.pt" "ship2-stageB-avg4:$run_dir/avg-last4.pt"; do
    tag="${tag_w%%:*}"
    w="${tag_w#*:}"
    bash server/eval.sh --weights "$w" --name "$tag" "${SETS[@]}"
    uv run --quiet --with jiwer==4.0.0 python trials/measure.py "$TRAIN_ROOT/server/eval/$tag" \
      crowd:gate_after15 crowd:gate_after10 crowd:gate_before15 crowd:gate_only_babble4 \
      crowd:gate_only_far1 crowd:gate_cross5 crowd:gate_far1_5 crowd:gate_babble4_5
  done
}
step eval_stageB do_eval_stageB
say "SHIP 2 TWO-STAGE COMPLETE!"
touch ~/ship2_stageB.done
