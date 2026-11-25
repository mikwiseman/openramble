# Status of the training pilot

Run on 25 November 2026 on the M4 Pro (24 GB) while it was in use. Commands are in
[README.md](README.md); they assume `source env.sh` in this folder. Everything
outside the repository is in `~/.openramble/voice/train`. The numbers are in
`results/`.

| Step | State | Evidence |
|---|---|---|
| 1 Environment | pass | Python 3.12.9, torch 2.11.0, NeMo 2.8.0rc0 at commit 6967f48fda2a776a68bbaed6a71d7fea78ccc3f6, numba 0.65.0, from an unchanged copy of the fork's `scripts/envs/parakeet` lock (`uv sync --frozen`, 29 s) |
| 2 Load Ultra as a trainable model | pass | 723 of the NeMo model's 725 tensors filled by name. Missing 2: `preprocessor.featurizer.fb`, `preprocessor.featurizer.window` (NeMo computes them). Unexpected 6: `vad_head.{proj,ctx,out}.{weight,bias}`. No shape mismatch. v3's own checkpoint loads into the same skeleton strictly |
| 3 Accuracy parity | pass | PyTorch on CPU and on MPS: English 5.10%, Russian 5.31%. The engine with the same full-precision weights: 5.10% and 5.31%, the same words on 200 of 200 clips. The shipped Q4_K_M file: 4.82% and 5.31%; it differs from full precision on 38 clips, in the engine exactly as in PyTorch |
| 4 Round trip, no training | pass | All 703 tensors of the Q4_K_M file made here are byte-identical to the shipped file's. asr-bench: 200 of 200 transcripts identical character for character, 4.82% and 5.31% |
| 9 Which part drops the second language | pass | The encoder's view of the whole clip, not the predictor. English word errors: whole clip 59.2%, predictor reset at the pause 50.9%, each utterance alone 4.0%, separate encoder passes with one decode across both 4.0%. Most of the loss is a loudness gap between the two recordings: at one level the whole clip gives 18.4% |
| 5 Training, full model | pass on CPU and MPS, with workarounds | All 627,008,134 values, 20 steps of one clip up to 12 s. CPU: loss with dropout off 0.339 to 0.244 (20 training clips), 0.411 to 0.283 (20 check clips); 3.7 s per step, 2.3 hours of audio per hour, 10.8 GB. MPS: 0.339 to 0.255 and 0.411 to 0.300; 1.6 s per step, 5.4 hours of audio per hour, 13.4 GB. On both, a gradient in every tensor of the subsampler (12), the encoder blocks (624), the prediction network (9) and the joint (6). The optimizer is Adafactor, because AdamW's state did not fit this Mac (problem 3); AdamW itself ran on the top four encoder blocks with the prediction network and the joint |
| 6 Training, cheaper variants | pass | (a) Encoder frozen, outputs stored once (140 s, 106 MB for 200 clips), prediction network and joint with AdamW: CPU 0.72 s per step, 33 hours of audio per hour; MPS 0.40 s, 60 hours per hour. (b) Encoder-output matching with noise on CPU: 5.1 s per step, 1.7 hours of audio per hour, with the teacher's outputs stored; a live second copy of the encoder as teacher gives the same distance to eight digits and ran with a student of the top twelve blocks |
| 7 Export after training | pass | Trained weights to a 2.51 GB GGUF and a 486 MB Q4_K_M in 26 s. On 20 check clips the engine with the full-precision file and PyTorch agree on 20 of 20, the Q4_K_M file on 17 of 20 |
| 8 Eight-bit weights in the loop | pass (analysis and a small test) | The format is written out in `fake_quant.py`. Made from full-precision weights it costs no words on the 200 clips: 5.05% and 5.26% against 5.10% and 5.31%. Training steps run through it |

Steps 5 and 6 use 150 of the 200 frozen clips to train and 50 to check. **Their
numbers test mechanics and say nothing about accuracy.**

## Step 2: the speech head

`vad_head` is three small 1-D convolutions (213,377 values) on the output of the
encoder's subsampler: 1,024 to 128 channels, a 5-frame context, then one output and
a sigmoid, one speech probability per 80 ms. The engine reads it only to cut audio
longer than 30 seconds at pauses. It is not part of NeMo's model. The pilot attaches
it as a frozen module, so its six tensors are in the model's `state_dict` and ride
through export; after training they are byte-identical in the GGUF.

Its input is the subsampler's output, so its answers stay exactly the same only
while `encoder.pre_encode` is not trained (`train.py --freeze-subsampler`). With the
subsampler trained for 20 steps the probabilities moved by 0.0014 on average and
0.043 at most, and 2 of 1,278 frame decisions flipped.

