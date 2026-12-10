# Pause-leak and non-speech benchmark reproduction kit

This kit lets anyone reproduce OpenRamble's pause-leak, overlapping-speech, and non-speech numbers from public audio using our C speech engine (`ore-cli`) and the exact scoring scripts in this repository.

## What this benchmark measures

When you pause to think while people talk around you, most speech models keep transcribing the background voices into your document. This benchmark measures what a model writes during silence and whether that silence comes at the cost of hurting accuracy when you actually talk.

The crowd suite builds synthetic room mixtures from Google FLEURS test utterances and measures five primary conditions across English and Russian:

- **Four-voice pause leak (`only_babble4`).** You say nothing while four distant talkers (two English, two Russian) speak through simulated rooms. The metric is stray words written per minute (`words_per_minute`) and the share of clips that produce any word (`clips_with_words`).
- **One-voice pause leak (`only_far1`).** You say nothing while one distant talker of the same language speaks. One clear voice is harder to ignore than four overlapping voices for every model, so this condition exposes that limit directly.
- **Talking over four voices (`babble4_5`).** You speak 5 dB louder than four distant talkers. The metrics are word error rate (`wer`), bad takes (clips with more than 25% word errors), and background words leaked per 100 reference words (`intruded`). Reporting this condition next to `only_babble4` prevents a model from winning the pause test by returning empty text everywhere.
- **Voice continuing after you pause (`after15`).** One distant talker 15 dB below your voice keeps talking for 5 seconds after you finish speaking.
- **Voice talking before you start (`before15`).** One distant talker 15 dB below your voice speaks for 4 seconds before you begin.

The non-speech suite (`nospeech`) tests whether a model hallucinates words when nobody speaks:

- **Recorded non-speech sounds (`recorded`).** All 2,000 five-second recordings from ESC-50 across 50 categories (animals, rain, coughs, doors, keyboards, sirens, engines), cut from 1,524 Freesound recordings.
- **Synthetic noise and silence (`made`).** Eleven generated clips of pure silence (2, 10, and 45 seconds), white noise, pink noise, brown noise, mains hum, and clicks.

## Pinned data sources and SHA-256 verification

Every source archive is pinned to a fixed commit and verified by SHA-256 before mixing or scoring.

### Google FLEURS (CC BY 4.0)

- Repository: `https://huggingface.co/datasets/google/fleurs`
- Pinned revision: `70bb2e84b976b7e960aa89f1c648e09c59f894dd`
- `data/en_us/audio/test.tar.gz` SHA-256: `d9c2e37b41aacd41bc283554a0a82b5476b36887049774ecb2819dcaaa55a356`
- `data/ru_ru/audio/test.tar.gz` SHA-256: `8a0d6a0d23c3421f50c575bcf65d875cd19dadae2f7cabb415024f81b65178b1`
- `data/en_us/audio/dev.tar.gz` SHA-256: `2658fda72f199e12676ecac9415094667a4e14e149b146e568ea00b2a2f0954c`
- `data/ru_ru/audio/dev.tar.gz` SHA-256: `4dc533cd0f312f749bd6d0fe968f3183288d938e07ed97dc141d9f10570457f9`
- Crowd mixing seed: `20261130` (late-talker stream: `20261131`)

### ESC-50 (CC BY-NC 3.0, evaluation only)

- Repository: `https://github.com/karolpiczak/ESC-50`
- Pinned commit: `33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6`
- `meta/esc50.csv` SHA-256: `ca660da60191a97de289983a05821c9382d852a38a2ba8428980816b68cf6246`

### OpenRamble Voice v3 GGUF checksums

Verify downloaded model files against these SHA-256 digests (`mikwiseman/openramble-voice-v3-gguf`):

