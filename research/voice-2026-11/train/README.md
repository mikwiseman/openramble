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

## Data

`data/` loads audio at scale for `train.py --data-manifest`: manifests, corruptions applied while
loading, joined clips across languages, cut clips, and Lhotse's dynamic bucketing with a bound on
the joint network's output. Manifests and anything large live in `$TRAIN_ROOT/manifests`.

**A manifest** is JSON lines, one clip per line: `id`, `audio`, `offset`, `duration`, `text`,
`language`, `source`, `license`, `use` (`train` or `test`), and for cut clips `word_times`.
A folder of them (searched recursively) is one training mix; its optional `loader.json` sets the
mix. **Every row marked `use: test` stops the loader** (`TestOnlyRefused`): the Russian board,
Hebrew FLEURS, Golos and the leaderboard's test splits never train.

**What a batch is made of.** Each source is an endless stream of its rows, reshuffled on every
pass. Sources are interleaved by fixed shares (exact after every row, give or take one). Each row
becomes a plain item, a joined item (two or three utterances in different languages, 0.1 to
0.5 s apart, parts 0 to 25 dB apart in level, at most `max_seconds`, the label the texts in
order), a cut item (cut at random word boundaries at the start, the end or both, the label the
words inside) or an item without a speaker (below). Its corruptions are planned: room echo, a
second voice 5 to 20 dB under, a crowd of far talkers (below, off by default), noise 0 to 30 dB
under, a narrow band, clipping, a level from -50 to -15 dBFS. Lhotse's
`DynamicBucketingSampler` groups items of similar length under two bounds: padded audio
(`--batch-seconds`) and the joint's float32 output (`joint_gb`, items x frames x (tokens + 1) of
the longest). Lhotse closes a batch one item late, so 10 to 15% of its batches overshoot; those are
split until every part fits. Every random choice is made in the main process from the seed, and
workers only read audio and carry the plans out, so batches are identical with any number of
workers, and `--resume` replays the plans of the batches already trained without reading audio.

`loader.json`, every key optional (defaults shown, except `shares`, equal by default):

```
{"shares": {"fleurs-en": 1, "fleurs-ru": 1},   # by the `source` of the rows; every source named
 "joined": 0.1, "cut": 0.1, "empty": 0,         # shares of items; cut needs word_times; empty: no speaker
 "max_seconds": 30, "joint_gb": null,           # longest item; the joint's float32 output per batch in GB,
                                                # null: 1 GB per 40 s of --batch-seconds
 "workers": 2, "num_buckets": 10, "buffer_size": 2000, "bins_estimate": 2000,
 "tokenizer": null,                             # SentencePiece model; null: $TRAIN_ROOT/v3-skeleton
 "corrupt": {"room": 0.3, "voice": 0.15, "noise": 0.5, "band": 0.15, "clip": 0.05, "level": 0.8,
             "noise_snr": [0, 30], "level_db": [-50, -15],   # see data/corrupt.py Settings for all
             "noise_dir": null, "rir_dir": null,             # real noise and rooms (MUSAN, OpenSLR 26/28)
             "crowd": 0, "crowd_talkers": [1, 8], "crowd_snr": [0, 20], "crowd_extend": 0.3,   # the crowd mix
             "voice_dir": null, "voice_manifest": null}}     # the far pool (MUSAN speech, the AMI far microphone)
```

Labels: `ё` is written `е`, which is what the v3 vocabulary has. Punctuation the vocabulary lacks
(quotes, long dashes) stays the unknown token, as in the pilot. A label with a letter the
vocabulary cannot write (Hebrew before the vocabulary is extended) is dropped and counted.

### The crowd mix

`corrupt` has two ways to put other people behind the speaker. `voice` is the old way, one near
voice. `crowd` is the mix that the crowd test in [CROWD.md](../CROWD.md) asks for, and it stays off
until loader.json turns it on. A clip that draws the crowd gets the following.

