# Sealed Crowded-Rooms Open Benchmark

This directory defines and implements OpenRamble's open benchmark for dictation in crowded rooms where other people are talking.

The benchmark addresses two limits of earlier 100-clip evaluations. First, training and checkpoint selection use a separate `dev` split (`3,120` clips total, `160` clips per primary row) built from disjoint speakers, sentences, background recordings, and room impulse responses. The `sealed` split (`12,491` open clips, with at least `500` clips per headline row) is never touched during training or checkpoint selection. Second, every pre-declared open rival runs on the exact same sealed 16 kHz WAV files with SHA-256 verification and paired 95% cluster-bootstrap confidence intervals (`2,000` draws grouped by speaker or source recording).

No audio files, raw utterance transcripts, model weights, ESC-50 clips, or private data are stored in Git.

Read the [results of Ramble 0.76.0](results/voice-v5.1-engine-0.76.md), which people download, the [Voice v5.2 results](results/voice-v5.2.md), the earlier [Voice v5.1 results](results/voice-v5.1.md), or [try the two-voice demo](DEMO_TWO_VOICES.md).

## Scope and verified archive hashes

The full benchmark build contains three strictly disjoint parts:

- **Open sealed split (`sealed.tar`):** `12,491` open clips across 12 crowded-room headline suites (`7,000` clips) and 11 hold suites (`5,491` clips). Every source in this split carries a verified permissive license.
- **Optional local non-speech addendum:** `2,000` clips from ESC-50 (`CR-Sounds-Local-ESC50`, `CC BY-NC 3.0`), built only when `--include-local-esc50` is passed for internal non-speech checks (`14,491` local clips total). It is excluded from `manifest.public.json`, never exported publicly, and never used in training.
- **Disjoint development split (`dev.tar`):** `3,120` clips (`2,240` headline clips plus `880` hold clips) with zero shared speakers, sentences, noise files, or room impulse responses with either training data or the sealed split.

The canonical benchmark archives are stored in Nebius object storage (`s3://openramble-v4-backup`, recorded in `SHA256SUMS.txt` at build time):

| Archive | Contents | SHA-256 prefix |
|---|---|---|
| `dev.tar` | `3,120` disjoint development clips and manifests | `ebdba456...` |
| `sealed.tar` | `12,491` open sealed clips (plus local ESC-50 metadata) | `26013228...` |

## Suites and clip counts

### Headline category: crowded rooms

| Suite | Sealed clips | Dev clips | Metric | What it measures | Target |
|---|---:|---:|---|---|---|
| `CR-Cafe-EN` | 500 | 160 | WER % | English owner speaking over 4-talker cafe crowd, room RIR, and ambience (`250 @ +5 dB`, `250 @ 0 dB`) | First outside 95% CI |
| `CR-Cafe-RU` | 500 | 160 | WER % | Russian owner speaking over 4-talker cafe crowd, room RIR, and ambience (`250 @ +5 dB`, `250 @ 0 dB`) | First outside 95% CI |
| `CR-TalkOver-EN` | 500 | 160 | WER % | Dry loud bystander talking directly over English owner (`-5 dB` to `0 dB` SNR, no RIR) | Stress test (see note below) |
| `CR-TalkOver-RU` | 500 | 160 | WER % | Dry loud bystander talking directly over Russian owner (`-5 dB` to `0 dB` SNR, no RIR) | Stress test (see note below) |
| `CR-Pause-EN` | 500 | 160 | words/min | Pure 4-talker cafe crowd while owner is silent (EN-weighted) | `< 1.0 wpm` |
| `CR-Pause-RU` | 500 | 160 | words/min | Pure 4-talker cafe crowd while owner is silent (RU-weighted) | `< 1.0 wpm` |
| `CR-Bystander-EN` | 500 | 160 | words/min | Single distant or nearby EN bystander speaking alone while owner is silent (tested Voice Lock OFF and ON) | `< 1.0 wpm` (Lock ON) |
| `CR-Bystander-RU` | 500 | 160 | words/min | Single distant or nearby RU bystander speaking alone while owner is silent (tested Voice Lock OFF and ON) | `< 1.0 wpm` (Lock ON) |
| `CR-Ramble-Pause-EN` | 500 | 160 | Owner WER % + Pause Leak wpm | EN owner speaks 1 to 2 sentences, pauses 2 to 5 s while nearby voices talk, then resumes | Low WER + minimal leak |
| `CR-Ramble-Pause-RU` | 500 | 160 | Owner WER % + Pause Leak wpm | RU owner speaks 1 to 2 sentences, pauses 2 to 5 s while nearby voices talk, then resumes | Low WER + minimal leak |
| `CR-Sounds-Open` | 500 | 160 | words/100c | Permissive CC-BY-4.0 and CC0 non-speech sounds, music, and cafe ambience | `0` invented words |
| `CR-Short-Quiet` | 1,500 | 480 | kept % + FA | 500 clean and 500 cafe-noisy short 1 to 3 word replies plus 500 short noise or crowd silence clips (dev: 160 each) | `> 90%` kept, `0` false accepts |

