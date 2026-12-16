# Clean-license training recipe for OpenRamble Voice v4 (`openramble-voice-v4-cr2`)

This document records the complete, reproducible training recipe for the shipped clean-license **OpenRamble Voice v4** model (`openramble-voice-v4-cr2`, released under `CC BY 4.0`).

## Lineage and compliance boundary

`openramble-voice-v4-cr2` was trained fresh from clean `moondream/parakeet-ultra` (`CC BY 4.0`, upstream `nvidia/parakeet-tdt-0.6b-v3`, `CC BY 4.0`). No weights were inherited from `v3-nemo.pt` or earlier internal soups. The training pipeline excludes every source that failed the forensic license audit in [`../DATA_LICENSES.md`](../DATA_LICENSES.md):

- Zero `disco-eth/EuroSpeech` Greece (`eurospeech-el`) or any other uncleared EuroSpeech country.
- Zero Sber models or datasets (`GigaAM`, `Golos`, `Dusha`) and zero Russian state websites.
- Zero `OpenSLR 28` `real_rirs_isotropic_noises` files.
- Zero `CC BY-SA`, `CC BY-NC`, or `CC BY-ND` tracks from `MUSAN/music` (filtered via each subdirectory `LICENSE` file).
- Zero ESC-50 clips and zero overlap with either the `dev-crowded` (`3,120` clips) or `sealed` (`12,491` open clips) benchmark splits.

## Training sources and license links

Every base checkpoint, teacher model, supervised speech source, and acoustic augmentation source used in Stage 1 and Stage 2 is listed below. Full forensic verification notes appear in [`../DATA_LICENSES.md`](../DATA_LICENSES.md).

### Base weights and relabeling teachers

| Component | Role | Upstream repo | License | License URL |
|---|---|---|---|---|
| `nvidia/parakeet-tdt-0.6b-v3` | Upstream architecture and base weights | `nvidia/parakeet-tdt-0.6b-v3` | CC BY 4.0 | https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 |
| `moondream/parakeet-ultra` | Stage 1 initialization and frozen subsampler anchor (`729` full keys) | `moondream/parakeet-ultra` | CC BY 4.0 | https://huggingface.co/moondream/parakeet-ultra |
| `CohereLabs/cohere-transcribe-2.0` and `-nano` | EN and EL teacher relabeler (including CC0 VoxPopuli Greek) | `CohereLabs/cohere-transcribe-2.0` | Apache 2.0 | https://huggingface.co/CohereLabs/cohere-transcribe-2.0 |
| `Qwen/Qwen3-ASR-1.7B` | EN and RU teacher verifier | `Qwen/Qwen3-ASR-1.7B` | Apache 2.0 | https://huggingface.co/Qwen/Qwen3-ASR-1.7B |
| `openai/whisper-large-v3` | RU teacher relabeler | `openai/whisper-large-v3` | Apache 2.0 / MIT | https://huggingface.co/openai/whisper-large-v3 |

### Supervised speech corpora

| Source | Languages | Upstream / Hugging Face repo | License | License URL |
|---|---|---|---|---|
| LibriSpeech and LibriSpeech-PC (`train` splits) | `en` | OpenSLR 12 / OpenSLR 145 | CC BY 4.0 | https://www.openslr.org/12/ and https://www.openslr.org/145/ |
| SCOTUS Oral Arguments (`thelarryproject/scotus`, sourced from `supremecourt.gov`, zero Oyez) | `en` | `thelarryproject/scotus` | US Public Domain (17 U.S.C. 105) / CC BY 4.0 packaging | https://huggingface.co/datasets/thelarryproject/scotus |
| YODAS-Granary and YODAS2 (relabeled with Apache-2.0 teachers) | `en`, `ru`, `el` | `espnet/yodas-granary`, `espnet/yodas2` | CC BY 3.0 audio / CC BY 4.0 packaging | https://huggingface.co/datasets/espnet/yodas-granary and https://huggingface.co/datasets/espnet/yodas2 |
| Russian LibriSpeech (RuLS, `train` split) | `ru` | OpenSLR 96 / `bond005/rulibrispeech` | Public Domain in the US | https://www.openslr.org/96/ |
| SOVA RuDevices (human transcripts, zero Sber punctuation) | `ru` | `sovaai/sova-dataset` / `bond005/sova_rudevices` | CC BY 4.0 | https://github.com/sovaai/sova-dataset |
| Mozilla Common Voice 22 (`train` and `other`; `dev`/`test` held out) | `ru`, `el` | `fsicoli/common_voice_22_0` | CC0 1.0 Universal | https://creativecommons.org/publicdomain/zero/1.0/ |
| VoxPopuli Greek (relabeled with Apache-2.0 Cohere 2.0) | `el` | `facebook/voxpopuli` | CC0 1.0 (credit European Parliament) | https://huggingface.co/datasets/facebook/voxpopuli and https://www.europarl.europa.eu/legal-notice/en/ |
| Google FLEURS (`train` and `dev`; `test` held out) | All 25 Parakeet languages (`en`, `ru`, `el`, and 22 EU languages) | `google/fleurs` | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs |

