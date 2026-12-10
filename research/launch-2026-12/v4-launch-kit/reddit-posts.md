# Reddit launch drafts (Wave 1 and Wave 2)

All drafts below are written in plain, non-promotional language tailored to each community's norms. Replace `[V4_NUMBER]` and `[V4_HF_URL]` placeholders before posting. Never cross-post identical text across subreddits.

---

## 1. r/LocalLLaMA

**Suggested title:**
OpenRamble Voice [V4_VERSION] (0.6B Parakeet TDT, CC BY 4.0) + C11/Metal `ore` engine + reproducible pause-leak benchmark

**Body:**

We trained a 0.6B FastConformer TDT speech model (CC BY 4.0, fine-tuned from `moondream/parakeet-ultra` and `nvidia/parakeet-tdt-0.6b-v3`) and wrote a zero-dependency C11 and Metal runtime (`ore`) for running it offline on laptops and phones.

Rather than claiming state of the art on quiet read speech, we focused on two failure modes that show up in daily local dictation: models typing nearby background speech whenever you pause to think, and quantization or runtime overhead hurting latency and word error rate on consumer hardware.

### Weights and quantization

- Safetensors (`float32` / `bf16`) and GGUF (`F32`, `F16`, `Q8_0`, `Q6_K`, `Q5_K_M`, `Q4_K_M`): `[V4_HF_URL]` (Voice v3 is live at `https://huggingface.co/mikwiseman/openramble-voice-v3-gguf`).
- Standard `transcribe-quantize` skips 1x1 pointwise convolutions (`dims[0] == 1`), leaving 151 MB in F16. Our `engine/tools/quantize_pw.py` quantizes `pw1` and `pw2` to `Q8_0`, shrinking every GGUF by 70.8 MB and cutting RAM by 52 to 68 MB while passing 14 of 14 accuracy gates across 6,767 clips (22.1 hours).
- We ship `benchmarks/leaderboards/hf-open-asr/quant_delta.py` so anyone can verify the exact `F32` versus `Q8_0` versus `Q4_K_M` WER and agreement gap on identical clips (`[V4_NUMBER]` pp delta in v4).

### Engine numbers (identical base Parakeet v3 weights, 200 FLEURS clips, ABBA interleaved)

- M4 Pro Metal (`Q8_0`): `ore` hits 52.8 ms median (174.3x RT, 5.75% WER, 62 MB peak RSS) versus FluidAudio CoreML ANE (59.6 ms, 6.72% WER, 9 lost words), `transcribe.cpp` Metal (100.2 ms, 299 MB RSS), `parakeet-mlx` (161.9 ms, 18.3 GB peak footprint), and `sherpa-onnx` (278.6 ms, 8.16% WER, 2.2 GB RSS).
- After a 5-second idle gap between takes, `ore` Metal keeps p95 at 86.7 ms versus 232.2 ms for CoreML and 503.8 ms for MLX.
- Dedicated 4-core Linux Xeon CPU: `ore` runs at 817.7 ms median (11.5x RT, 5.77% WER, 770 MB RSS, 0.01 s load) versus `sherpa-onnx` (928.4 ms, 8.01% WER, 1,097 MB RSS, 3.54 s load) and `transcribe.cpp` (1,161.7 ms, 1,316 MB RSS).

### Pause-leak results and one-command reproduction

