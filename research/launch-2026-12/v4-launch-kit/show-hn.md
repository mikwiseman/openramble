# Show HN draft (Wave 1)

## Title options (under 80 characters)

- Option A (73 chars, recommended): `Show HN: OpenRamble, free offline dictation that stays quiet in a pause`
- Option B (77 chars): `Show HN: OpenRamble (MIT, C11/Metal engine, 0.6B model for noisy room pauses)`
- Option C (72 chars): `Show HN: OpenRamble, offline dictation with its own C engine and model`

Target URL: `https://github.com/mikwiseman/openramble` (developers inspect code and benchmarks immediately).

## Maker first comment

Hi HN, I am Mik, and I build OpenRamble.

I dictate most of my prompts to coding agents and most of my writing, usually in cafés or open rooms rather than a quiet desk. Dictation kept breaking in four specific ways: a 10-minute ramble would time out or vanish on silence, pausing while nearby people talked would dump their sentences into my cursor, technical names like "Qwen 3" or "TestFlight" came out wrong offline, and cloud cleanup models would rewrite my prompt or drop the word "not".

So I built OpenRamble with two open pieces instead of wrapping Whisper or a cloud API:

1. Our own speech engine (`ore`, ~7,300 lines of C11 plus a Metal backend, zero external runtime dependencies, MIT). On identical base Parakeet TDT 0.6B v3 weights across 200 English and Russian FLEURS clips on an M4 Pro, `ore` Metal runs at 52.8 ms median (174x real time, 5.75% WER, 62 MB peak RSS) versus 59.6 ms for FluidAudio CoreML (6.72% WER, 9 lost words), 100.2 ms for `transcribe.cpp` Metal, and 161.9 ms for `parakeet-mlx`. On busy CPUs across Windows, Linux, and Mac CI runners, it is 3x to 32x faster than `transcribe.cpp` because worker threads pull from a shared counter. CI checks every symbol imported by `libore.a` to enforce that recognition cannot touch the network.
2. Our own 0.6B FastConformer TDT speech model (CC BY 4.0, fine-tuned from Moondream's Parakeet Ultra and NVIDIA Parakeet TDT 0.6B v3, 486 MB at 4-bit on Mac/iPhone and 740 MB at 8-bit on Windows/Linux). It is trained with multi-talker background speech and non-speech audio so it follows the closer voice at the microphone with no voice enrollment.

### Why not Handy, FluidVoice, Apple Dictation, or Wispr Flow?

Because this comes up in almost every dictation thread, here is the direct comparison with what we actually measured:

- **Handy (`github.com/cjpais/Handy`).** Handy is a great open-source app and we owe it a lot. OpenRamble originally ran on `transcribe.cpp`, the engine behind Handy, before we wrote `ore`. OpenRamble adds our pause-trained speech model, deterministic Clean Verbatim (removes fillers and "scratch that" with 0 real words dropped across 160 blind tests, never rewrites), no take length limit with local History, offline technical vocabulary (`Qwen 3`, `Claude`, `Gemini`, `TestFlight`, plus active-field identifiers), a meeting and screen recorder, and an iPhone and Android keyboard. Our GGUF weights also run directly inside Handy if you prefer Handy's app (`mikwiseman/openramble-voice-v3-gguf`).
- **Wispr Flow / Aqua / Typeless.** Cloud apps like Wispr Flow and Aqua do polished prose rewriting very well and lead Voice Arena when you want an LLM to rewrite rough speech into an email. OpenRamble is the opposite trade: free, MIT code, CC BY 4.0 weights, no account, no analytics in the app (note: our marketing site `waiwai.is` runs Google Analytics, while the app itself has none and CI fails the build if recognition imports network code), no 20-minute cap, and no LLM rewriting prompts you send to Claude Code or Codex. We have not benchmarked closed cloud apps on our local pause-leak files.
- **FluidVoice (Fluid Speech Pro / Mini).** FluidVoice is free on Mac and its models are genuinely strong. On our quiet-room FLEURS test, Fluid Speech Pro beats Voice v3 (4.85% vs 5.28% WER, outside the margin; v4 target is `[V4_NUMBER]`%). On real Google SVQ recordings with background speech, Fluid Speech Pro is slightly ahead on WER (10.9% vs 11.8%) and level on extra words (1.6 vs 1.3 per 100). The separation is when you pause to think while four people talk: OpenRamble Voice v3 writes 0.97 words/min in English and 3.03 in Russian (`[V4_NUMBER]` in v4), while Fluid Speech Pro writes 30.5 / 48.9 and Fluid Speech Mini writes 35. OpenRamble also ships an iPhone keyboard, Android app, and early Windows and Linux builds.
- **Apple built-in dictation (`DictationTranscriber` / `SpeechTranscriber`).** Apple's `DictationTranscriber` also writes 0 words/min in our four-voice pause test, so pause silence alone is not unique. The cost shows up when you actually speak over those same four voices: `DictationTranscriber` gets 29.7% of your English words wrong (26.5% in Russian) and 12.82% wrong even in a quiet room, versus OpenRamble Voice v3 at 8.23% (12.40% in Russian) and 5.28% in quiet. Apple's newer `SpeechTranscriber` gets 8.05% in quiet, but writes 23 words/min in pauses and ruins 76 of 100 takes when someone keeps talking after you stop.

### Reproducible benchmarks and honest limits

Every pause-leak and non-speech number can be reproduced from pinned public data (Google FLEURS revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd` and ESC-50 commit `33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6`) in one command with sentence-clustered 95% bootstrap confidence intervals:

`https://github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak`

We also publish submission scripts and 4-bit versus FP32 quantization delta tooling for third-party boards (Hugging Face Open ASR Leaderboard, Treble FFASR, and Google MSEB SVQ) under `benchmarks/leaderboards/`.

Key limits to know before you try it:

- The four-voice pause test uses simulated rooms mixed from public FLEURS clips, which resembles part of our training mix. Real-room proof comes from Google SVQ (`[V4_NUMBER]` on MSEB) and FFASR (`[V4_NUMBER]`).
- One clear voice talking across the room while you pause is harder than four voices for every model: Voice v3 writes 28 wpm in English (54 to 138 for rivals; v4 is `[V4_NUMBER]` wpm). Someone as loud as you right beside your mic still gets transcribed.
- In heavy real noise, Voice v3 occasionally returns empty text (14 of 730 English SVQ background-speech clips, 30 of 746 traffic clips; v4 is `[V4_NUMBER]`). The Mac and iPhone apps keep empty-take audio locally so you can play it back.
- Windows and Linux builds are early versions, and Intel Mac builds are experimental.
- Pause-leak and noise accuracy are measured in English and Russian; the other 23 European languages inherit base Parakeet v3 coverage and are not yet measured on pause leak.

Downloads and source:

- GitHub: `https://github.com/mikwiseman/openramble`
- Mac, iPhone, Android, Windows, Linux: `https://waiwai.is/ramble`
- Weights (CC BY 4.0): `https://huggingface.co/mikwiseman/openramble-voice-v3-gguf` (`[V4_HF_URL]` for v4)

Happy to run any open speech model you use through `benchmarks/pause-leak/reproduce.py` and post the raw numbers in this thread.