### Noise, background talker, and room impulse response corpora

| Source | Role | Upstream / repo | License | License URL |
|---|---|---|---|---|
| AMI Meeting Corpus (`sdm` train split) | Real meeting-room background talkers | `edinburghcstr/ami` | CC BY 4.0 | https://huggingface.co/datasets/edinburghcstr/ami |
| MUSAN (`speech`, `noise`, and license-filtered `music` with zero `CC BY-SA` tracks) | Background talkers, ambient noise, and music distractors | OpenSLR 17 | CC BY 4.0 / Public Domain | https://www.openslr.org/17/ |
| OpenSLR 28 (`simulated_rirs` and `pointsource_noises` only) | Simulated room impulse responses and point-source noises | OpenSLR 28 | Apache 2.0 | https://www.openslr.org/28/ |
| BUT ReverbDB (`train` rooms only, disjoint from `dev` and `sealed`) | Real room impulse responses and room background silence | Brno University of Technology | CC BY 4.0 | https://speech.fit.vutbr.cz/software/but-speech-fit-reverb-database |
| MIT Acoustical Reverberation Scene Statistics Survey (`train` rooms only) | Real environmental room impulse responses | `davidscripka/MIT_environmental_impulse_responses` | CC BY 4.0 | https://huggingface.co/datasets/davidscripka/MIT_environmental_impulse_responses and https://mcdermottlab.mit.edu/Reverb/IR_Survey.html |

## Stage 1: `cr-runA-hybrid` (`openramble-voice-v4-cr-champ`)

Stage 1 trains the clean crowded-rooms foundation directly from `moondream/parakeet-ultra` while anchoring the frozen subsampler (`729` full keys) and distilling multilingual representations so 25 European languages remain intact.

### Hyperparameters

- **Initialization:** `moondream/parakeet-ultra` (`CC BY 4.0`)
- **Hardware:** `4x NVIDIA H100` DDP
- **Steps:** `9,000`
- **Learning rate:** `3.5e-5`
- **Hybrid distillation weight:** `80`
- **Empty-target loss weight:** `9`
- **Language mix:** `EN 40%`, `RU 35%`, `EL 10%`, `22-EU 15%`
- **Selected checkpoint average (`RunA_avg3`):** equal `1/3` average of `step-006000/weights.pt`, `step-008000/weights.pt`, and `step-009000/weights.pt` (`champion_weights.pt` SHA-256 `1df4f268db3abb8a92d0c06a081137a15de71be36cc447a0b3d8d4b0de3fa611`)

### Stage 1 dev-only selection (`dev-crowded`, 3,120 disjoint clips, zero sealed exposure)

