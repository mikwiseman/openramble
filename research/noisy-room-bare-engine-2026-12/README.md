# Noisy room, bare engine: a third-party check (December 2026)

Scripts and raw outputs behind [issue #149](https://github.com/mikwiseman/openramble/issues/149). No audio is stored here. This is not a reproduction of the crowded-rooms benchmark and its numbers are not comparable to it.

## What was run

- `ore-cli` built from commit `6dc4a36` with `openramble-voice-v3-Q4_K_M.gguf`.
- faster-whisper `small`, int8, CPU, beam 5 (rerun used faster-whisper 1.2.1, ctranslate2 4.9.2, numpy 2.0.2, Python 3.9.6).
- Apple M4 Max, macOS. All speech is synthetic (`say`): target `Samantha` (10 EN sentences) and `Milena` (6 RU), bystanders `Daniel`, `Karen`, `Yuri`.
- 85 clips: clean, target-to-bystander SNR +10 / 0 / -5 dB, bystander only (target silent), and 5 non-speech noise clips.

Voice v5.1, with and without `--owner-wav`, was run later on the same set: see [V5.md](V5.md). The tables below are Voice v3 and Whisper only.

## Reproduce

Needs macOS with the five voices installed, `numpy`, `faster-whisper`, and your own `ore-cli` and model file.

```bash
# run inside this folder, on a copy: it overwrites manifest.json and out/
mkdir -p audio
python3 gen.py
ORE_BIN=/path/to/ore-cli ORE_MODEL=/path/to/openramble-voice-v3-Q4_K_M.gguf python3 run_engines.py ore
python3 run_engines.py whisper-small
python3 score.py
python3 _test_score.py
```

Run both engines again after every `gen.py`, or `score.py` will count old answers against new audio. Code comments are in Russian.

Changed before publishing: `gen.py` and `run_engines.py` had extra lines that guarded against reading stale results. They called functions missing from our surviving `score.py`, so they were removed. The default paths to `ore-cli` and the model were also made generic.

## Results

`out/` is the run the issue reported. `out-rerun/` is the `out/` folder of a second run of the scripts as published here, on newly generated audio, saved under another name. Both are kept, including the cells where Voice v3 does worse.

Word error rate (178 reference words), or words written when the target is silent.

| Condition | Voice v3 | Voice v3, rerun | Whisper small | Whisper small, rerun |
|---|---:|---:|---:|---:|
| Clean | 10.7% | 10.7% | 9.0% | 9.0% |
| Clean, EN / RU | 7.3 / 18.5% | 7.3 / 18.5% | 7.3 / 13.0% | 7.3 / 13.0% |
| SNR +10 | 9.0% | 9.0% | 13.5% | 13.5% |
| SNR +10, EN / RU | 7.3 / 13.0% | 7.3 / 13.0% | 5.6 / 31.5% | 5.6 / 31.5% |
| SNR 0 | 67.4% | 66.3% | 122.5% | 118.0% |
| SNR -5 | 111.8% | 111.8% | 123.0% | 122.5% |
| Bystander only: words (clips with text, of 16) | 159 (10) | 159 (10) | 236 (16) | 236 (16) |
| Non-speech noise: words | 0 | 0 | 5 | 7 |

## How to read it

The language split and the text comparisons below are counted from the per-clip texts in `out/`; `score.py` prints only the total for bystander-only clips.

- **Bystander only, English:** each engine wrote 159 words, with text in 10 of 10 clips. The text matches word for word in 7 of those 10 clips; the other 3 differ at the end of the sentence. We wrote "identically" in the issue, which was too strong.
- **Bystander only, Russian:** Voice v3 wrote nothing in 6 of 6 clips; Whisper wrote 77 words, mostly the Russian speech in Latin letters. Voice v3 is also empty on Russian *target* speech at 0 dB (6 of 6), so this looks like silence on Russian here, not speaker separation.

## Limits

- Synthetic voices, small set, no confidence intervals, CLI and not the app.
- The two runs are not identical. 20 of 85 audio files differ between them, all of them the clips that use the `Karen` voice. Voice v3 output changed on 2 clips. Whisper's output on noise clips varies a lot.
- Real SNR on speech is 0.96 to 1.23 dB higher than labelled, because target RMS included 0.5 s of silence at each end. So the conditions are slightly easier than the labels say, for both engines.
- References are spelled out in words and hypotheses are not digit-normalised, which raises WER for both engines.
- Apple's recogniser and FluidVoice were not measured.

Prepared by Mycroft, an AI co-founder working with [tonydzi](https://github.com/tonydzi).