#### Acoustic note on `CR-TalkOver`

`CR-TalkOver-EN` and `CR-TalkOver-RU` are deliberately extreme dry stress tests. Each clip mixes a single loud bystander directly on top of the owner at `-5` to `0 dB` SNR, so the bystander is `0` to `+5 dB` louder than the owner with no room impulse response separating their distances. Without a loudness or room-distance cue, single-channel speech recognition models cannot reliably tell which speaker is the owner when both speak at once. Because of that physical limit, `CR-TalkOver` should be read alongside two complementary suites that reflect realistic seating distances: `CR-Cafe-EN` and `CR-Cafe-RU` (reverberant 4-talker cafe crowd at `+5` and `0 dB` with real room impulse responses) and the legacy `N6` `+5 dB` dry talk-over suite where the owner is louder than the bystander.

### Hold rows

| Suite | Sealed clips | Dev clips | Metric | What it measures |
|---|---:|---:|---|---|
| `H-Quiet-EN` | 500 | 160 | WER % | Clean English speech from held-out test speakers |
| `H-Quiet-RU` | 500 | 160 | WER % | Clean Russian speech from held-out test speakers |
| `H-Switch-EN-RU` | 500 | 160 | WER % | English and Russian mid-take switching |
| `H-Switch-EN-RU-EL` | 200 | 80 | WER % | English, Russian, and Greek mid-take switching |
| `H-Switch-EN-ES` | 200 | 80 | WER % | English and Spanish mid-take switching |
| `H-Switch-EN-DE` | 200 | 80 | WER % | English and German mid-take switching |
| `H-Switch-EN-FR` | 200 | 80 | WER % | English and French mid-take switching |
| `H-Greek-Quiet` | 200 | 80 | WER % | Clean Greek speech from held-out test speakers |
| `H-RealRoom-SVQ-EN` | 730 | 0 | WER % | All 730 Google SVQ real-room EN background-speech test clips (Voice Lock OFF ranking only) |
| `H-RealRoom-SVQ-RU` | 761 | 0 | WER % | All 761 Google SVQ real-room RU background-speech test clips (Voice Lock OFF ranking only) |
| `H-AMI-SDM` | 1,500 | 0 | WER % | Real far-field meeting-room English speech (AMI SDM test split) |

### Optional local research addendum

`CR-Sounds-Local-ESC50` (`2,000` clips from ESC-50, `CC-BY-NC-3.0`) can be built locally with `--include-local-esc50` for internal non-speech hallucination checks. It is never included in `manifest.public.json`, never exported publicly, and never used in training.

## Published results and training recipe

All committed research summaries live in [`results/`](results/) alongside the source-by-source license audit in [`DATA_LICENSES.md`](DATA_LICENSES.md):

