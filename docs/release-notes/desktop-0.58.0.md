# Ramble for Windows and Linux 0.58.0

Ramble 0.58.0 upgrades desktop dictation to OpenRamble Voice v5.2 (`Q8_0`, about 1166 MB across 25 European languages) and updates the local `ore` speech engine. Existing Voice v5 installs keep dictating while Voice v5.2 downloads and verifies in the background, and are removed only after Voice v5.2 is ready.

What changed:

- OpenRamble Voice v5.2 uses a 42-layer FastConformer encoder with in-encoder target-speaker conditioning (`TS-FastConformer`), trained on expanded conversational English, Russian, European language, real-room, and vocal-music audio.
- The local `ore` speech engine adds calibrated beam decoding (`beam width 4 with token reward 0.0 and zero-init 42-layer FastConformer support`) and runs the 42-layer `Q8_0` model locally on CPU with no internet connection after download.
- Full sealed benchmark numbers, known trade-offs, and dataset credits are published in `research/crowded-rooms-2026-12/results/voice-v5.2.md`, `THIRD_PARTY_LICENSES.md`, and the `mikwiseman/openramble-voice-v5-gguf` model card on Hugging Face.