Also found: Ultra differs from v3 by 0.2% of the weights' size in the encoder, 0.04%
in the prediction network and 0.2% in the joint, and its 48 BatchNorm running
statistics are bit-identical to v3's. Moondream trained every part and kept the
BatchNorm statistics frozen. The pilot does the same.

## Step 3: what makes NeMo differ, and how to match

| Compared on the 200 clips | Identical after normalization |
|---|---|
| Shipped file, stored transcripts, against asr-bench today | 200 |
| Engine, full-precision file, Metal against CPU | 200 |
| Engine, full precision, against PyTorch with kestrel's subsampler masks | 200 (CPU and MPS) |
| Engine, full precision, against PyTorch with NeMo's own masks | 198 |
| NeMo's per-frame symbol cap against kestrel's global budget | 200 |
| Shipped Q4_K_M against full precision (engine or PyTorch) | 162 |

- **The length masking is the setting that matters.** NeMo zeroes the padded tail
  before every layer of the subsampler; kestrel zeroes it once after each strided
  convolution. The encoder's output changes on 64 of the 200 clips (those whose
  count of valid mel frames is 4 more than a multiple of 8) and two transcripts
  change. `ultra.kestrel_masking` reproduces kestrel's placement; with it PyTorch
  and the engine agree on every clip. A padded batch gives the same output as each
  clip alone (largest difference 2.5e-6).
- **The global symbol budget changes nothing** on these clips.
- The engine leaves the unknown token out of its text and collapses the spaces;
  `ultra.text_of` does the same, and then the texts are equal character for
  character on 200 of 200 clips.
- The 0.28 points of English between 4.82% and 5.10% are 4-bit weights, not
  PyTorch: the engine itself reads 5.10% from the full-precision file.

Speed of the encoder alone, one clip at a time: 16 times real time on CPU with six
threads, 68 times on MPS.

## Step 9: which part drops the second language

Forty clips, each one Russian and one English utterance of the frozen set with
0.5 s of digital silence between (`results/step9_pairs.json` lists them). English
word errors, and the share of English reference words found in the output:

| | Russian first | English first | Both | Clips that lose over half of English |
|---|---|---|---|---|
| a whole clip, one decode | 74.6%, kept 26% | 43.3%, kept 57% | 59.2%, kept 41% | 22 of 40 |
| b one encoder pass, halves decoded apart | 58.3% | 43.3% | 50.9%, kept 50% | 18 of 40 |
| c one encoder pass, predictor reset at the pause | 58.3% | 43.3% | 50.9%, kept 50% | 18 of 40 |
| d each utterance alone | 5.5% | 2.4% | 4.0%, kept 96% | 0 of 40 |
| e separate encoder passes, one decode across both | 5.5% | 2.4% | 4.0%, kept 96% | 0 of 40 |
| shipped file through asr-bench, whole clip | kept 41% | kept 81% | kept 61% | 14 of 40 |

Russian stays between 4% and 10% in every row and loses over half in at most 1 clip.

**Reading.** b and c are close to a and far from d, so the encoder's view of the
whole clip is the cause. e equals d: a predictor that carries the Russian history
loses nothing when each utterance had its own encoder pass. A reset at pauses in the
decoding loop recovers a quarter of the loss when English comes second and nothing
when it comes first. English is dropped in both orders, mostly as silence: 12 of 20
English halves came back with no words when Russian was first.

Three more measurements narrow it down:

- **It needs the change of language.** The same construction with two English or
  two Russian recordings loses nothing: 6.0% and 4.0% for the whole clip against
  6.3% and 3.2% alone, 0 of 40 clips. The quieter of the two keeps 94% of its words
  even with a gap of 20 to 39 dB.
- **It is mostly loudness.** In the frozen set English is 16 dB quieter than
  Russian on average (-53.6 against -37.4 dBFS). English that is 6 dB or more
  quieter than the Russian beside it keeps 25% of its words (29 utterances); within
  6 dB it keeps 95% (4). With every utterance scaled to -30 dBFS before joining,
  whole-clip English errors fall from 59.2% to 18.4%, the reset gives 16.3%, and the
  shipped file keeps 84% of English words instead of 61% (5 clips of 40 still lose
  over half).
- **The pause length matters little.** Whole-clip English errors: 57.5% at 0.25 s,
  59.2% at 0.5 s, 52.1% at 1.0 s.

The encoder's output for an English utterance changes a great deal when Russian
follows it (cosine similarity to its own output alone 0.64 where English was lost,
0.76 where it was kept); for a Russian utterance followed by English it barely
changes (0.96).

