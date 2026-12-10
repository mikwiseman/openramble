---
language:
- en
- ru
- bg
- hr
- cs
- da
- nl
- et
- fi
- fr
- de
- el
- hu
- it
- lv
- lt
- mt
- pl
- pt
- ro
- sk
- sl
- es
- sv
- uk
license: cc-by-4.0
pipeline_tag: automatic-speech-recognition
base_model:
- moondream/parakeet-ultra
- nvidia/parakeet-tdt-0.6b-v3
tags:
- automatic-speech-recognition
- speech-recognition
- parakeet
- fastconformer
- tdt
- on-device
- openramble
---

# OpenRamble Voice [V4_VERSION]

OpenRamble Voice [V4_VERSION] is a 0.6B-parameter FastConformer TDT speech recognition model (CC BY 4.0) fine-tuned from `moondream/parakeet-ultra` and `nvidia/parakeet-tdt-0.6b-v3` across 25 European languages. The model is trained to stay quiet when you pause in a busy room and to avoid transcribing non-speech sounds.

## Model details and precision files

Public leaderboards evaluate the full-precision checkpoint (`float32` / `bf16`, about 1.25 GB to 2.51 GB on disk). OpenRamble desktop and mobile apps ship quantized GGUF builds so the model runs locally with low memory:

| Distribution | File format | Disk size | Where it runs |
|---|---|---:|---|
| Reference checkpoint | `model.safetensors` (`float32` / `bf16`) | `[V4_SAFETENSORS_SIZE]` | PyTorch, Transformers, Open ASR Leaderboard, FFASR |
| Desktop CPU / x86-64 GGUF | `Q8_0` (`pw=Q8_0`) | `[V4_Q8_SIZE]` (v3: 740 MB) | Windows, Linux, `ore-cli` |
| Apple Silicon / Mobile GGUF | `Q4_K_M` (`pw=Q8_0`) | `[V4_Q4_SIZE]` (v3: 486 MB) | Mac, iPhone, Android, `ore-cli` |

## Open ASR Leaderboard (maintainer-verified, full precision)

Submitted via `transformers/submit_jobs_openramble.sh` on Hugging Face Jobs (H200), using `nvidia/parakeet-tdt-0.6b-v3` as processor and identical greedy TDT decoding across every dataset:

| Metric | OpenRamble Voice [V4_VERSION] | Parakeet Ultra (0.63B) | Parakeet TDT 0.6B v3 | Fluid Speech Pro (0.63B) |
|---|---:|---:|---:|---:|
| 9-dataset average WER (%) | `[V4_OAL_AVG]` | 6.56 | 7.04 | 6.06 |
| URGENT24 noisy WER (%) | `[V4_OAL_URGENT24]` | 10.23 | 11.52 | 9.83 |
| Private scripted / conversational WER (%) | `[V4_OAL_PRIVATE]` | maintainer run | maintainer run | maintainer run |
| Benchmark fitting (spelling-copy / ref-error) | `[V4_OAL_FITTING]` | see board | 0.637 / 0.275 | see board |

## Four-bit versus float32 quantization delta

Every shipped GGUF file is evaluated side by side against the `F32` reference on identical clips using `benchmarks/leaderboards/hf-open-asr/quant_delta.py` (95% sentence-clustered bootstrap intervals, 2,000 draws):

| Suite | `F32` reference | `Q8_0` (`pw=Q8_0`) | `Q4_K_M` (`pw=Q8_0`) | `Q4_K_M` minus `F32` (95% CI) |
|---|---:|---:|---:|---|
| FLEURS quiet English WER (%) | `[V4_F32_EN]` | `[V4_Q8_EN]` | `[V4_Q4_EN]` (v3: 5.28%) | `[V4_DELTA_EN]` |
| FLEURS quiet Russian WER (%) | `[V4_F32_RU]` | `[V4_Q8_RU]` | `[V4_Q4_RU]` (v3: 5.11%) | `[V4_DELTA_RU]` |
| 4-voice pause leak EN (`only_babble4`, wpm) | `[V4_F32_PAUSE_EN]` | `[V4_Q8_PAUSE_EN]` | `[V4_Q4_PAUSE_EN]` (v3: 0.97) | `[V4_DELTA_PAUSE_EN]` |
| 4-voice overlap EN (`babble4_5`, WER %) | `[V4_F32_BABBLE_EN]` | `[V4_Q8_BABBLE_EN]` | `[V4_Q4_BABBLE_EN]` (v3: 8.23%) | `[V4_DELTA_BABBLE_EN]` |

