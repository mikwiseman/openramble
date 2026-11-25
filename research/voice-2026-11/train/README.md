# Training pilot: Parakeet Ultra on this Mac, before any server is rented

The whole loop at tiny scale: load Ultra into a trainable PyTorch model, measure the
accuracy the shipped file gets, take real training steps, and turn the result back
into a file the engine runs. Results and the state of every step are in
[STATUS.md](STATUS.md); the numbers behind them are in `results/`.

Nothing here is a weight, an audio file or an environment. Those live in
`~/.openramble/voice/train` (13 GB).

## Setup, once

```
cd research/voice-2026-11/train
source env.sh                                   # paths, caches, six threads

# Python: an unchanged copy of the fork's scripts/envs/parakeet (torch 2.11.0, NeMo at 6967f48f)
mkdir -p $TRAIN_ROOT/env && cp $TCPP_FORK/scripts/envs/parakeet/{pyproject.toml,uv.lock} $TRAIN_ROOT/env/
(cd $TRAIN_ROOT/env && uv sync --frozen --python 3.12)

# The fork's quantizer and command-line recognizer, built outside the fork
cmake -S $TCPP_FORK -B $TCPP_BUILD -DCMAKE_BUILD_TYPE=Release -DTRANSCRIBE_BUILD_TOOLS=ON -DTRANSCRIBE_BUILD_TESTS=OFF
cmake --build $TCPP_BUILD --target transcribe-quantize transcribe-cli -j 6

# asr-bench from this repository, network denied, build products outside the repository
sandbox-exec -p '(version 1) (allow default) (deny network*)' swift build --disable-sandbox \
    --package-path $OPENRAMBLE_REPO/Packages/LocalASR --scratch-path $TRAIN_ROOT/asr-bench-build -c release --product asr-bench

# The two allowed downloads: moondream/parakeet-ultra at the pinned revision, nvidia/parakeet-tdt-0.6b-v3 (.nemo)
$TRAIN_PY fetch.py

# The shipped model, read through a link so nothing is ever written next to it
mkdir -p $TRAIN_ROOT/shipped-link && ln -sf "$HOME/Library/Application Support/OpenRamble/Models/parakeet-ultra-gguf/a1539be1b849ea7463b88343e5277b373d0c4ea9/parakeet-ultra-gguf/parakeet-ultra-Q4_K_M.gguf" $TRAIN_ROOT/shipped-link/
```

Scoring always goes through `score.py`, which imports the scorecard's own `norm` and
`wer_counts`. It needs jiwer 4.0.0, which NeMo's environment cannot hold (NeMo pins
3.1.0), so it runs in a throwaway environment:

```
sc() { uv run --quiet --with jiwer==4.0.0 python score.py "$@"; }
sc wer shipped          # 4.82% English, 5.31% Russian: the stored result of the shipped file
```

In zsh write `"${FILE}:field"`, with braces: `$FILE:global` is read as a modifier.

## The steps