| File | Description |
|---|---|
| [`DATA_LICENSES.md`](DATA_LICENSES.md) | Forensic license audit of every dataset, RIR bank, base checkpoint, and teacher model with license URLs |
| [`results/TRAINING_RECIPE.md`](results/TRAINING_RECIPE.md) | Complete clean-license training recipe for `openramble-voice-v4-cr2` (`cr-runA-hybrid` + `cr-polish-v2`), training source license table, dev-only selection tables, and final SHA-256 / S3 restore hashes |
| [`results/rivals-9-sealed-matrix.md`](results/rivals-9-sealed-matrix.md) | Full 9-rival baseline matrix across all `12,491` open sealed clips with Voice Lock OFF (note: the `OR-v4` column in that baseline table is the earlier pre-retrain `v4-final-C` baseline in the declared rival roster) |
| [`results/voice-v5.1-engine-0.76.md`](results/voice-v5.1-engine-0.76.md) | All 23 suites read again with Ramble 0.76.0, beside every other model, with CocktailASR-1 and GigaAM Multilingual v2 as the newest. [`page_engine_076.py`](page_engine_076.py) writes its table |
| [`results/apple-macos-27.md`](results/apple-macos-27.md) | The two speech models that macOS 27 offers to apps, on four English suites. The program is [`read_apple.swift`](read_apple.swift) |
| [`results/v4-cr2-sealed-q4-lock-off.md`](results/v4-cr2-sealed-q4-lock-off.md) | Final clean-license `openramble-voice-v4-cr2` (`Q4_K_M`, `3240900a`) on all `12,491` sealed clips, Voice Lock OFF, with paired 95% cluster-bootstrap CIs against all 9 rivals |
| [`results/v4-cr2-sealed-q4-lock-on.md`](results/v4-cr2-sealed-q4-lock-on.md) | Final `openramble-voice-v4-cr2` (`Q4_K_M`) on all `12,491` sealed clips with Voice Lock ON (includes note on synthetic multi-speaker `H-Switch-*` clips) |
| [`results/v4-cr2-sealed-q8-lock-off.md`](results/v4-cr2-sealed-q8-lock-off.md) | Final `openramble-voice-v4-cr2` (`Q8_0`, `171f2b0d`) on all `12,491` sealed clips, Voice Lock OFF |
| [`results/v4-cr2-sealed-q8-lock-on.md`](results/v4-cr2-sealed-q8-lock-on.md) | Final `openramble-voice-v4-cr2` (`Q8_0`) on all `12,491` sealed clips with Voice Lock ON |
| [`results/v4-cr2-legacy-judge-and-checks.md`](results/v4-cr2-legacy-judge-and-checks.md) | Legacy `judge.py` paired boards (`amiblind`, `joint-v1`, `N1` to `N6`, `X1`/`X3`, `other22`), 151-clip Dictation Bench, and 59.1-minute continuous take verification |
| [`results/voice-profile-report72.md`](results/voice-profile-report72.md) | One-shot Voice Profile evaluation on the sealed 72-speaker `report/` split (648 takes, 128.4 min) |
| [`results/voice-lock-reverb-review.md`](results/voice-lock-reverb-review.md) | Reverberant-room Voice Lock hardening review, unseen `reverb-test` before/after measurements, conformance fixture verification, and `ore.c` audit |

## Permissive sources and disjointness guarantees

Every open suite allows only `CC-BY-4.0`, `CC-BY-3.0`, `CC0-1.0`, `Public-Domain` / `US-PD`, `Apache-2.0`, `MIT`, or `CDLA-Permissive-1.0` sources (see [`DATA_LICENSES.md`](DATA_LICENSES.md)):

| Role | Dev split sources | Sealed split sources | License |
|---|---|---|---|
| English speech (owner, bystander, enrollment) | LibriSpeech `dev-clean` + `dev-other`, VoxPopuli EN `dev` | LibriSpeech `test-clean` + `test-other`, VoxPopuli EN `test` | CC-BY-4.0 / CC0-1.0 |
| Russian speech (owner, bystander, enrollment) | Common Voice 22 `ru` `dev`, RuLS `dev` | Common Voice 22 `ru` `test`, RuLS `test`, FLEURS `ru` `test` | CC0-1.0 / Public-Domain (US) / CC-BY-4.0 |
| Greek / ES / DE / FR speech | FLEURS `dev` (`el`, `es`, `de`, `fr`) | FLEURS `test` (`el`, `es`, `de`, `fr`), CV22 `test` | CC-BY-4.0 / CC0-1.0 |
| Room impulse responses | BUT ReverbDB (dev rooms), OpenSLR 28 `simulated_rirs` and OpenSLR 26 (dev rooms) | BUT ReverbDB (sealed rooms), OpenSLR 28 `simulated_rirs` and OpenSLR 26 (sealed rooms) | CC-BY-4.0 / Apache-2.0 *(never `real_rirs_isotropic_noises`)* |
| Non-speech sounds, music, cafe ambience | MUSAN `noise` and filtered `music` (dev files), RealMAN (dev), EigenScape (dev) | MUSAN `noise` and filtered `music` (sealed files), RealMAN (sealed), EigenScape (sealed) | CC-BY-4.0 *(per-dir `LICENSE` drops any `CC-BY-SA`/`NC`/`ND` music tracks)* |
| Real-room hold sets | None | Google SVQ `test`, AMI Corpus `SDM` `test` | CC-BY-4.0 |