- **One to eight talkers.** Every count is as likely as another. Each talker is another clip. It
  comes from the far pool in 30% of cases when a pool is given, and otherwise from the clips of the
  mix, in the speaker's language or in another language with even odds. One item does not get the
  same clip twice while other clips are left.
- **A room for each talker.** Each talker passes through its own room response, in which the
  direct sound is 5 to 30 dB weaker than the echo. With `rir_dir` the response is a recorded one,
  and its direct sound is turned down to that ratio. Without `rir_dir` the room is simulated.
- **A level for each talker and a level for the sum.** Each talker sits within 6 dB of the
  others. The sum sits 0 to 20 dB under the speaker. The loader takes the lower of two draws from
  that range, so three quarters of the clips fall between 0 and 10 dB. The level of the sum is
  measured over the samples where a talker is on, so a talker who speaks for one second is not
  louder than a talker who speaks for ten.
- **Random starts and stops.** Each talker starts at the start of the item or at a random time,
  with even odds, and stops at the end of the item or at a random time, with even odds. A talker
  speaks for at least half a second and fades in and out over 10 ms.
- **Background before and after the speaker.** With probability `crowd_extend`, the item grows
  by 0 to 5 s before the speaker and by 0 to 5 s after. One talker then runs through the whole
  item, so both added stretches hold a voice. The label stays the speaker's words. The item
  never grows past `max_seconds` or past the joint bound.
- **Place noise on top.** Noise from `noise_dir` is added as before, over the whole item.

The far pool is `voice_dir`, which is a folder of audio files, or `voice_manifest`, which is a
manifest file, a folder of manifests, a pattern, or a list of them. Both can be given. A manifest
row marked `use: test` stops the loader, as it does for a training row. A pool clip that is longer
than its talker's stretch gives a window of the clip, so a long file is not read whole.

The old mix keeps its batches. The loader spends no random draw on the crowd while `crowd` is 0,
and `data/tests/test_crowd.py` pins sixty batches of plans to the digest they had on 30 November
2026, before the crowd was added.

### Items without a speaker

`empty` in loader.json is the share of items that have no speaker, and it is 0 by default. Such
an item is a row with its speaker left out. It holds far talkers, place noise or both, each a
third of the time, at the levels they would have behind the speaker. The loader still reads the
row's audio, because those levels are set against it. The label is empty. The whole path
handles an empty label as follows.

- The loader gives the item no label tokens.
- `tdt_loss.py` gives an empty label the cost of writing nothing, which is the sum over the paths
  of blank arcs from the first frame to the last. `data/tests/test_training.py` compares the loss
  with that sum written out, and compares its gradient with plain autograd.
- `train.py` divides a batch's loss by the number of its label tokens, as NVIDIA's config does. A
  batch whose labels are all empty has no tokens, and its loss is divided by 1.

**What the teacher hears.** In `--mode distill --teacher live` the teacher hears the clean clip.
For an item without a speaker the teacher hears silence of the same length. For the stretches
that the crowd adds before and after the speaker, the teacher hears silence too. The front end
normalizes every clip, so silence reaches the encoder in one of two forms. In evaluation a clip
of zeros becomes features of zeros. In a training step the front end first adds its dither, so
a clip of zeros becomes white noise at the usual scale. `data/teacher_silence.py` checks what
Ultra writes in both forms. On this Mac Ultra wrote no word for 2 to 30 s of silence in either form.
With 5 s of silence before and after a clip, it wrote the same words on 10 of 10 frozen clips,
and on 3 of the 10 a comma or a capital letter changed (`results/data_teacher_silence.json`).

**What the decoder learns.** Distillation trains only the encoder. The prediction network and
the joint stay Ultra's, so in T1c the decoder learns nothing from an item without a speaker. The
model can only become silent through the encoder. The encoder is trained to give, for
background alone, the frames that Ultra's encoder gives for silence, and Ultra's own decoder
writes nothing on those frames. The match is never exact, and the crowd test measures whether it
is close enough, as words a minute on the two conditions where the speaker says nothing. The
combined run trains the whole model with the transducer loss, and there an item without a
speaker trains the prediction network and the joint directly. If T1c does not bring the words a
minute down, T1d adds the loss of writing nothing to distillation, which the next section
describes.