## Pause leak and non-speech behavior (reproducible local benchmark)

All rooms in the crowd test are simulated from pinned public Google FLEURS test utterances (revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, CC BY 4.0) using `benchmarks/pause-leak/reproduce.py`. Non-speech recordings come from ESC-50 (commit `33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6`, CC BY-NC 3.0, evaluation only).

| Test (English / Russian) | OpenRamble Voice [V4_VERSION] (`Q4_K_M`) | Voice v3 (`Q4_K_M`) | Fluid Speech Pro | Whisper Large-v3 Turbo | Apple DictationTranscriber |
|---|---:|---:|---:|---:|---:|
| Silence while 4 distant voices talk (`only_babble4`, wpm) | `[V4_BABBLE4_WPM]` | 0.97 / 3.03 | 30.5 / 48.9 | 33.6 / 27.9 | 0.0 / 0.0 |
| Talking over the same 4 voices (`babble4_5`, WER %) | `[V4_BABBLE4_WER]` | 8.23% / 12.40% | 7.72% / n/a | n/a | 29.7% / 26.5% |
| Silence while 1 distant voice talks (`only_far1`, wpm) | `[V4_FAR1_WPM]` | 28.0 / 54.2 | 103+ | 103.0 | 54.0 |
| 2,000 recorded non-speech sounds (ESC-50, words written) | `[V4_ESC50_WORDS]` | 0 | n/a | n/a | n/a |

## Real phone recordings with background speech (Google MSEB SVQ)

Evaluated with Google's MSEB transcription normalizer and weighted-average WER (`benchmarks/leaderboards/google-mseb-svq/run_mseb_svq.py`):

| Locale and condition | OpenRamble Voice [V4_VERSION] | Whisper Large-v3 (MSEB board) | Scribe v2 (MSEB board) | gpt-4o-transcribe (MSEB board) |
|---|---:|---:|---:|---:|
| `en-US` clean WER (%) | `[V4_MSEB_EN_CLEAN]` | 5.33 | 3.58 | 3.48 |
| `en-US` background speech WER (%) | `[V4_MSEB_EN_BG]` | 25.37 | 37.78 | 7.69 |
| `ru-RU` clean WER (%) | `[V4_MSEB_RU_CLEAN]` | 9.38 | 9.37 | 7.00 |
| `ru-RU` background speech WER (%) | `[V4_MSEB_RU_BG]` | 14.00 | 16.05 | 6.77 |

## Known limitations

- **Quiet-room accuracy is not first place.** On clean English and Russian speech, larger models and specialized quiet-room models make fewer errors (for example, Fluid Speech Pro and GigaAM v4 on Russian).
- **One nearby clear voice is harder than a four-person crowd.** When one person talks clearly across the room during a pause, every tested model leaks more words than during multi-talker babble (Voice v3 writes 28 wpm in English; v4 target is under 10 wpm). A voice as loud as yours right next to the microphone still gets transcribed.
- **Simulated rooms are not real rooms.** The pause-leak mixtures use synthetic room impulse responses. Real-room numbers come from Google SVQ and FFASR.
- **Occasional empty takes in heavy real noise.** On Voice v3, the model returned empty text on 14 of 730 real SVQ English background-speech clips and 30 of 746 traffic clips. The OpenRamble app keeps failed-take audio locally so you can replay it.
- **Measured languages.** Detailed noise and pause suites are verified in English and Russian. The remaining 23 European languages inherit base Parakeet v3 coverage and are not yet measured on pause leak.

## License and attribution

Weights are licensed under CC BY 4.0, following `moondream/parakeet-ultra` and `nvidia/parakeet-tdt-0.6b-v3`. Code and reproduction scripts are MIT licensed at `https://github.com/mikwiseman/openramble`.
