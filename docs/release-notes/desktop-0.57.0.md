# OpenRamble for Windows and Linux 0.57.0

OpenRamble 0.57.0 upgrades desktop dictation to OpenRamble Voice v5 (`Q8_0`, about 894 MB across 25 European languages). Voice v5 conditions its FastConformer speech encoder directly on your enrolled voice (`TS-FastConformer`) using your local speaker profile (`weight.bin`), instead of filtering out nearby speakers only after transcription. Existing Voice v4 installs keep dictating while Voice v5 downloads and verifies in the background, and are removed only after Voice v5 is ready.

OpenRamble 0.57.0 also includes two fixes in the `ore` speech engine:

- Fixed `ore_speaker_embed` so sliding 2 second cepstral mean normalization matches live speaker scanning when enrollment audio contains silence padding. Removing the mismatch prevents enrollment poisoning that caused empty outputs on Russian and quiet takes with Voice Profile turned on.
- Updated `recover_isolated` to use geometric mean token confidence instead of a raw product across tokens, so valid multi-word fragments in noisy speech are not dropped, and shared the cross-platform Voice Profile post-filter policy helper (`ore_speaker_use_post_filter`).

Full sealed benchmark numbers, losses, and dataset attributions are published in `README.md`, `THIRD_PARTY_LICENSES.md`, and the `mikwiseman/openramble-voice-v5-gguf` model card on Hugging Face.