### The loss of writing nothing in distillation

`--empty-loss-weight W` adds the transducer loss of an empty label to distillation, on the
batch's items without a speaker. T1d uses it at a weight of 0.01.

- **The term.** It is the sum of those items' losses divided by the frames of the whole batch,
  so its unit is nats per frame of the batch. The distance is a mean over the same frames, so
  one weight sets how hard an item without a speaker pulls beside the other items.
- **What trains.** The prediction network and the joint stay Ultra's. The gradient passes
  through them to the encoder, which learns to give frames on which Ultra's own decoder writes
  nothing. `--empty-loss-trains-head` lets the term train the prediction network and the joint
  too, and T1d does not use it. Nothing else in distillation trains those two parts, so they
  would only ever be told to write nothing. Adam also moves a weight by about the learning rate
  on every step that has such an item, whatever the weight of the term, and on the card about
  four steps in ten have one.
- **The weight.** On this Mac the distillation loss was 0.0004 and its gradient norm 0.001. For
  a batch of items without a speaker alone, the term was 0.058 nats per frame, and at a weight of
  0.05 its gradient norm was 0.09. The card's batches hold 1.5% of such items. At 0.05 the term's
  gradient there would be 1.35 times the distillation gradient, so the term would lead. At 0.01
  its gradient is about a quarter of the distillation gradient, and its value is about 2% of the
  distillation loss.
- **Clean speech.** Distillation moves the encoder, so no version keeps Ultra's exact text on
  every clip, and the term does not add to that. Four runs trained the same 40 batches of 12
  seconds, 19 of which held an item without a speaker, and then wrote the 200 frozen FLEURS
  clips. Plain distillation, which is T1c's training, wrote Ultra's exact text on 193 of the 200.
  The term at 0.01 wrote it on 196, at 0.05 on 195, and at 0.05 with the prediction network and
  the joint trained on 195. Three clips changed in all four runs. English word errors were 5.05%
  in all four against Ultra's 5.10%. Russian was 5.31%, as Ultra's, except 5.37% for plain
  distillation (`results/t1d_same_text_*.json`).

### The crowd mix and the empty label, checked on this Mac on 30 November

| What | Result |
|---|---|
| Unit tests | The crowd's level is within 0.5 dB of the plan with 1, 4 and 8 talkers at 0, 5, 10 and 20 dB, measured on the audio. Two talkers planned 9 dB apart are 9 dB apart. Every count from 1 to 8 comes up in 9% to 16% of plans. 70% to 80% of the planned levels are under 10 dB. The added stretches are 0 to 5 s each, and the speaker's samples between them are unchanged. The empty share is kept within 2 points over 3,000 items. Batches are identical with 0, 1 and 3 workers and after a resume |
| The old mix | Sixty batches of plans have the digests they had before the change, for T1's mix, for the mix with joined and cut items, and for the defaults. Twelve batches of audio were also bit-identical before and after |
| The teacher on silence | Ultra wrote no word for 2, 5, 10, 20 and 30 s of silence, as zeros and with the front end's dither. With 5 s of silence around a clip the words were the same on 10 of 10 clips |
| Distillation on items without a speaker only | 4 steps ran with the teacher hearing silence. The loss was 0.0004 to 0.0006, and the gradient reached all 26 trainable encoder tensors with a norm of 0.005. The prediction network and the joint received none, because distillation does not train them. The peak was 6.3 GB (`results/train_empty-check-distill.json`) |
| The transducer loss on items without a speaker only | 4 steps of `--mode full` ran. The loss was 0.65 to 8.1, and the gradient reached the encoder (norm 123), the prediction network (1.8) and the joint (23). A 12-second batch with speech had losses of 0.24 to 4.2 and gradient norms of 6 to 45 in the pilot, so a batch of empty items alone pulls harder than a batch with speech. A 300-second batch on the card holds dozens of items, and one empty item among them adds a small share. The peak was 5.5 GB (`results/train_empty-check-full.json`) |
| The loss of writing nothing in distillation | 40 steps on a mix with 30% of items without a speaker ran at weights of 0.01 and 0.05, and at 0.05 with the prediction network and the joint trained. The peaks were 6.45, 6.43 and 6.69 GB. With the fixed head the joint and the prediction network did not move. With the trained head they moved by 2 and 4 parts in 100,000 |
| Loading speed, 300 s batches with clean pairs, no model | The crowd mix of T1b loaded 406 hours of audio an hour with 1 worker, 589 with 2 and 1,076 with 4. The old mix loaded 890, 1,853 and 2,054 a few minutes earlier. The Mac was busy, with a load average over 50, so the ratio is firmer than the figures. The crowd mix costs two to two and a half times the work per item, and the trials run 8 workers (`results/data_loader_speed_crowd-mix.json`) |

