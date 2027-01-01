# First-minute dictation after installing

Date: 1 January 2027 · Branch: `first-minute`

## 1. Real order of waits on first start

Traced across `apps/macos/OpenRamble` (`OpenRambleApp.swift`, `WelcomePage.swift`, `AroundPage.swift`, `AroundRules.swift`, `AppState.swift`), `Packages/LocalASR` (`ModelManifest.swift`, `ModelStore.swift`, `ModelDownloading.swift`, `LocalTranscriber.swift`), and `engine/src/` (`ore_gguf.c`, `ore_model.c`, `ore_ear.c`, `ore_scribe.c`).

1. **Launch → `.hello` (0 s):** Nothing downloads until the person presses **Start** (`AroundPage.swift`, `Starts one download, 908 MB. No account.`).
2. **Speaker model first (~7 s on a ~17 Mbps / 2.1 MB/s line):** `AppState.installModel()` fetches the 14 MB CoreML speaker bundle (10 files, SHA-256 verified) before the speech model so voice enrollment can begin while waiting.
3. **Permissions concurrently (~30–50 s):** `.say` requests Microphone access and listens for 0.35 s of voice (~15 s); `.typing` opens System Settings for Accessibility (~25 s).
4. **Main speech model wall (`.wait`, ~6 min left on a 17 Mbps line):** `ModelStore` streams `openramble-voice-v5-Q8_0.gguf` (894,238,180 bytes, 1 file, HTTP `Range` resume, mirror fallback), verifies SHA-256 during download and again in `verifyAll`, and promotes atomically. Until now `.wait` showed only a progress bar and Cancel, even though the 14 MB speaker bundle was already ready.
5. **First engine warm-up (`.wait`, ~1–5 s):** `warmUpEngine()` loads the GGUF via `ore_model_open` (`mmap` + Metal/CPU init) and runs one silent warm-up inference. `AroundWait.canAdvance` holds `.wait` until this completes because `DictationReadiness` blocks key presses during the first warm-up.
6. **First dictated word (`.key`, then `.whisper`):** Only after `.wait` advances can the person hold the key and dictate.

**Formats `engine/` reads today:** `ore` has no generic graph or ONNX interpreter. It reads FastConformer TDT GGUFs (`ore_model.c` + `ore_encoder.c` + `ore_decoder.c` + `ore_metal.m`, 9,616 lines — already supports both 894 MB `Q8_0` and 489 MB `Q4_careful`), stacked transducer GGUFs (`ore_ear.c` + Metal, 2,259 lines), encoder-decoder GGUFs (`ore_scribe.c` + Metal, 8,472 lines), and custom binary sidecars for lips/cleaner/speaker.

## 2. Comparison of the three ways

| Criterion | (a) Tiny 33 MB model in `engine/` | (b) System on-device recognizer | (c) 489 MB phone file + wait steps |
|---|---|---|---|
| Time to first word (17 Mbps) | ~16 s download (< 1 min, during permissions) | 0 s if OS asset cached; else unmeasured OS download | ~3.8 min download (misses < 1 min; < 1 min only at ≥65 Mbps) |
| Total download for final model | 927 MB (+33 MB, +3.7%) | 894 MB + OS-managed locale assets | 1,383 MB if upgraded to 894 MB (+55%) |
| macOS versions supported | macOS 14–27 (matches `project.yml`) | `SpeechAnalyzer`: macOS 26+ only; legacy `SFSpeechRecognizer` on 14+ | macOS 14–27 (matches `project.yml`) |
| Languages covered | EN, RU, UK (3 of 25; others wait on main) | Fixed single locale; `SpeechTranscriber` lacks RU; many EU locales missing | All 25 European languages + auto-detection |
| Network & privacy boundary | 100% offline, pinned SHA-256, no boundary change | Breaks boundary: `SFSpeechRecognizer` banned by gate; `AssetInventory` fetches OS assets outside SHA-256/allowlist | 100% offline, pinned SHA-256, no boundary change |
| Privacy text changes | Add one row to model download table | Must disclose external OS speech service, unverified OS asset downloads, and extra Speech permission (legacy API) | None (`Q4_careful` already documented) |
| Missing `engine/` work | ~1,500–2,500 lines CPU-only C (loader, frontend, encoder, beam-4 decoder; Metal unneeded at 58.6× RT) + ~250 lines GGUF exporter | None in `engine/` (macOS Swift adapter only) | 0 lines (`engine/` already runs `Q4_careful`) |
| Quality & "Only me" at start | Good stand-in (58.6× RT, ~100 MB RAM); no "Only me", weak bilingual switches | Worse in quiet EN (11.9% WER on `DictationTranscriber`), no "Only me" | Near-identical to 894 MB (+0.1–0.8 pp), full "Only me" |

## 3. Decision

Choose **(a)** — the 33 MB Apache 2.0 EN/RU/UK model in our own engine as a temporary stand-in — paired with **(c)**'s zero-engine welcome improvements. Option (a) is the only path that lets a new user on an ordinary 17 Mbps line dictate within a minute (~16 s download, 3.7% overhead) while keeping our offline, SHA-256-verified network boundary intact across macOS 14–27. Option (b) fails macOS 14–15, Russian, and our privacy guarantee, while option (c)'s 489 MB file still waits nearly four minutes on an ordinary line — though its productive waiting steps ("Add my voice" and key practice/selection) belong in first setup for every user regardless.

## 4. Built without a new engine

- `Packages/DictationCore/Sources/DictationCore/FirstMinuteModelPolicy.swift` (+ unit tests and 26-language copy): decides starter eligibility (EN/RU/UK only, degraded cleanly when `starterAvailable == false`), download order (starter first so it finishes before the 894 MB transfer saturates the line), seamless switch-over (never mid-take; wait for idle; keep starter on disk until the full model verifies and warms up), and honest user-facing status lines.
- `apps/macos/OpenRamble/UI/Window/{AroundRules,AroundPage,WelcomePage}.swift` (+ tests in `AroundPageTests.swift`): wires the productive wait steps into `.wait` — offering **Add my voice** once the 14 MB speaker bundle is ready and showing an interactive dictation-key cap/picker (`KeyEcho` + `KeyFace` + hotkey menu) without triggering dictation.
- **Download addresses added:** none.