```
# 2  Ultra into a NeMo model: missing and unexpected keys, distance from v3, the speech head
$TRAIN_PY step2_load.py

# 3  The 200 frozen clips in PyTorch, four decodings per clip, on CPU and on MPS
$TRAIN_PY step3_parity.py --device cpu
$TRAIN_PY step3_parity.py --device mps
P=$TRAIN_ROOT/out/step3/pytorch-cpu.jsonl
sc wer shipped "nemo=${P}:nemo" "kestrel=${P}:kestrel"
sc same shipped "kestrel=${P}:kestrel"

# 4  No training: PyTorch -> safetensors -> GGUF -> Q4_K_M, compared with the shipped file byte for byte
$TRAIN_PY step4_roundtrip.py
$TRAIN_PY engine_run.py asr-bench --model-dir $TRAIN_ROOT/out/step4/roundtrip/q4km --out $TRAIN_ROOT/out/step4/asr-bench-roundtrip-q4km.jsonl
sc same shipped "roundtrip=$TRAIN_ROOT/out/step4/asr-bench-roundtrip-q4km.jsonl"
#    and the full-precision file through the engine, which is what PyTorch must equal
$TRAIN_PY engine_run.py asr-bench --model-dir $TRAIN_ROOT/out/step4/roundtrip/parakeet-ultra --out $TRAIN_ROOT/out/step4/asr-bench-roundtrip-f32.jsonl
sc same "engine=$TRAIN_ROOT/out/step4/asr-bench-roundtrip-f32.jsonl" "pytorch=${P}:kestrel"

# 9  Which part drops the second language (run before any training: it decides the recipe)
$TRAIN_PY step9_mixed.py && $TRAIN_PY step9_extra.py && $TRAIN_PY step9_control.py && $TRAIN_PY step9_levels.py
$TRAIN_PY engine_run.py asr-bench --model-dir $TRAIN_ROOT/shipped-link --manifest $TRAIN_ROOT/out/step9/manifest.json --out $TRAIN_ROOT/out/step9/asr-bench-shipped.jsonl
$TRAIN_PY engine_run.py asr-bench --model-dir $TRAIN_ROOT/shipped-link --manifest $TRAIN_ROOT/out/step9/levels-manifest.json --out $TRAIN_ROOT/out/step9/asr-bench-levels.jsonl
uv run --quiet --with jiwer==4.0.0 python step9_score.py --engine $TRAIN_ROOT/out/step9/asr-bench-shipped.jsonl
uv run --quiet --with jiwer==4.0.0 python step9_score.py --rows $TRAIN_ROOT/out/step9/control.jsonl --out results/step9_control.json
uv run --quiet --with jiwer==4.0.0 python step9_score.py --rows $TRAIN_ROOT/out/step9/levels.jsonl --engine $TRAIN_ROOT/out/step9/asr-bench-levels.jsonl --out results/step9_levels.json

# 5  The TDT loss first (NeMo's own does not run without CUDA), then real steps on the whole model.
#    train.py estimates the memory, refuses to start if it will not fit, and stops itself if the Mac
#    runs out. With AdamW the whole model needs 10 GB before any activation, which this Mac did not
#    have free, so the whole-model runs use Adafactor (no per-weight state) and clips up to 12 s.
$TRAIN_PY check_tdt_loss.py
$TRAIN_PY train.py --mode full --device cpu --optimizer adafactor --steps 20 --batch-seconds 12 --max-clip-seconds 12 \
    --eval-train-clips 20 --check-clips 20 --name full-cpu --save-weights
$TRAIN_PY train.py --mode full --device mps --optimizer adafactor --steps 20 --batch-seconds 12 --max-clip-seconds 12 \
    --eval-train-clips 20 --check-clips 20 --name full-mps
#    AdamW as in NVIDIA's config, on the top four encoder blocks, the prediction network and the joint
for device in cpu mps; do
  $TRAIN_PY train.py --mode full --device $device --optimizer adamw --freeze-encoder-below 20 --steps 10 --batch-seconds 12 \
      --max-clip-seconds 12 --eval-train-clips 10 --check-clips 10 --name top4-adamw-$device
done

# 6  The cheaper variants
#    a  encoder frozen, its outputs stored once, prediction network and joint trained (AdamW)
$TRAIN_PY train.py --mode decoder_joint --device cpu --steps 40 --name decoder-joint-cpu
C=$TRAIN_ROOT/out/train/decoder-joint-cpu/encoder-cache.pt
$TRAIN_PY train.py --mode decoder_joint --device mps --steps 40 --cache-from $C --name decoder-joint-mps
#    b  encoder-output matching: the frozen teacher's outputs for clean audio (the same stored outputs),
#       the trainable encoder sees the audio with noise at 5 to 20 dB
$TRAIN_PY train.py --mode distill --teacher cached --cache-from $C --device cpu --optimizer adafactor --steps 12 \
    --batch-seconds 12 --max-clip-seconds 12 --eval-train-clips 10 --check-clips 10 --name distill-cpu
#    (--teacher live keeps a second, frozen copy of the encoder in memory instead: 2.5 GB more, not run here)

# 7  The trained weights as a file the engine runs, against PyTorch with the same weights
$TRAIN_PY step7_export.py --weights $TRAIN_ROOT/out/train/full-cpu/weights.pt --name after-training
S=$TRAIN_ROOT/out/step7/after-training
sc same "pytorch=$S/pytorch.jsonl" "engine_f32=$S/asr-bench-f32.jsonl" --show 3
sc same "pytorch=$S/pytorch.jsonl" "engine_q4km=$S/asr-bench-q4km.jsonl"

# 8  The engine's 8-bit format: what it costs made from full-precision weights, and training through it
$TRAIN_PY step8_eval.py --device mps
E=$TRAIN_ROOT/out/step8
sc wer "full=$E/fleurs-full.jsonl" "rows=$E/fleurs-rows.jsonl" "rows+256=$E/fleurs-rows+256.jsonl" "rows+frame=$E/fleurs-rows+frame.jsonl"
$TRAIN_PY train.py --mode full --device cpu --optimizer adamw --freeze-encoder-below 20 --fake-quant --steps 10 --batch-seconds 12 \
    --max-clip-seconds 12 --eval-train-clips 10 --check-clips 10 --name top4-fakequant-cpu
```

The training runs use 150 of the 200 frozen clips to train and the other 50 to check.
**They test mechanics only and say nothing about accuracy.**

## What each file is

| File | What it does |
|---|---|
| `env.sh` | Paths, caches inside the pilot folder, six threads |
| `fetch.py` | The two allowed downloads, pinned by revision |
| `ultra.py` | Ultra as a NeMo model, kestrel's subsampler masks, greedy TDT with both symbol budgets, export to safetensors, GGUF and Q4_K_M |
| `tdt_loss.py`, `check_tdt_loss.py` | The TDT loss in plain PyTorch for any device, checked against NeMo's reference |
| `train.py` | Training steps: whole model, prediction network and joint on cached encoder outputs, encoder-output matching |
| `fake_quant.py`, `step8_eval.py` | The engine's 8-bit rows and activations as arithmetic PyTorch trains through |
| `engine_run.py` | The same clips through `asr-bench serve` or the fork's `transcribe-cli` |
| `score.py`, `step9_score.py` | The scorecard's normalization and WER, imported |
| `gguf_diff.py` | Two GGUF files compared key by key and tensor by tensor |
| `step2_load.py` … `step9_*.py` | One script per step of the brief |