```
M=$TRAIN_ROOT/manifests

# Manifests of the sets on this Mac
$TRAIN_PY -m data.build fleurs --use train --out $M/fleurs       # FLEURS en, ru without the scoreboard's sentences
$TRAIN_PY -m data.build fleurs-he --use test --out $M/test       # Hebrew FLEURS (a test set)
$TRAIN_PY -m data.build ru-boards --out $M/test                   # the Russian board, always use=test

# YODAS-Granary parquet files (the one real file on this Mac: 393 clips, 0.40 h)
$TRAIN_PY -m data.build yodas-granary --parquet ~/.openramble/voice/samples/yodas-granary-ru000/00000000.parquet \
    --export-dir $TRAIN_ROOT/audio --out $M/yodas-granary-sample          # optional --labels <teacher labels .jsonl>

# Word times from Ultra's own greedy decoding, for cut clips (on MPS this peaked at 10 GB; the same load and decoding on the CPU, in cut_offsets, peaked at 5.7 GB)
$TRAIN_PY -m data.word_times $M/fleurs $M/mechanics --device cpu --batch-seconds 60 --check-cuts 100
#   the encoder in batches of similar length (300 s on a card); the same word times as one clip at a
#   time on all 1,029 clips, 1.66 times as fast on this Mac's CPU
cp data/mechanics-loader.json $M/mechanics/loader.json
# Where to cut between two words, measured on audio (results/data_cut_offsets.json)
$TRAIN_PY -m data.cut_offsets $M/mechanics --clips 100

# Unit tests (pytest layered over the pilot environment by uv; the environment itself is unchanged)
uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest data/tests -q -p no:cacheprovider

# What Ultra writes for silence, which the teacher hears where the student hears only other people
$TRAIN_PY -m data.teacher_silence

# Loading speed alone, without the model: the same FLEURS rows with server-like settings
mkdir -p $M/speed && ln -sf $M/mechanics/fleurs-{en,ru}.jsonl $M/speed/
echo '{"joined": 0.1, "cut": 0.1, "max_seconds": 30}' > $M/speed/loader.json
$TRAIN_PY -m data.loader $M/speed --workers 1 2 4 6 --batches 120 --warmup 30 --batch-seconds 300 [--pairs]

# 20 steps through the loader on this Mac (top four encoder blocks, prediction network, joint),
# a checkpoint every 10 steps, then the last 10 again from the step-10 checkpoint
$TRAIN_PY train.py --data-manifest $M/mechanics --mode full --device cpu --optimizer adamw --lr 5e-5 \
    --freeze-encoder-below 20 --steps 20 --batch-seconds 12 --eval-train-clips 10 --check-clips 10 \
    --checkpoint-every 10 --name loader-e2e12
$TRAIN_PY train.py --data-manifest $M/mechanics --mode full --device cpu --optimizer adamw --lr 5e-5 \
    --freeze-encoder-below 20 --steps 20 --batch-seconds 12 --eval-train-clips 10 --check-clips 10 \
    --resume $TRAIN_ROOT/out/train/loader-e2e12/checkpoints/step-000010 --name loader-e2e12-resumed
```