| Candidate | Cafe EN/RU | TO EN/RU | Pause EN/RU | Ramble EN/RU | Snd | SQ clean/noisy (FA) | Quiet EN/RU/EL | Switch ER/ERE/ES/DE/FR |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `Base_Ultra@0` | 15.19/23.44 | 85.17/87.43 | 127.36/83.33 | 26.58/35.92 | 82w | 100.0/100.0 (112) | 3.04/6.51/21.63 | 14.83/39.83/17.34/13.51/9.94 |
| `RunA@9000` | 14.31/23.32 | 86.98/77.90 | 4.52/6.81 | 21.26/30.71 | 34w | 99.4/98.1 (24) | 3.07/6.14/8.98 | 3.98/8.12/3.54/4.28/4.19 |
| **`RunA_avg3` (selected)** | 14.28/24.41 | 78.54/77.84 | 3.33/6.62 | 21.08/30.15 | 34w | 99.4/98.1 (23) | 2.93/6.20/9.18 | 4.08/8.15/3.66/4.28/4.13 |
| `RunB@9000` | 14.73/23.86 | 76.12/77.40 | 4.71/4.34 | 52.46/29.51 | 0w | 98.8/97.5 (17) | 2.93/6.88/8.98 | 4.19/8.53/3.87/4.25/4.34 |
| `RunB_avg3` | 14.91/23.92 | 74.85/77.84 | 4.52/4.03 | 52.65/30.15 | 0w | 98.1/96.2 (18) | 3.00/6.94/9.80 | 4.21/8.60/3.84/4.28/4.43 |
| `blend_65A_35B` | 14.31/23.86 | 76.29/77.65 | 4.02/6.58 | 38.91/29.87 | 33w | 99.4/98.1 (21) | 2.97/6.51/9.18 | 4.03/8.08/3.57/4.38/4.28 |
| `blend_50A_50B` | 14.88/24.10 | 106.73/77.40 | 5.90/6.77 | 43.83/30.29 | 33w | 99.4/97.5 (20) | 3.00/6.82/9.18 | 4.01/8.19/3.72/4.41/4.37 |
| `blend_35A_65B` | 14.95/24.23 | 75.47/77.27 | 4.75/6.73 | 49.93/30.04 | 0w | 99.4/97.5 (19) | 3.00/6.39/8.98 | 4.14/8.64/3.84/4.41/4.46 |

## Stage 2: `cr-polish-v2` (final shipped `openramble-voice-v4-cr2`)

Stage 2 polishes `RunA_avg3` to strengthen four specific behaviors without regressing any hold language:

1. **Ultra-quiet short close-mic replies (`short_quiet_reply` with `short_quiet_ultra_prob = 0.50`):** mixes half of short-reply samples at ultra-quiet levels so whispered or soft 1 to 3 word responses survive cleanly (`amiblind` moved from `34/17/0` to `41/30/0` Q4 and `42/35/0` Q8 with `0/60` pure-noise false accepts).
2. **Rambling with mid-take cafe pauses (`ramble_pause`):** trains owner speech before and after a multi-second pause filled with cafe chatter so the model resumes cleanly without leaking cafe voices.
3. **Hard empty-target mixes (`empty_mix_v2`, `empty_loss_weight = 10.0`):** pairs pure cafe crowds, distant bystanders, ambient sounds, and filtered music with empty targets.
4. **Dry and reverberant talk-over balance (`talkover_dry_prob = 0.50`) and 22-EU floor recovery:** mixes half of talk-over training clips dry and raises the 22-EU share to `20%` with `et_boost = 0.03` and `uk_boost = 0.03`, clearing both legacy `other22` floor regressions (`0/22` fails, macro mean `11.35%`).

### Hyperparameters

- **Initialization:** Stage 1 `RunA_avg3` (`champion_weights.pt`, SHA-256 `1df4f268db3abb8a92d0c06a081137a15de71be36cc447a0b3d8d4b0de3fa611`)
- **Hardware:** `8x NVIDIA H100 80GB HBM3 NVLink` DDP
- **Steps:** `3,000` (`24,000` effective 1-GPU steps)
- **Batch size:** `batch_seconds = 1920`
- **Learning rate:** `lr = 1.8e-5`, `head_lr_mult = 0.5`
- **Hybrid distillation weight:** `100.0`
- **Empty-target loss weight:** `10.0`
- **Augmentation probabilities:** `talkover_dry_prob = 0.50`, `short_quiet_ultra_prob = 0.50`, `ramble_pause`, `empty_mix_v2`
- **Language mix (`764.2h` training pool):** `EN 38%`, `RU 34%`, `EL 8%`, `22-EU 20%` (`et_boost = 0.03`, `uk_boost = 0.03`)
- **Selected checkpoint average (`avg-last2`):** `0.5 * step-002000/weights.pt + 0.5 * step-003000/weights.pt` (`champion_weights.pt` SHA-256 `ccd4aad012ad1853d099b05f1923a4cfa74b66e701dcd3944359e851146ad847`)

### Stage 2 dev-only selection (`dev-crowded`, 3,120 disjoint clips, selected before downloading sealed split)