What follows for the recipe: training only the prediction network and the joint on a
frozen encoder is unlikely to fix this. Two fixes need no training: give each piece
between pauses its own encoder pass, and bring the pieces to one level first. The
alternating-FLEURS test measures level as much as language until its utterances are
levelled. Mixed clips made for training need level gaps between the languages, and
the encoder has to train on them.

## Measured speeds

| What | Device | Batch | Seconds per step | Hours of audio per hour | Peak memory |
|---|---|---|---|---|---|
| Encoder alone, no training (step 3) | CPU, 6 threads | 1 clip | | 16 | 7.1 GB while loading |
| Encoder alone, no training (step 3) | MPS | 1 clip | | 68 | 4.8 GB |
| Whole model, TDT loss, Adafactor | CPU | 1 clip up to 12 s (8.7 s mean) | 3.7 | 2.3 | 10.8 GB |
| Whole model, TDT loss, Adafactor | MPS | the same | 1.6 | 5.4 | 13.4 GB |
| Top four encoder blocks, prediction network, joint, AdamW | CPU | 1 clip up to 12 s | 1.6 | 5.5 | 7.1 GB |
| The same | MPS | the same | 0.64 | 13.5 | 9.4 GB |
| The same through the 8-bit format | CPU | 1 clip up to 12 s | 2.6 | 3.4 | 6.9 GB |
| Prediction network and joint on stored encoder outputs, AdamW | CPU | up to 30 s (2.2 clips, 24 s mean) | 0.72 | 33 | 13.0 GB |
| The same | MPS | the same | 0.40 | 60 | 12.8 GB |
| Storing the encoder outputs | CPU | 1 clip | | 15 | 106 MB on disk for 34 minutes of audio |
| Encoder-output matching, teacher's outputs stored, whole encoder trained, Adafactor | CPU | 1 clip up to 12 s (8.9 s mean) | 5.1 | 1.7 | 7.3 GB |
| Encoder-output matching, live teacher copy, top twelve blocks trained, Adafactor | CPU | the same | 5.6 | 1.6 | 7.9 GB |
| TDT loss and its backward pass alone, 4 clips, 150 frames, 50 tokens | CPU / MPS | 1.0 GB of logits | 0.19 / 0.21 | | |

The Mac was short of memory throughout (5 to 9 GB available, 30 to 40 GB of swap
used by other applications) and another session was running asr-bench, so these are
floors, not what an idle Mac would do.

## Problems found, and what was done

1. **NeMo's TDT loss does not run without CUDA.** `loss_name: tdt` raises "TDT is
   not yet implemented for non CUDA computation"; `tdt_pytorch` raises "Torch not
   compiled with CUDA enabled" because it calls `.cuda()` inside its loop.
   `tdt_loss.py` is the same loss in plain PyTorch for any device. Against NeMo's
   reference (its `.cuda()` calls neutralised) the values agree to 6e-6 and the
   gradients to 5e-6, and a finite-difference check passes.
2. **The loss's way back was the memory hog.** Plain autograd kept several copies
   of the joint's output on the way back; training the prediction network and joint
   with batches of up to 30 s of audio took the process to 17.5 GB. The backward
   step is now written by hand and makes one copy: 13.0 GB for the same run, twice
   the speed (0.72 s per step against 1.52 s), and for the loss alone 0.19 s against
   1.27 s on CPU. The gradients are the same to 1e-7.
3. **Whole-model AdamW does not fit this Mac while it is in use.** Weights,
   gradients and AdamW's two moments are 10.0 GB before any activation, and the Mac
   had 5 to 9 GB available. The first attempts swapped: on CPU the optimizer step
   alone took 5 to 7 s, on MPS no step finished in 3.5 minutes. `train.py` now
   estimates the memory, refuses to start if it will not fit, and stops itself if
   the Mac runs out. The whole-model runs use Adafactor, which keeps no per-weight
   state, and clips up to 12 s. AdamW with NVIDIA's settings is shown on the
   prediction network and joint, and on the top four encoder blocks.
4. **MPS keeps freed buffers.** With batches of changing shape it held 11 GB of
   wired memory, steps went from 0.7 s to 16 s, and one whole-model step took 123 s.
   `torch.mps.empty_cache()` after every step and every evaluation batch fixes it.
   No operator was missing on MPS and no CPU fallback was switched on: the whole
   forward and backward pass ran there. Only the loss's dynamic programme runs on
   the CPU, by design, in float64, which MPS does not have. Adafactor's own step is
   slow on MPS (0.85 s of a 1.6 s step).