Builders for the sets `fetch/` downloads, with `D=$DATA_ROOT` (fetch/README.md says where each
lands). Run on real files on this Mac:

```
$TRAIN_PY -m data.build yodas-granary --parquet $D/yodas-granary/data/ru*/*/*.parquet --export-dir $TRAIN_ROOT/audio --out $M/ru
#   asr_only/ and ast/ alike: the same language and source (yodas-granary-ru), each clip once
$TRAIN_PY -m data.build fleurs-train --root $D/fleurs/data --out $M/replay
#   FLEURS train, source fleurs-train-<language>; reads only train.tsv and audio/train/, and leaves
#   out every sentence of the same language's test.tsv (which must be there)
$TRAIN_PY -m data.build icsi --root $D/icsi --out $M/en
#   the headset mix; segments another speaker overlaps are left out (on the real meeting Bdb001:
#   385 of 1,007 kept, 0.31 of 0.72 hours); dev and test meetings are test only
$TRAIN_PY -m data.build ivrit --parquet $D/ivrit/crowd-transcribe-v5/data/*.parquet --name ivrit-crowd-transcribe-v5 \
    --export-dir $TRAIN_ROOT/audio --out $M/he          # the text column (sentence, text, transcript) is found per file
```

Checked only on small fake folders in the documented layouts (`data/tests/test_build.py`).
**Each is untested on real data; look at the real folder before trusting it:**

```
$TRAIN_PY -m data.build ami --parquet $D/ami/{ihm,sdm}/*.parquet --export-dir $TRAIN_ROOT/audio --out $M/en
#   sources ami-ihm and ami-sdm; validation and test (the leaderboard's AMI) are test only
$TRAIN_PY -m data.build peoples-speech --parquet $D/peoples-speech/clean/*.parquet --export-dir $TRAIN_ROOT/audio \
    [--labels <teacher labels .jsonl>] --out $M/en
$TRAIN_PY -m data.build ruls --root $D/ruls --split train --out $M/ru          # dev and test are test only
$TRAIN_PY -m data.build knesset --root $D/ivrit/knesset-plenums [--labels <teacher labels .jsonl>] --out $M/he
#   converts each audio.m4a to audio.wav beside it (ffmpeg, or afconvert on a Mac), then joins the
#   aligned segments into clips of at most 30 s
$TRAIN_PY -m data.build commonvoice --root $D/commonvoice/cv-corpus-27.0-*/ru --language ru --out $M/ru   # validated minus dev and test
$TRAIN_PY -m data.build librispeech --root $D/librispeech --split train-clean-360 \
    --pc-manifest $D/librispeech/LibriSpeech-PC/train-clean-360.json --out $M/en
$TRAIN_PY -m data.build sova --root $D/sova/RuDevices --name sova-rudevices --out $M/ru
```

`--labels` takes teacher labels as JSON lines with at least `id` (the clip's file name without
its extension; for YODAS-Granary its `utt_id`) and `text`; only labelled clips are kept.

### Measured on this Mac, 25 November (shared with two other agents, load average 6 to 31)