| Candidate | Cafe EN/RU | TO EN/RU | Pause EN/RU wpm | Byst EN/RU wpm | Ramble EN/RU | Snd w | SQ clean/noisy (FA) | Quiet EN/RU/EL | Switch avg |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `init_cr1` | 14.28/24.41 | 78.54/77.84 | 3.33/6.62 | 173.8/92.1 | 21.08/30.15 | 34 | 99.38%/98.12% (23) | 2.93/6.20/9.18 | 4.86 |
| `step_1000` | 15.23/24.10 | 82.10/76.32 | 7.05/6.62 | 173.8/90.7 | 20.54/30.11 | 33 | 100.00%/96.88% (18) | 2.97/6.27/9.18 | 4.97 |
| `step_2000` | 15.09/23.74 | 78.34/80.38 | 2.53/6.88 | 173.1/89.5 | 26.28/30.36 | 33 | 100.00%/98.75% (18) | 2.93/6.82/8.98 | 5.06 |
| `step_3000` | 14.88/24.59 | 78.31/79.11 | 2.80/6.35 | 173.1/90.9 | 24.60/30.57 | 33 | 100.00%/99.38% (18) | 2.97/6.63/8.78 | 5.07 |
| **`avg_last2` (selected)** | 14.95/24.47 | 77.59/79.05 | 3.18/6.73 | 173.1/90.4 | 24.60/30.50 | 33 | 100.00%/99.38% (18) | 2.90/6.63/8.78 | 5.08 |
| `avg_last3` | 14.81/24.41 | 97.61/78.29 | 5.02/6.39 | 173.1/89.8 | 25.99/30.29 | 33 | 100.00%/98.12% (19) | 2.86/6.57/9.18 | 5.01 |

## GGUF export, final SHA-256 hashes, and S3 backup verification

The selected Stage 2 checkpoint (`avg-last2`) was exported and quantized with `transcribe.cpp` into two `CC BY 4.0` GGUF files carrying `703` tensors and the full `73`-key `transcribe.cpp` and Handy metadata layout.

### Final release artifact hashes

| Artifact | Bytes | SHA-256 | Payload SHA-256 (bytes) |
|---|---:|---|---|
| Stage 1 `champion_weights.pt` (`RunA_avg3`) | PyTorch weights | `1df4f268db3abb8a92d0c06a081137a15de71be36cc447a0b3d8d4b0de3fa611` | N/A |
| Stage 2 `champion_weights.pt` (`avg-last2`) | PyTorch weights | `ccd4aad012ad1853d099b05f1923a4cfa74b66e701dcd3944359e851146ad847` | N/A |
| `openramble-voice-v4-Q4_K_M.gguf` | `486,280,128` | `3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d` | `537604925d5c2fcfd0c7f109b1b9de56380a99257840b364ae5d8f3776ecaf09` (`486,052,096`) |
| `openramble-voice-v4-Q8_0.gguf` | `740,363,200` | `171f2b0d783428e93e51ddd9e42a492d9988e72fa7ad77b59d091552675d4c54` | `f85a3227b77b2b486406dadd1f112420e60b528e487548ac04cde72173cff99c` (`740,135,168`) |
| `LICENSE` (`CC BY 4.0`) | `18,657` | `9ba9550ad48438d0836ddab3da480b3b69ffa0aac7b7878b5a0039e7ab429411` | N/A |

### S3 archive backup and restore verification

All benchmark archives, training checkpoints, and exported GGUF files were backed up to Nebius object storage (`s3://openramble-v4-backup`, endpoint `https://storage.eu-north1.nebius.cloud`) and verified by restoring and checking exact SHA-256 parity before GPU teardown:

| S3 backup artifact | Verified SHA-256 | Restore check |
|---|---|---|
| Benchmark `dev.tar` (`3,120` clips) | `ebdba456...` | Verified against build `SHA256SUMS.txt` |
| Benchmark `sealed.tar` (`12,491` open clips + local ESC-50 metadata) | `26013228...` | Verified against build `SHA256SUMS.txt` |
| Stage 1 `champion_weights.pt` (`RunA_avg3`) | `1df4f268db3abb8a92d0c06a081137a15de71be36cc447a0b3d8d4b0de3fa611` | Byte-identical restore verified |
| Stage 2 `champion_weights.pt` (`avg-last2`) | `ccd4aad012ad1853d099b05f1923a4cfa74b66e701dcd3944359e851146ad847` | Byte-identical restore verified |
| `openramble-voice-v4-Q4_K_M.gguf` | `3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d` | Byte-identical restore verified |
| `openramble-voice-v4-Q8_0.gguf` | `171f2b0d783428e93e51ddd9e42a492d9988e72fa7ad77b59d091552675d4c54` | Byte-identical restore verified |
