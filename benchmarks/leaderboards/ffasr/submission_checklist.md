# FFASR leaderboard submission checklist

Treble Technologies and Hugging Face run the Far-Field Automatic Speech Recognition (FFASR) leaderboard on private furnished-room audio checked against a measured physical room (14 wave-based simulated rooms, plus measured room validation). Treble executes every model on one NVIDIA L4 GPU with batch size 1 and supports standard NeMo `.nemo` archives out of the box.

## Why FFASR requires a clean `.nemo` archive

OpenRamble Voice v3 and v4 are fine-tuned from `moondream/parakeet-ultra` and `nvidia/parakeet-tdt-0.6b-v3`. On Hugging Face, OpenRamble publishes `model.safetensors`, `config.json`, and `tokenizer.json`, which include three extra `vad_head.*` tensors used by `ore` for long-audio pause segmentation.

Stock NeMo's `ASRModel.from_pretrained` and `EncDecRNNTBPEModel.restore_from` load `model_weights.ckpt` with `strict=True`. If `vad_head.*` tensors remain inside `model_weights.ckpt`, Treble's stock NeMo loader fails with an unexpected key error. The `.nemo` archive for FFASR must therefore keep only the exact Parakeet TDT 0.6B v3 encoder, decoder, joint, and preprocessor weights.

## Pre-submission checklist

1. **Export a clean `.nemo` archive from the trained checkpoint.**
   - Start from `nvidia/parakeet-tdt-0.6b-v3`'s `model_config.yaml` and SentencePiece tokenizer files (`tokenizer.model`, `tokenizer.vocab`, `vocab.txt`).
   - Map all `encoder.*`, `decoder.*`, `joint.*`, and `preprocessor.*` tensors from the trained checkpoint into `model_weights.ckpt` in `float32` (or `bfloat16` if desired; verify zero NaN/Inf).
   - Strip `vad_head.*` keys before saving `model_weights.ckpt` so stock NeMo loads cleanly without a custom evaluator.
2. **Verify the archive locally before uploading.**
   - Run `benchmarks/leaderboards/ffasr/verify_nemo_export.py --nemo path/to/openramble-voice-v4.nemo`.
   - Confirm all required members exist (`model_config.yaml`, `model_weights.ckpt`, tokenizer files), zero `vad_head.*` or unknown keys remain, zero NaN or Inf values exist, and tensor counts match `nvidia/parakeet-tdt-0.6b-v3`.
   - If NeMo is installed in your training environment, run with `--run-nemo --wav sample.wav --ore-cli build/ore-cli --gguf openramble-voice-v4-F32.gguf` to verify transcript parity between NeMo and `ore-cli`.
3. **Upload the verified `.nemo` file to Hugging Face Hub.**
   - Place the `.nemo` file in the model repo (`mikwiseman/openramble-voice-v3` or `mikwiseman/openramble-voice-v4`) alongside the safetensors checkpoint, or in a dedicated `-nemo` repo if you prefer separate download traffic.
   - Verify the repo is public (non-gated) and carries the `CC BY 4.0` license tag and complete model card.
4. **Submit on the FFASR Space Submit tab.**
   - Open the FFASR leaderboard Space on Hugging Face and navigate to the Submit tab.
   - Paste the exact Hugging Face model ID (for example `mikwiseman/openramble-voice-v4`).
   - Enter a monitored contact email address (required by Treble).
   - Leave custom evaluator blank (stock NeMo Parakeet TDT loader applies automatically when `.nemo` is clean).
   - Set base model to `nvidia/parakeet-tdt-0.6b-v3` and note `non-gated`.
   - In notes, state clearly that this is a standard `EncDecRNNTBPEModel` fine-tune of Parakeet TDT 0.6B v3 with no architectural changes.
5. **Record the published columns after Treble completes the L4 run.**
   - Capture the overall FFASR average, near-field WER, high SNR (>14 dB), mid SNR (8 to 12 dB), low SNR (<6 dB), measured room, simulated room, and moving talker columns.
   - Reference baselines from the leaderboard for context (all under 1B parameters): Cohere Transcribe 2 nano `12.9`, Granite 5.0 470M `15.8`, Rumble-2-Flash `16.2`, Fluid Speech Pro `16.5`, Qwen3-ASR-0.6B `17.0`, Parakeet v2 `17.5`, Parakeet v3 `18.3`.
   - Do not claim a far-field lead unless Treble's published row beats the competing small models.