| What | Result |
|---|---|
| Unit tests, `data/tests` | 107 of 107 pass on 30 November, synthetic audio plus the data on disk. The 36 new ones cover the crowd mix, items without a speaker, the empty label in the loss, the loss of writing nothing in distillation, and the old mix's batches |
| Manifests | FLEURS en and ru: 1,029 clips, 3.15 h, without every recording of the 200 scoreboard sentences. Test only: Hebrew FLEURS 108, the Russian board 4 x 600. YODAS-Granary: 393 clips of one real file, every duration equal to its WAV header within 0.063 ms |
| Word times | `greedy_timed` gives Ultra's own tokens and frames on 1,029 of 1,029 clips; 94.7% of reference words timed |
| Cut labels on audio, 100 cuts | Word errors against the cut labels 15.6% after snapping (19.0% before), last label word decoded last 71% (60%); the same clips whole: 6.4% (`results/data_cut_offsets.json`) |
| 20 steps through the loader | Loss on 10 held-out clips 0.2706 to 0.2246 and on 10 check clips 0.2267 to 0.1847; plain, cut and joined clips in both languages; the loader's frames and label ids equal the model's on all 25 clips; 3.7 s per step; 6.3 GB in the loop, 7.4 GB peak with the model load |
| `--resume` from step 10 | Steps 11 to 20: loss, gradient norm and batch bit-identical, 10 of 10; the same final losses. The pilot's own data path resumes bit-identically too, from a checkpoint and from a run folder |
| `--autocast bf16` | Refused on CPU and MPS. Forced onto the CPU for a check, one step and both evaluations ran (bfloat16 loss 0.2950, float32 0.2894 on the same batch) |
| Distillation through the loader | Teacher hears the clean clip, student the corrupted one; 4 steps ran (top block only) |
| Loading speed, 300 s batches, no model | 1,100 to 2,060 hours of audio per hour with 1 to 6 workers (1,190 to 1,900 with clean pairs); one worker alone 1,794. The Mac was loaded, so workers did not scale cleanly; every figure is above the 188 to 624 hours per hour a GPU trains |

### On the server

- Build manifests with `data/build.py`. A row needs every field above; rows without `audio`,
  `source`, `license` and `use` are refused with a message saying so.
