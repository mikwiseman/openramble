# Google MSEB SVQ speech transcription submission kit

Google's Massive Sound Embedding Benchmark (MSEB) hosts the only public, real-recording benchmark for speech recognition in background speech (`google/svq`, CC BY 4.0). People read short questions into real phones across four conditions: quiet rooms (`clean`), music or television (`media_noise`), moving vehicles (`traffic_noise`), and a second device playing speech (`background_speech`).

## Submission structure

A pull request to `https://huggingface.co/spaces/google/mseb-leaderboard` adds one folder under `results/<model-slug>/` containing:

- `model.json` with required metadata (`name`, `url`, `org`, `architecture`, `params`, `model_type`, `open_weights`).
- `SVQEnUsSpeechTranscription.jsonl` with five JSONL lines covering `en-US` overall and each of the four acoustic conditions (`clean`, `media_noise`, `traffic_noise`, `background_speech`).
- `SVQRuRuSpeechTranscription.jsonl` with five JSONL lines covering `ru-RU` overall and each of the four acoustic conditions.

## Important details before running

- **Locale filtering.** Google's `SVQEnUsSpeechTranscription` task scores `locale == "en_us"` utterances only, not the other four English SVQ locales (`en_au`, `en_gb`, `en_in`, `en_ph`). `run_mseb_svq.py` filters strictly to `en_us` and `ru_ru` to match Google's evaluator.
- **Exact text normalizer.** Google's `mseb/evaluators/transcription_evaluator.py` applies Whisper's `EnglishTextNormalizer` for `en_us` and `BasicTextNormalizer` for `ru_ru`. Always install `whisper-normalizer` and `jiwer==4.0.0` before quoting any MSEB score.
- **Precision disclosure.** State the exact precision evaluated (`F32` checkpoint or `Q4_K_M` shipped GGUF) in `model.json` and the pull request description.

## Usage

Run on the full SVQ `en_us` and `ru_ru` sets with `ore-cli`:

```bash
uv run --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 --with numpy \
  python3 benchmarks/leaderboards/google-mseb-svq/run_mseb_svq.py \
  --model ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \
  --model-slug openramble-voice-v3-q4km \
  --model-name "OpenRamble Voice v3 (Q4_K_M)" \
  --model-url "https://huggingface.co/mikwiseman/openramble-voice-v3-gguf" \
  --out-dir ./results/mseb
```

Validate locally against every check enforced by Google's `mseb/leaderboard/validate_results.py`:

```bash
python3 benchmarks/leaderboards/google-mseb-svq/validate_mseb_schema.py \
  --results-dir ./results/mseb \
  --model openramble-voice-v3-q4km
```

For a fast smoke verification on 20 clips per condition:

```bash
uv run --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 --with numpy \
  python3 benchmarks/leaderboards/google-mseb-svq/run_mseb_svq.py \
  --model ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \
  --model-slug openramble-voice-v3-smoke \
  --limit 20 \
  --out-dir /tmp/mseb-smoke
```
