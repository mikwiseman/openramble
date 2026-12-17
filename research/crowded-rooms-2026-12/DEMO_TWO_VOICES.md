# Reproducible two-voice demo for Voice Profile

This guide shows how to run OpenRamble's offline two-voice verification demo on any Mac, Linux, or Windows computer with a shipped `TS-FastConformer` GGUF model and `weight.bin`.

## What the demo tests

Two people speak conflicting appointments at the same time in one mono 16 kHz WAV file. For example, Speaker A says "Move the meeting with Elena to Tuesday at three thirty", and Speaker B says "Move the meeting with Marcus to Thursday at eleven fifteen".

The script `demo_two_voices.py` builds 6 deterministic mixes from those two recordings so loudness and timing cannot trick the model:

| # | Mix ID | Loudness (A vs B) | Start order | What it checks |
|---:|---|---:|---|---|
| 1 | `equal_0db_simultaneous` | `0.0 dB` | Simultaneous (`0.0 s / 0.0 s`) | Pure voice identity tie where volume and timing are equal |
| 2 | `a_louder_5db_simultaneous` | `+5.0 dB` | Simultaneous (`0.0 s / 0.0 s`) | Profile B extracts the quieter Speaker B under louder Speaker A |
| 3 | `b_louder_5db_simultaneous` | `-5.0 dB` | Simultaneous (`0.0 s / 0.0 s`) | Loudness reversed so Profile A extracts quieter Speaker A under louder Speaker B |
| 4 | `equal_0db_a_first_1s` | `0.0 dB` | A starts `1.0 s` first | Profile B ignores Speaker A's one-second solo head start |
| 5 | `equal_0db_b_first_1s` | `0.0 dB` | B starts `1.0 s` first | Start order reversed so Profile A ignores Speaker B's solo head start |
| 6 | `b_louder_5db_a_first_1s` | `-5.0 dB` | A starts `1.0 s` first | Conflicting cues where Speaker A starts first and Speaker B interrupts louder |

For each of the 6 mixes, `demo_two_voices.py` runs native `ore-cli` offline four times on the exact same mixed WAV file:

1. **Voice Profile OFF.** Runs `ore-cli run MODEL.gguf MIX.wav THREADS` with no speaker conditioning.
2. **Profile A.** Runs `ore-cli run MODEL.gguf MIX.wav THREADS --owner-wav enroll_profile_a.wav --speaker-weights weight.bin`.
3. **Profile B.** Runs `ore-cli run MODEL.gguf MIX.wav THREADS --owner-wav enroll_profile_b.wav --speaker-weights weight.bin`.
4. **Profile C (absent).** Runs `ore-cli run MODEL.gguf MIX.wav THREADS --owner-wav enroll_profile_c_absent.wav --speaker-weights weight.bin`, using a third speaker who never speaks in any mix.

A mix passes when Profile A writes every Speaker A slot (`Name`, `Day`, `Time`) with zero Speaker B leaks, Profile B writes every Speaker B slot with zero Speaker A leaks, and absent Profile C emits at most one word with zero leaked slots.

## Prerequisites

Build `ore-cli` from this repository:

```sh
cmake -S engine -B build-engine -DCMAKE_BUILD_TYPE=Release
cmake --build build-engine --target ore-cli -j
```

You also need two local model files:

- A shipped `TS-FastConformer` GGUF model (for example `openramble-voice-v4-ts-Q4_K_M.gguf` or `Q8_0.gguf`).
- The OpenRamble speaker embedder file `weight.bin` (`7,243,904` bytes).

## Option 1: run with your own recorded appointments

Record five clean 16 kHz mono PCM-16 WAV files from three distinct people:

- `speaker_a.wav` and `enroll_a.wav` from Speaker A (separate recordings, enrollment at least 3 to 10 seconds of normal speech).
- `speaker_b.wav` and `enroll_b.wav` from Speaker B (separate recordings, enrollment at least 3 to 10 seconds).
- `enroll_c.wav` from a third person who is absent from the mixes.

`demo_two_voices.py` rejects duplicate speaker IDs, duplicate WAV files, identical audio SHA-256 digests, silent clips, and enrollments shorter than `0.35 s`.

Run the full 6-mix verification and generate the offline report bundle:

```sh
uv run --offline --with numpy --with soundfile python3 research/crowded-rooms-2026-12/demo_two_voices.py \
  --ore-cli build-engine/ore-cli \
  --model /path/to/openramble-voice-ts-Q4_K_M.gguf \
  --speaker-weights /path/to/weight.bin \
  --speaker-a-wav recordings/speaker_a.wav \
  --speaker-b-wav recordings/speaker_b.wav \
  --enroll-a-wav recordings/enroll_a.wav \
  --enroll-b-wav recordings/enroll_b.wav \
  --enroll-c-wav recordings/enroll_c.wav \
  --speaker-a-name "Elena" \
  --speaker-b-name "Marcus" \
  --speaker-c-name "Absent speaker" \
  --slots-a "Name=Elena,Day=Tuesday,Time=three thirty|3 30" \
  --slots-b "Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15" \
  --threads 4 \
  --out /tmp/two-voices-demo
```

Add `--embed-audio` if you want one portable HTML file with embedded base64 WAV audio instead of relative `audio/` file links.

## Option 2: auto-pick a deterministic permissive 3-speaker set

If you have an unpacked Crowded-Rooms `dev` directory (or any CC-BY, CC0, or Public Domain directory containing `manifest.json`), let `demo_two_voices.py` pick three distinct permissive speakers deterministically and extract disjoint keywords from their transcripts:

```sh
uv run --offline --with numpy --with soundfile python3 research/crowded-rooms-2026-12/demo_two_voices.py \
  --ore-cli build-engine/ore-cli \
  --model /path/to/openramble-voice-ts-Q4_K_M.gguf \
  --speaker-weights /path/to/weight.bin \
  --auto-dir /path/to/crowded-rooms/dev \
  --lang en \
  --seed 20261217 \
  --threads 4 \
  --out /tmp/two-voices-demo
```

## Outputs

The script writes a self-contained folder under `--out`:

- `audio/enroll_profile_*.wav`: normalized 16 kHz mono enrollment clips for Speakers A, B, and C.
- `audio/mix_01_*.wav` through `audio/mix_06_*.wav`: the 6 deterministic mixed clips.
- `two_voices_report.json`: machine-readable provenance, SHA-256 digests, measured SNRs, per-cell commands, timings, and flip scores.
- `two_voices_report.md`: plain Markdown table suitable for GitHub issues, pull requests, and release notes.
- `two_voices_demo.html`: offline interactive comparison page with `<audio controls>` players and side-by-side transcripts for OFF, Profile A, Profile B, and absent Profile C. Open it directly in any browser with no server or network connection.

## Running the unit tests

```sh
uv run --offline --with pytest --with numpy --with soundfile \
  pytest -v research/crowded-rooms-2026-12/tests/test_demo_two_voices.py
```

To run the full benchmark test suite together with the two-voice demo tests:

```sh
uv run --offline --with pytest --with numpy --with soundfile --with jiwer==4.0.0 \
  pytest -v research/crowded-rooms-2026-12/tests/
```