- `loader.json` per mix: `shares` by source, `joint_gb` for the card (null scales with
  `--batch-seconds`), `workers` (2 covered the GPU's speed with room here), `buffer_size` 20000 for
  big sets, `noise_dir` and `rir_dir` for MUSAN and the OpenSLR rooms, `voice_dir` and
  `voice_manifest` for the far pool of the crowd mix. YODAS-Granary has clips up
  to 39 s, and those over 30 s hold 23% of its audio in the sample file: raise `max_seconds` to 40
  if they should train.
- `--resume` replays the plans of the batches already trained without reading audio: about
  1,400 items a second here, so resuming at step 50,000 of 60-item batches takes about 35 minutes
  of planning.
- `--autocast bf16` has not run on CUDA: its speed and memory are the first paid minutes' to find.

## Training a trial

What the five trials and the combined run add to the flags above:

- `--warmup-steps N` raises the learning rate linearly from 0 over N steps (the first step gets
  1/N of it). `--schedule constant|cosine|linear` then keeps it, or lowers it to `--lr-floor`
  times the peak at the last of `--steps`. The rate is a function of the step alone, so a resumed
  run continues the same curve; a decaying run resumes only with the same `--steps`.
- `--head-lr-mult X` trains the prediction network and the joint at X times the encoder's rate,
  as a second optimizer group. The Hebrew Parakeet's recipe used 10 with 500 warm-up steps.
- `--keep-checkpoints K` keeps the K newest checkpoints (2 by default). Each is `weights.pt` (the
  trainable values, which `average.py` reads) and `state.pt` (the optimizer, the random states
  and the data position, which `--resume` also needs).
- `--extend-vocab` starts from Ultra with the Hebrew pieces appended (below), and passes the
  9,206-piece tokenizer to the loader.
- `--empty-loss-weight W` adds the loss of writing nothing to distillation, on the items without
  a speaker ("The loss of writing nothing in distillation" above). T1d uses 0.01.

A trial on the card, then the averaged result (the numbers are an example, not a tuned recipe):

```
$TRAIN_PY train.py --data-manifest $M/t3 --mode full --device cuda --optimizer adamw --autocast bf16 \
    --freeze-subsampler --extend-vocab --head-lr-mult 10 --warmup-steps 500 --schedule cosine --lr-floor 0.1 \
    --steps 20000 --batch-seconds 300 --checkpoint-every 1000 --keep-checkpoints 5 --max-minutes 600 --name t3
$TRAIN_PY average.py --run $TRAIN_ROOT/out/train/t3 --last 5 --sweep 0.3 0.4 0.5 0.6 0.7 \
    --test $M/test/fleurs-he.jsonl $M/test/ru-board-ruls.jsonl --limit 200 --out $TRAIN_ROOT/out/average/t3
```

`average.py` averages the last K checkpoints in float64 and blends the result with the model the
run started from: start + alpha x (average - start), so alpha is the trained weights' share. The
start is Ultra, or Ultra with the Hebrew rows for an `--extend-vocab` run. `--alpha` picks one
share; `--sweep` scores each share on the test manifests (greedy decoding in PyTorch, words
casefolded and stripped of punctuation, each manifest weighted equally, alpha 0 scored for
comparison) and writes only the best. Either way it writes the engine file, GGUF F32 and Q4_K_M.

### Hebrew in the same model

`extend_vocab.py` appends the 1,014 new pieces of the Hebrew Parakeet the app ships: Yakov
Kolani's fine-tune, thewh1teagle/parakeet-tdt-0.6b-v3-he at 00372049, whose repository holds
the float32 original. `fetch` reads only what the extension needs from it, by byte range at that
commit: the SentencePiece model from the `.nemo`, the embedding, and the joint's output layer, 48
MB in all. It checks them: the 9,206 pieces equal the shipped GGUF's, the first 8,192 equal
v3's, and the rows equal the shipped Q8_0 rows within the rounding (0.5% relative). Ids 0 to 8,191
keep their pieces and rows. The new pieces are ids 8,192 to 9,205, and blank moves to 9,206, as in
the shipped file. Every row but the new ones is Ultra's. NeMo's `change_vocabulary()` is not
used, because it rebuilds the prediction network and joint. Export goes through the fork's
converter unchanged, with a 9,206-piece copy of the parakeet-ultra profile added in its process.
Three new pieces are `"`, `(` and `)`, which v3 writes as the unknown token. English and Russian
labels change only there: 246 of 3,429 texts, and none without those three characters.

```
$TRAIN_PY extend_vocab.py fetch
$TRAIN_PY extend_vocab.py export --out $TRAIN_ROOT/out/extend/untrained
$TRAIN_PY engine_run.py cli --model $TRAIN_ROOT/out/extend/untrained/q4km/parakeet-ultra-he-Q4_K_M.gguf --out ...
```

### Checked on this Mac, 26 November

```
# a Hebrew mechanics mix: English and Russian as before, Hebrew FLEURS built as train (mechanics only)
$TRAIN_PY -m data.build fleurs-he --use train --out $M/mechanics-he     # plus links to the two mechanics manifests
$TRAIN_PY train.py --data-manifest $M/mechanics-he --mode full --device cpu --optimizer adamw --lr 5e-5 \
    --head-lr-mult 10 --warmup-steps 4 --schedule cosine --lr-floor 0.1 --extend-vocab --freeze-encoder-below 20 \
    --steps 12 --batch-seconds 12 --eval-train-clips 4 --check-clips 4 --checkpoint-every 3 --keep-checkpoints 4 \
    --name he-mechanics                         # then again with --resume .../checkpoints/step-000006
$TRAIN_PY average.py --run $TRAIN_ROOT/out/train/he-mechanics --last 3 --sweep 0.3 0.4 0.5 0.6 0.7 \
    --test $M/test/fleurs-he.jsonl $M/test/ru-board-ruls.jsonl --limit 12 --out $TRAIN_ROOT/out/average/he-mechanics
PROBE_DEVICE=cpu PROBE_AUTOCAST=none PROBE_ARGS="--freeze-encoder-below 20" PROBE_BATCHES="8 12" \
    PROBE_MINUTES=0.5 PROBE_WORKERS=2 bash server/probe.sh
```

| What | Result |
|---|---|
| The extended model, untrained, in the engine | Full precision: the same text as Ultra on 200 of 200 FLEURS clips, character for character. Q4_K_M: English 4.82%, Russian 5.15% (the shipped file: 4.82% and 5.31%). Hebrew FLEURS: no transcript has a Hebrew letter, 108% word errors; the shipped Hebrew model gets 20.82% the same way. The copied rows alone do not win against Ultra's own pieces: Hebrew has to be trained |
| Schedule and head rate | Warm-up 1.25e-5 to 5e-5 over 4 steps, cosine to 5e-6 at step 12; the head at exactly 10 times; the head's weights moved about ten times the encoder's |
| `--resume` through the schedule | Steps 7 to 12 identical, learning rates included, 6 of 6 |
| `average.py` | The last 3 checkpoints averaged, alpha 0.3 to 0.7 scored, 0.4 kept, written as GGUF; in the engine on FLEURS: English 5.05%, Russian 5.26% (12 steps, mechanics only) |
| `probe.sh` on the CPU | Every step ran: the loader alone (4,350 to 4,750 hours of audio an hour, 2 workers), two speed runs, a resume from the checkpoint the time limit saved, the report (no price without a GPU) |
| Memory | The runs peaked at 6.1 to 7.6 GB, except the resumed extended run at 8.27 GB, which loads the optimizer's state on top of the model |

Still untested until the card: bfloat16 on CUDA, and any Hebrew learned beyond these 12 steps.

## What each file is

| File | What it does |
|---|---|
| `env.sh` | Paths, caches inside the pilot folder, six threads |
| `fetch.py` | The two allowed downloads, pinned by revision |
| `ultra.py` | Ultra as a NeMo model, kestrel's subsampler masks, greedy TDT with both symbol budgets, export to safetensors, GGUF and Q4_K_M |
| `tdt_loss.py`, `check_tdt_loss.py` | The TDT loss in plain PyTorch for any device, checked against NeMo's reference |
| `train.py` | Training steps: whole model, prediction network and joint on cached encoder outputs, encoder-output matching; from manifests with `--data-manifest`, `--autocast`, `--checkpoint-every`, `--resume`, `--max-minutes` |
| `extend_vocab.py` | Ultra's vocabulary extended with the Hebrew Parakeet's 1,014 pieces: the pinned parts fetched and checked, the rows copied, the export |
| `average.py` | The last K checkpoints averaged, blended with the starting model, swept over alpha, written as GGUF |
| `data/manifest.py`, `data/build.py` | The manifest row and the refusal of test rows; one builder per set |
| `data/audio.py`, `data/corrupt.py`, `data/compose.py` | Reading clips; corruptions planned from the seed and carried out in workers, the crowd mix among them; plain, joined and cut items, and items without a speaker |
| `data/teacher_silence.py` | What Ultra writes for silence, and whether silence around a clip changes its text |
| `data/loader.py` | Sources, fixed shares, Lhotse bucketing under the padded-audio and joint bounds, workers; the speed test |
| `data/word_times.py`, `data/cut_offsets.py` | Word times from Ultra's greedy decoding, snapped to quiet points; where to cut, measured on audio |
| `data/tests/` | pytest, synthetic audio plus the data on this Mac |
| `fake_quant.py`, `step8_eval.py` | The engine's 8-bit rows and activations as arithmetic PyTorch trains through |
| `engine_run.py` | The same clips through `asr-bench serve` or the fork's `transcribe-cli` |
| `score.py`, `step9_score.py` | The scorecard's normalization and WER, imported |
| `gguf_diff.py` | Two GGUF files compared key by key and tensor by tensor |
| `step2_load.py` … `step9_*.py` | One script per step of the brief |