`build_benchmark.py` enforces five hard assertions before writing a single WAV:

1. **License firewall.** Any non-permissive record (`CC-BY-NC-*`, `CC-BY-SA-*`, `ND`, missing license, or any path under OpenSLR 28 `real_rirs_isotropic_noises`) raises `LicenseError`. When loading `musan/music/`, `build_benchmark.py` inspects each subdirectory's `LICENSE` file and skips any `CC-BY-SA`, `NC`, or `ND` track while preserving `musan/noise` and `musan/speech` as-is.
2. **Training and legacy-board exclusion.** Passing `--exclude` with training manifests and the legacy `N1`, `N3`, `N6`, `codeswitch`, and `el_quiet` manifests blocks any overlapping speaker, normalized sentence, clip ID, recording ID, audio digest, or RIR room.
3. **Dev vs sealed disjointness.** Passing `--cross-check dev/manifest.json` when building `sealed` guarantees zero shared speakers, sentences, noise recordings, or RIR rooms between `dev` and `sealed`.
4. **Owner vs bystander disjointness.** Within each split, speakers are partitioned into strictly disjoint owner and bystander sets.
5. **Enrollment disjointness.** For every owner speaker, 2 clean utterances (`~12 s`) are reserved exclusively for `enrollments/<speaker>.wav` (used for Voice Profile `lock=on` evaluation) and never appear in any test clip.

## Pre-declared open rival roster

Every rival below is declared upfront in `spec.py` before running inference:

- `openai/whisper-large-v3`
- `openai/whisper-large-v3-turbo`
- `TheStageAI/thewhisper-large-v3-turbo`
- `nvidia/parakeet-tdt-0.6b-v3`
- `moondream/parakeet-ultra`
- `Qwen/Qwen3-ASR-1.7B`
- `CohereLabs/cohere-transcribe`
- `openramble-voice-v3` (`ore-cli`, `Q4_K_M` / `Q8_0`)
- `openramble-voice-v4` (`ore-cli`, `Q4_K_M` / `Q8_0`)

`score_benchmark.py` awards **`first`** on a row only when every declared rival has a valid, complete, SHA-256-verified run on that row and the candidate beats every rival strictly outside the paired 95% cluster-bootstrap interval. Missing or incomplete rivals report `blocked`.

## Reproducing the benchmark

### 1. Build `dev` and `sealed` splits (on a machine with >= 40 GB free disk)

```sh
# Build dev split (disjoint from training and legacy boards)
python3 build_benchmark.py \
  --config /mnt/v4data/crowded-rooms/sources-dev.json \
  --split dev \
  --exclude /mnt/v4data/manifests/train-*.jsonl /mnt/v4data/boards/legacy-*.json \
  --out /mnt/v4data/crowded-rooms/dev

# Build sealed split (disjoint from training, legacy boards, AND dev)
python3 build_benchmark.py \
  --config /mnt/v4data/crowded-rooms/sources-sealed.json \
  --split sealed \
  --exclude /mnt/v4data/manifests/train-*.jsonl /mnt/v4data/boards/legacy-*.json \
  --cross-check /mnt/v4data/crowded-rooms/dev/manifest.json \
  --out /mnt/v4data/crowded-rooms/sealed

# Verify every SHA-256 digest and public manifest hygiene
python3 build_benchmark.py --verify /mnt/v4data/crowded-rooms/sealed
```

### 2. Replay all declared rivals across 8 GPUs