When you say nothing while four distant voices speak in a simulated room (pinned Google FLEURS rev `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, seed `20261130`), Voice v3 types 0.97 wpm in English and 3.03 wpm in Russian (`[V4_NUMBER]` in v4), while Fluid Speech Pro types 30.5 / 48.9, Whisper Large-v3 Turbo types 33.6 / 27.9, Fluid Speech Mini types 35, and TheStage Whisper types 47. On 2,000 recorded non-speech sounds from ESC-50 (commit `33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6`), Voice v3 writes 0 words (`[V4_NUMBER]` in v4).

Honest caveats:

- Those crowd rooms are simulated, so we also include a Google MSEB SVQ script (`benchmarks/leaderboards/google-mseb-svq/`) for real phone recordings (`[V4_NUMBER]` WER on MSEB) and submission kits for Hugging Face Open ASR and Treble FFASR.
- Quiet-room English WER on Voice v3 is 5.28% versus 4.85% for Fluid Speech Pro (`[V4_NUMBER]`% in v4).
- One clear distant voice during silence is harder than four voices for every model (Voice v3 writes 28 wpm in English versus 54 to 138 for rivals; v4 is `[V4_NUMBER]` wpm).

Code (MIT) and reproduction kit: `https://github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak`

---

## 2. r/ClaudeAI

**Suggested title:**
I built an open-source offline dictation tool specifically for long rambling prompts to Claude Code and Codex

**Body:**

Most people I know who dictate prompts to Claude Code run into the same three annoyances:

1. **Take cutoffs and lost prompts.** Built-in voice modes stop at 10 minutes or cut off when you pause to think about an architecture tradeoff, and the spoken draft disappears.
2. **AI cleanup rewriting the prompt.** Many dictation apps run an LLM over your speech before pasting. For coding prompts, that backfires: cleanup models answer your question instead of transcribing it, drop "not", or mangle technical flags and file paths.
3. **Model and library names coming out wrong.** Saying "Qwen 3", "TestFlight", "Claude", "Gemini", or local repo identifiers turns into "Queen 3" or "test flight" unless you send screenshots of your screen to a cloud server.

I built OpenRamble (free, MIT code, open CC BY 4.0 weights, completely offline) around my own daily Claude Code and Codex workflow:

- **No take length cap.** Talk for 10+ minutes straight. Takes over five minutes stream in the background while you keep speaking, every take is saved in local searchable History (`⌘K`), and `⌃⌘V` pastes your last take if you forgot to focus the terminal.
- **Deterministic deletion-only Clean Verbatim.** It deletes "um", "uh", stutters, restarts, and "scratch that" (0 real words dropped on 160 blind test examples) and never rewrites a single word. In Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, and Xcode it defaults to single-line Verbatim and keeps backticks, paths, URLs, flags, and CamelCase untouched.
- **Say "Send it." in Mac terminals.** If you finish a prompt with "Send it." or "Press enter." as its own sentence in a Mac terminal, OpenRamble presses Return for you. Nowhere else.
- **Offline technical dictionary and active field context.** It reads identifiers from the end of the active input field locally (never stored or uploaded) plus your personal dictionary and built-in developer terms so names like `Qwen 3`, `Claude`, `Gemini`, and `TestFlight` land with the right spelling (`[V4_NUMBER]`% term recall in v4).
- **Ignores café background chatter during pauses.** When you pause mid-prompt while four people talk nearby, Voice v3 writes under 1 stray word per minute in English (`[V4_NUMBER]` in v4) versus 23 to 47 for Whisper Turbo and FluidVoice models.
- **Local CLI and agent plugin.** One click in Settings installs the OpenRamble plugin for Claude Code, Codex, and Antigravity so you can personalize your offline dictionary from your local repos and transcribe audio files locally.

Honest limits: quiet-room accuracy is slightly behind Fluid Speech Pro on Voice v3 (5.28% vs 4.85% WER; v4 is `[V4_NUMBER]`%), one clear person talking right next to you still gets picked up more than a café crowd, and Windows and Linux builds are early versions.

Download (Mac, iPhone, Android, early Windows/Linux) and source: `https://waiwai.is/ramble` and `https://github.com/mikwiseman/openramble`

What is the worst part of your current voice-to-Claude workflow? Happy to test specific repo terms or noise setups and share what happens.

---

## 3. r/macapps

**Suggested title:**
OpenRamble: free, open-source offline dictation for Mac and iPhone that stays quiet when you pause in noisy rooms

**Body:**

I build OpenRamble, a free open-source dictation app for Mac (macOS 14+) and iPhone (iOS 26+, with an offline system keyboard) that also has Android and early Windows and Linux builds.

You hold Right Command (or double-press for hands-free), ramble freely, and let go. Text lands at your cursor in any app with "um", "uh", stutters, and "scratch that" stripped out and nothing reworded.

What makes it different from other Mac dictation apps I tried:

- **Built for pauses in cafés and open offices.** We trained our own 0.6B speech model (486 MB local download on Mac and iPhone) to follow the closer voice at the microphone without voice enrollment. In our reproducible four-voice pause test, Voice v3 types 0.97 stray words a minute in English (`[V4_NUMBER]` in v4) compared with 30 to 35 for FluidVoice's models and 34 for Whisper Large-v3 Turbo. Apple's `DictationTranscriber` types 0 in pauses too, but gets 29.7% of your words wrong when you talk over those same voices (OpenRamble gets 8.23%).
- **Fast native Metal engine with small footprint.** We wrote our own C11 and Metal engine (`ore`) instead of bundling Python or Electron. On an M4 Pro, 30 seconds of speech finishes in 133 ms idle (`[V4_NUMBER]` ms key-release wait in v4), and peak resident memory stays around 44 to 74 MB (170 to 290 MB total footprint with memory-mapped weights).
- **No take limit and local History.** Hold or run hands-free past 10 minutes without losing your take, search past takes locally with `⌘K`, and sync your custom dictionary and voice snippets to iPhone over QR code, link, or AirDrop with zero cloud.
- **No subscription, no account, no analytics in the app.** Source code is MIT and model weights are CC BY 4.0. Note for full transparency: the download website (`waiwai.is/ramble`) uses Google Analytics, while the Mac and iPhone apps have zero analytics and CI verifies zero network symbols in recognition.

A few honest limits before you install:

- Intel Mac support is experimental (best experience is Apple Silicon).
- In a quiet room, Fluid Speech Pro makes slightly fewer mistakes than Voice v3 (4.85% vs 5.28% WER; v4 is `[V4_NUMBER]`%).
- One clear voice talking right beside you is still harder to ignore than four people talking across a café.
- On Mac, OpenRamble also includes a local meeting and screen recorder with optional local speaker naming.

Download (signed and notarized DMG) and GitHub: `https://waiwai.is/ramble` / `https://github.com/mikwiseman/openramble`

---

## 4. r/opensource

**Suggested title:**
OpenRamble (MIT + CC BY 4.0): fully offline cross-platform dictation with its own C11/Metal speech engine and open benchmarks

**Body:**

We released OpenRamble, an open-source offline dictation app and standalone C11/Metal speech engine across Mac, iPhone, Android, and early Windows and Linux builds.

Everything is open for inspection:

- **App and `ore` speech engine (MIT):** `https://github.com/mikwiseman/openramble`
- **Model weights (CC BY 4.0):** `https://huggingface.co/mikwiseman/openramble-voice-v3-gguf` (`[V4_HF_URL]` for v4)
- **Reproducible pause-leak benchmark kit:** `https://github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak`

Why we wrote our own engine and trained our own weights instead of shipping another wrapper:

1. **Auditable zero-network recognition.** `engine/` is ~7,300 lines of plain C11 plus a Metal backend with zero third-party runtime dependencies. `engine/scripts/check-symbols.sh` runs in CI on every commit and fails the build if `libore.a` imports any system symbol beyond memory, math, read-only `mmap`, a clock, and threads. The app itself has no account and no analytics (our marketing page `waiwai.is` uses Google Analytics, and we updated the landing page copy across all 26 languages to make that distinction explicit).
2. **Real cross-platform CPU speed.** One binary dispatches across `metal`, `neon`, `avx512`, `avx2`, `sse`, and `generic` C kernels, producing the identical SHA-256 transcript checksum across five architectures in CI. On busy CPUs, `ore` runs 3x to 32x faster than `transcribe.cpp`.
3. **Trained to stay quiet during pauses in noisy rooms.** Most open local models type 23 to 47 stray words per minute when you pause while four people talk nearby. OpenRamble Voice v3 types 0.97 words per minute in English and 3.03 in Russian (`[V4_NUMBER]` in v4), and 0 words across 2,000 non-speech sounds from ESC-50. The weights also drop straight into Handy and `transcribe.cpp`.
4. **26 interface languages and 25 speech languages.** Includes right-to-left Hebrew UI support and offline Mac-to-iPhone dictionary sync via QR code or AirDrop.

Honest caveats: our crowd pause-leak suite uses simulated room mixtures (we publish real-recording Google SVQ scripts alongside it), quiet-room English WER on v3 trails Fluid Speech Pro by 0.43 points (`[V4_NUMBER]` in v4), and Windows and Linux apps are early builds (X11 required on Linux for global shortcut handling today).

Pull requests, issue reports, and independent runs of `benchmarks/pause-leak/reproduce.py` on other hardware or rival open models are very welcome.
