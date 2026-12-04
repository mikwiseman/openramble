# Field Muting Evidence — `openramble-voice-v2-gguf` (2026-12-03)

Observed in real daily MacBook dictation (`SupportLogs/events-2026-12-03.jsonl`, built-in microphone, 48 kHz -> 16 kHz mono):

- **Drop rate:** `4 / 71` takes (**5.6%**) returned `0 chars` (`dictationUnrecognized` -> `"Nothing was recognized — the recording is in History."`).
- **All 4 dropped takes contained clear foreground speech** (`2.28–5.96 s`, `peak 0.112–0.236`, `rms 0.018–0.026`, i.e., `-35` to `-31 dBFS`).
- **Model comparison on the exact 4 WAVs (zero transcripts logged):**
  - `openramble-voice-v2-gguf` (Ship 2 `Q4_K_M`): **0 / 4** (`0w, 0w, 0w, 0w`) — identical across Metal, NEON, generic CPU, greedy, `beam=4`, and `beam=8`.
  - `parakeet-ultra-gguf`: **4 / 4** (`8w LATIN`, `6w CYRILLIC+LATIN`, `8w LATIN`, `4w LATIN`).
  - `parakeet-tdt-0.6b-v3-gguf`: **4 / 4** (`8w LATIN`, `7w CYRILLIC`, `8w LATIN`, `4w LATIN`).
- **Cliff behavior:** Small input perturbations flipped all 4 clips from `0w` back to full output (`trim_lead_0.3s -> 6w`, `+60ms -> 7w`, `+200ms -> 7w`, `gain_2x / trim_end_0.5s -> 3w`), confirming a clip-wide FastConformer encoder blank-suppression cliff rather than a decoder or Metal kernel bug.
- **Alignment with Ship 4 (`b4v2`):** 3 of the 4 muted clips were English and 1 was Russian/English code-switched — directly matching the `0652bfde` (`ore voice v3`) finding that 100%-English AMI/MUSAN `empty=True` background voices caused Stage B to suppress English foreground speech.

**Action for Ship 4 (`b4v2`) gate:** Verify `0` empty clips on clean/mildly reverberant solo MacBook built-in mic English and RU/EN takes before shipping Voice v3.