5. **NeMo's subsampler masks are not kestrel's** (step 3). Use `ultra.kestrel_masking`.
6. **The converter picks its profile from the output folder's name** and needs the
   six `vad_head` tensors. The GGUF must be written to `<somewhere>/parakeet-ultra/`,
   and the head must be in the exported file.
7. **Ultra's matrices are half precision at rest** (356 of 729 tensors). They are
   widened to float32 on load, exactly, and trained weights are exported in float32.
8. **Scoring needs jiwer 4.0.0 and NeMo pins 3.1.0.** `score.py` runs in its own
   throwaway environment and imports the scorecard's `norm` and `wer_counts`.
9. **SpecAugment as configured hides up to half of a short clip** (ten time masks of
   5% each), so the training-mode loss jumps between 0.03 and 1.6 from clip to clip.
   The loss is judged with dropout and masking off, on fixed clips.
10. **The frozen FLEURS set has a 16 dB level gap between English and Russian**
    (step 9), which the mixed-language tests built from it inherit.
11. **Transformers in this environment is 4.57.6, which has `ParakeetForCTC` but no
    `ParakeetForTDT`.** Loading Ultra natively needs a newer Transformers, outside
    what this task was allowed to download, so that path was not tried.
12. **Encoder-output matching with a live teacher and the whole encoder as student did not fit**: 5.9 GB
    beyond the loaded weights against 6.2 GB available, so `train.py` refused. It ran with the
    teacher's outputs stored (the same numbers, since the teacher is frozen and hears clean
    audio) and with a live teacher and a twelve-block student.
13. Small ones: in zsh `$P:global` is a modifier, write `"${P}:global"`; the fork's
    `transcribe-cli --batch-jsonl` prints a header line first; `asr-bench` wants a
    folder with exactly one GGUF file; encoder outputs stored for training hold valid
    frames only, one fewer than a fresh pass returns for some lengths.

## Step 8: the engine's 8-bit format

From `engine/src/ore_r8.c` and `ore_model_prepare_r8` at commit ea1dfdf5 (branch
`claude/engine-notes-m4`) and ledger E1, K9, E3. `fake_quant.py` is the same
arithmetic with a straight-through gradient.

- **Weights.** For each output row `i` of a matrix: `scale[i] = max|W[i,:]| / 127`,
  `q = clip(round_half_even(W[i,:] / scale[i]), -127, 127)`, and the product uses
  `scale[i] * q`. Symmetric, no zero point, one scale per row.
- **Which layers.** In each of the 24 encoder blocks the ten matrices the shipped
  file stores as Q4_K or F16 with a multiple of 256 inputs and of 16 outputs:
  `feed_forward1.linear1/2`, `feed_forward2.linear1/2`, `self_attn.linear_q/k/v/pos`,
  `conv.pointwise_conv1/2`. 240 tensors, 578,813,952 of the model's 627,221,511
  values. Not `self_attn.linear_out` (stored as Q8_0, 32 values per scale), not the
  subsampler, the depthwise convolutions, the norms, the biases, the prediction
  network or the joint.
- **Activations.** The input of each of those products is 8-bit as well, one scale
  per frame over a block of columns: 256 columns in the accurate kernel, the whole
  frame in the fast one. Training that should make the fast kernel safe has to
  round the activations too (`attach(model, activations="frame")`).
- **The file.** The engine builds its rows from what the file holds, and the shipped
  file holds 4-bit weights. A model trained through the 8-bit format must be stored
  so the rows come back exactly: E1's converter does it with Q8_0 blocks that all
  carry the row's scale in half precision, about one byte per weight (740 MB).
  `fake_quant.row_quant(half_scale=True)` rounds the scale the same way.

Small test, no training, 200 clips, rows made from full-precision weights (E1 could
only make them from the 4-bit file):

| | English | Russian | Transcripts identical to full precision |
|---|---|---|---|
| Full precision | 5.10% | 5.31% | |
| 8-bit rows | 5.05% | 5.26% | 196 of 200 |
| 8-bit rows, activations per 256 columns | 5.05% | 5.31% | 186 of 200 |
| 8-bit rows, activations per frame | 5.05% | 5.31% | 171 of 200 |

The rows move the weights by 0.87% of their size in the middle tensor (0.86% in
E1). Training steps through the format: ten AdamW steps on the top four
encoder blocks, the prediction network and the joint, with all 240 matrices rounded
in the forward pass, took the loss from 0.3094 to 0.3046 on 10 training clips at
2.6 s per step (1.6 s without the rounding). The gradient reaches the
full-precision weights through the rounding: all 104 trainable encoder tensors had one.