| File | Precision | Size (bytes) | SHA-256 |
|---|---|---:|---|
| `openramble-voice-v3-Q4_K_M.gguf` | 4-bit (Mac and iPhone) | 486,280,128 | `ef6e64d593d261ad2110925d0fe08c3b8cce0ea331852c886c4aa8baa2af83d2` |
| `openramble-voice-v3-Q8_0.gguf` | 8-bit (Windows and Linux) | 740,363,200 | `943aac994d64e06f0af6da8203ca14bd62889ace9f63a8239d769a194b451b2f` |
| `openramble-voice-v3-F32.gguf` | Float32 reference | 2,509,290,272 | `65341c31d41855a89e56c66e24f4cc1ea1db7d71a3cdbc288b414c82390d6c0e` |

## One-command reproduction

Build `ore-cli` from `engine/` and download a model file first, or point `--model` at your local GGUF copy.

```bash
cmake -S engine -B build && cmake --build build --parallel --target ore-cli
hf download mikwiseman/openramble-voice-v3-gguf openramble-voice-v3-Q4_K_M.gguf --local-dir ./models
```

Run the complete pause-leak evaluation in one command with pinned `jiwer==4.0.0` and `numpy`:

```bash
uv run --with jiwer==4.0.0 --with numpy \
  python3 benchmarks/pause-leak/reproduce.py \
  --model ./models/openramble-voice-v3-Q4_K_M.gguf \
  --ore-cli ./build/ore-cli \
  --suite all \
  --generate \
  --out-dir ./results/voice-v3-q4km
```

For a quick 20-clip smoke verification on an existing local board cache:

```bash
uv run --with jiwer==4.0.0 --with numpy \
  python3 benchmarks/pause-leak/reproduce.py \
  --model ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \
  --ore-cli ./build/ore-cli \
  --suite crowd \
  --conditions only_babble4,babble4_5 \
  --limit 10 \
  --out-dir /tmp/pause-leak-smoke
```

To score cached transcripts from another model or compare against a baseline folder of `<condition>.jsonl` files without re-running `ore-cli`:

```bash
uv run --with jiwer==4.0.0 --with numpy \
  python3 benchmarks/pause-leak/reproduce.py \
  --from-dir ~/.openramble/voice/boards/crowd/out/fluid-pro \
  --name fluid-speech-pro \
  --baseline voice-v3=~/.openramble/voice/boards/crowd/out/voice-v3 \
  --suite crowd \
  --out-dir /tmp/pause-leak-compare
```

## Confidence intervals and scoring rules

Every metric is scored with the repository's normalization (`NFC`, lowercase, Russian `ё` folded to `е`, alphanumeric word runs) and `jiwer==4.0.0`. Every number includes a 95% bootstrap confidence interval from 2,000 seeded draws (`SEED = 20261201`) using `research/voice-2026-11/boards/margins.py`.

Draws are clustered by sentence on FLEURS and by source Freesound recording on ESC-50 (Bisani and Ney, 2004). Multiple readings of the same sentence fail together, so drawing individual clips produces intervals that are too narrow. When you pass `--baseline`, the script draws both models on the same sampled clusters and marks a difference as shown only when zero lies outside the 95% interval.

## Honest notes on simulated rooms and precision

### Simulated rooms versus real recordings

The crowd suite mixes public FLEURS utterances through synthetic room impulse responses (0.4 to 0.8 second decay) on a computer. Simulated mixtures are useful because the clean speech reference stays identical while only the background changes, and anyone can rebuild the exact WAV files from the seed. Simulated rooms do not prove performance in real rooms. For real phone recordings with a second device playing background speech, run the Google MSEB SVQ kit in `benchmarks/leaderboards/google-mseb-svq/`.

### Four-bit quantized versus float32 weights

OpenRamble ships the 486 MB `Q4_K_M` file on Mac and iPhone and the 740 MB `Q8_0` file on Windows and Linux. Public Hugging Face leaderboards run the full-precision `F32` or `bf16` PyTorch checkpoint instead. Quantization can shift word error rate and pause behavior by a small margin, so every published result must name the exact file precision and SHA-256 hash that produced it. To measure the exact `F32` versus `Q8_0` versus `Q4_K_M` gap on identical clips, run `benchmarks/leaderboards/hf-open-asr/quant_delta.py`.