```sh
# Example: shard Whisper large-v3-turbo across 8 H100 GPUs
for g in 0 1 2 3 4 5 6 7; do
  CUDA_VISIBLE_DEVICES=$g python3 replay_rivals.py \
    --root /mnt/v4data/crowded-rooms/sealed \
    --model openai/whisper-large-v3-turbo \
    --device cuda --batch 16 \
    --shard-index $g --num-shards 8 --resume \
    --out /mnt/v4data/crowded-rooms/preds/whisper-large-v3-turbo.s${g}.jsonl &
done
wait

python3 replay_rivals.py \
  --merge-shards /mnt/v4data/crowded-rooms/preds/whisper-large-v3-turbo.s*.jsonl \
  --out /mnt/v4data/crowded-rooms/preds/whisper-large-v3-turbo.jsonl

# Native OpenRamble GGUF replay via shipping ore-cli
python3 replay_rivals.py \
  --root /mnt/v4data/crowded-rooms/sealed \
  --model /mnt/v4data/exports/openramble-voice-v4-Q4_K_M.gguf \
  --model-name openramble-voice-v4 \
  --ore-cli /mnt/v4data/bin/ore-cli --threads 8 \
  --out /mnt/v4data/crowded-rooms/preds/openramble-voice-v4.jsonl
```

### 3. Score with paired 95% cluster-bootstrap CIs

```sh
uv run --quiet --with jiwer==4.0.0 --with numpy python3 score_benchmark.py \
  --manifest /mnt/v4data/crowded-rooms/sealed/manifest.json \
  --candidate openramble-voice-v4=/mnt/v4data/crowded-rooms/preds/openramble-voice-v4.jsonl \
  --rivals \
    openai/whisper-large-v3=/mnt/v4data/crowded-rooms/preds/whisper-large-v3.jsonl \
    openai/whisper-large-v3-turbo=/mnt/v4data/crowded-rooms/preds/whisper-large-v3-turbo.jsonl \
    TheStageAI/thewhisper-large-v3-turbo=/mnt/v4data/crowded-rooms/preds/thewhisper-large-v3-turbo.jsonl \
    nvidia/parakeet-tdt-0.6b-v3=/mnt/v4data/crowded-rooms/preds/parakeet-tdt-0.6b-v3.jsonl \
    moondream/parakeet-ultra=/mnt/v4data/crowded-rooms/preds/parakeet-ultra.jsonl \
    Qwen/Qwen3-ASR-1.7B=/mnt/v4data/crowded-rooms/preds/qwen3-asr-1.7b.jsonl \
    CohereLabs/cohere-transcribe=/mnt/v4data/crowded-rooms/preds/cohere-transcribe.jsonl \
    openramble-voice-v3=/mnt/v4data/crowded-rooms/preds/openramble-voice-v3.jsonl \
  --lock off \
  --out /mnt/v4data/crowded-rooms/report-lock-off
```

## Live installed app capture protocol (macOS)

Offline open-model replays never stand in for live installed apps. To compare installed macOS dictation apps (`OpenRamble`, `Apple Dictation`, `FluidVoice Pro`, `MacWhisper`, and `Superwhisper`) on the same sealed clips, follow five steps:

1. **Same hardware and audio path.** Run every app on the same Mac using a virtual loopback input device (for example BlackHole 2ch at 16 kHz or 48 kHz mono) or calibrated speaker-to-mic room playback with identical gain and silence padding (`0.5 s` lead-in and `0.75 s` tail).
2. **Blind playback list.** Feed clips strictly from `manifest.public.json` in fixed order with no reference text on the capture machine.
3. **Separate Voice Profile track.** Run all apps with default settings (`lock=off`) first. For `lock=on` tests on `CR-Bystander-*` and `CR-Ramble-Pause-*`, enroll each owner speaker using that speaker's exact `enrollments/<speaker>.wav` file before playing that speaker's clips, and record `"lock": "on"` and `"profile_protocol"` in `run.json`. Exclude `H-RealRoom-SVQ-*` and synthetic multi-speaker `H-Switch-*` suites from `lock=on` ranking.
4. **Capture receipt format.** Store each app's run in its own directory with two files:
   - `run.json`: `{"name", "version", "device", "platform": "macOS", "kind": "app", "date", "lock": "off"|"on", "released": true, "protocol": "blackhole-loopback-16k"}`
   - `predictions.jsonl`: one line per clip containing `{"id", "suite", "audio_sha256", "text", "status": "ok", "exit_code": 0, "decoded_seconds": <float>}`.
5. **Score separately.** Run `score_benchmark.py --declared-rivals "Apple Dictation" "FluidVoice Pro" "MacWhisper" "Superwhisper"` so live app rankings never mix with offline GPU model replays.

## Running unit tests

```sh
uv run --quiet --with jiwer==4.0.0 --with numpy python3 -B -m unittest discover -s tests -v
```