## For the rented server

What must be different there:

1. **torch.** `uv sync --frozen` on Linux installs torch 2.11.0+cu129 from the same
   lock; the driver on the server must support CUDA 12.9.
2. **Optimizer.** AdamW with NVIDIA's settings (lr 1e-5, betas 0.9 and 0.98, weight
   decay 1e-3): 10 GB for the weights, gradients and moments, which any 24 GB card
   holds. Adafactor was this Mac's workaround only.
3. **Loss.** Run `check_tdt_loss.py` first. With CUDA it also compares `tdt_loss.py`
   with NeMo's numba loss. The lock has numba 0.65.0 and no `numba-cuda` package, so
   NeMo's loss may fail there for want of the CUDA compiler library; `tdt_loss.py`
   needs none of it. On a GPU pass `dp_device=None` to keep the dynamic programme on
   the card, and time both.
4. **Mixed precision.** bfloat16 autocast for the encoder; cast the joint's output
   to float32 before the loss. BatchNorm statistics stay frozen. Not tried here.
5. **The joint's memory.** Its output is batch x frames x tokens x 8,198 floats:
   1.0 GB for four 12 s clips, and the gradient is as large again. Build batches by a
   bound on frames x tokens (Lhotse's bucketing with a quadratic duration), and split
   the joint and loss over the batch if a batch is still too large.
6. **Data.** Lhotse 1.32.2 is in the environment: shards, dynamic bucketing by
   duration, workers, noise mixed in on the fly. This pilot reads 150 WAV files in a
   Python list, which measures nothing about loading. Mixed-language clips need
   level gaps between the languages (step 9).
7. **Masks, speech head.** Train with `ultra.kestrel_masking` (the default in
   `train.py`). Freeze the subsampler (`--freeze-subsampler`) or check the speech
   head afterwards.
8. **Evaluation.** PyTorch equals the engine's full-precision result, so word
   errors measured on the server are the engine's. The Q4_K_M file differs on about
   one clip in five, so the gate runs on the quantized file, on this Mac:
   `asr-bench` is Swift and Metal. Copy the 2.5 GB safetensors back, then
   `step7_export.py`.
9. **Threads.** `env.sh` caps everything at six for this Mac; lift it.

Framework: NeMo's model classes with this folder's plain PyTorch loop and loss, and
Lhotse for data. That path is proven end to end here: PyTorch equals the engine on
200 of 200 clips, export is byte-identical, the loss agrees with NeMo's reference,
and NVIDIA's own training settings come with the checkpoint. NeMo's Lightning
trainer is not needed, and its TDT loss is the one part that did not work.
Transformers could not be tried: `ParakeetForTDT` is not in the 4.57.6 this
environment pins. Before switching to it, check three things: `layerdrop` is 0.0
(Ultra's config says 0.1), its subsampler masks are a third variant the fork calls
"transformers", and the speed and memory of its TDT loss. Switching later is cheap,
because the two name the same tensors and the mapping is exact both ways (step 4).

## What was created

In this repository, nothing committed: this folder (22 scripts and notes, and
`results/` with 27 JSON files).

Outside the repositories, 13 GB, `~/.openramble/voice/train/`:

- `env/` the Python environment; `hf/` Ultra at revision 73175eb7 and the v3 `.nemo`
  at revision 541d1f99; `v3-skeleton/`, `v3-config/`
- `tcpp-build/` (`bin/transcribe-quantize`, `bin/transcribe-cli`), built from the
  fork without touching it; `asr-bench-build/` (`release/asr-bench`), built with the
  network denied
- `shipped-link/`, a symbolic link to the shipped model, so nothing is written
  beside it
- `out/step3`, `out/step4`, `out/step7/after-training`, `out/step8`, `out/step9`,
  `out/train/<run>`; `logs/`; `cache/`

The large files in `out/` are two full-precision GGUFs (2.4 GB each), two Q4_K_M
files, `out/train/full-cpu/weights.pt` (2.3 GB) and 160 joined WAV clips.

Not done: Moondream's kestrel runtime and Transformers' `ParakeetForTDT` were not
run (outside the allowed downloads); mixed precision was not tried (no CUDA); the
engine's 8-bit kernel was not built; encoder-output matching with a live teacher
and the whole encoder as student did not fit in memory.

## How to resume

Every step has run. To repeat one, use its command in README.md. Large files that
can be rebuilt (the safetensors copies under `out/step4` and `out/step7`) were
deleted at the end; `step4_roundtrip.py` and `step7_export.py` write them again.
