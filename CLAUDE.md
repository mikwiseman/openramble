# OpenRamble repository rules

Read [the research index](research/README.md) before repeating an experiment. Add new model leads, product comparisons and results there, including failures.

## Active ASR research handoff

The complete August 2026 ASR performance/reliability state is archived in
[`research/asr-performance-2026-08/CONTINUATION_PROMPT.md`](research/asr-performance-2026-08/CONTINUATION_PROMPT.md).
Read that prompt and its linked experiment ledger before starting or repeating
any model, cache, benchmark, or streaming work.

## Renting machines

Before each rented run, compare the configurations that fit it: one small card,
several small ones, eight big ones, spot and on demand. Take the cheapest for the
whole job, at the same quality: same data, same effective batch size, same tests.
The price of a job is hours of speech, divided by the hours of speech trained per
hour, times the price per hour. Measured with the Voice 6 trainer on 21 December
2026, at spot prices: one L40S trains 103 hours of speech an hour at $0.87, eight
H200 train 979 at $19.80. A spot machine can be taken back in the middle of a run,
so a run saves its state to the shared disk and can continue from it. Training
needs 41 GB of card memory. A machine must switch itself off when its work ends.

OpenRamble is local dictation for macOS: hold a key, speak, release it, and
receive text in the active application.

## Network boundary

The shipping app has exactly three network areas:

1. Explicit model downloads through `LocalASR/ModelDownloading.swift`, including
   the optional teacher of "Learn from my dictations" and optional Mac Extra models
   orchestrated by `LocalASR/VoicePackStore.swift` (sound cleaner, English and
   Russian helpers, and camera lip reading files, with HTTP `Range` resume;
   `ModelDownloadPolicy` permits loopback only in tests).
2. Sparkle update checks and downloads through `SparkleUpdater.swift`.
   Scheduled checks are enabled by default and can be disabled in Settings;
   downloading and installing an update always requires a click.
   "Try new things early" (`EarlyAccess.swift`) asks for nothing else: early
   versions stand in the same feed, and the Mac picks them.
3. The person's own devices on the local network, through
   `Packages/RambleCoreFFI/Sources/RambleDevices/Nearby.swift`. It opens
   nothing before the person adds a device, and calls and answers only local
   addresses. What may be said there is decided by `core/ramble-sync`, which
   has no network access; see `docs/sync.md`.

Its helper `ramble-lessons` (`Packages/LessonHelper`) has none, although it is
built on MLX, which brings code for sockets. `LessonQuiet` shuts the network for
the process with `sandbox_init` before any other line of `main.swift` runs, and
MLX's JACCL trait stays off. The gate pins both, and
`scripts/smoke-installed-artifact.sh` has the finished program try to connect.

The desktop app (Windows, Linux) has two:

4. Explicit model downloads through
   `apps/desktop/src-tauri/src/adapters/download.rs`, and the person's own
   devices through `adapters/nearby.rs` beside it, with the same rules.

The iPhone app (`apps/ios`) has two:

5. The explicit model download through
   `apps/ios/OpenRamble/System/ModelDownload.swift`, a background transfer,
   and the person's own devices through the same `Nearby.swift` as the Mac,
   only while the app is on the screen.
   Its widget extension and the `OpenRambleKit` package have none. Its
   keyboard has none either: `apps/ios/Keyboard/WebMicrophone.swift` is the
   one file that may name a web view, the only microphone iOS gives a
   keyboard, and the gate holds it to a built-in page that loads nothing.
   The watch app (`apps/ios/Watch`, `WatchWidgets`) has none: recordings go to
   the iPhone and words come back through WatchConnectivity, which only
   `Watch/WatchLink.swift` and `OpenRamble/System/WatchInbox.swift` may name.

The Linux server has one, inbound only:

6. `apps/cli/src/listen.rs`. ffmpeg is spawned only from
   `apps/cli/src/decode.rs` with a file-only protocol whitelist.

The Android app (`apps/android`) has two:

7. The explicit model download through
   `apps/android/app/src/main/java/com/waiwai/openramble/system/ModelDownload.kt`,
   and the person's own devices on the local network through `Nearby.kt` beside
   it, with the same rules and only while the app is on the screen. Its voice
   keyboard IME, widget, Quick Settings tile, audio decoder, and native library
   (`apps/android/native`) have none.

The browser version (`web/ramble`) has one:

8. The explicit model download through `web/ramble/model.js`. Everything else
   the page loads is its own file, and the policy in `web/ramble/index.html`
   makes the browser refuse any other address.

`web/voices` is not Ramble. It is a game of its own that is played with the
voice. What a person read may teach Ramble only after they agreed to it on a page
that says what for. The app sends nothing: it makes a file, and the person sends
that file by themselves. The tool that takes the files in,
`web/voices/mac/voices.py`, has no network either. `apps/voices-mac` shows the
same pages in a window of its own: that window opens the app's own files and
nothing else, and Ramble's bundle identifier and keys have no part in it.

No other shipping code may access the network. The complete denied API list is
maintained in `scripts/check-network-surface.sh` and enforced by CI — by
filename on both sides, so the promise is checked rather than intended. Update
the public privacy description in `README.md` if this boundary ever changes.

## Architecture

- `Packages/DictationCore` contains platform-independent dictation logic and
  protocols for system boundaries (and its macOS `DictationAudio` target owns
  Core Audio HAL capture, including three-microphone capture in
  `ThreeMicCaptureInput.swift`, with which a MacBook can aim at the person).
- `Packages/LocalASR` depends on `DictationCore` and owns model installation
  (including `VoicePackStore.swift` for optional Mac Extra models) and native
  engine bridges. Engine imports stay confined to `Packages/LocalASR` (`ORE`
  across `OreAdapter.swift`, `OreSpeakerEngine.swift`, `OreVoiceCleaner.swift`,
  `OreSecondEar.swift`, `OreLeadingEar.swift`, `OreScribeReader.swift`,
  `OreMouthFinder.swift`, `OreLipsReader.swift`, `OreLipVoiceMatcher.swift`,
  `OreLipLearner.swift`, `OreCameraOffsetTracker.swift`,
  `OreThreeMicJoiner.swift`, and `CameraCheck.swift`; and optional `CohereEar`
  in `CohereSecondEar.swift`). The one program beside `LocalASR` that imports a
  recognition engine is the lesson helper.
- `Packages/VoiceLessons` decides everything about "Learn from my dictations" and does
  none of it: which dictations teach and which only test, when a lesson may
  run, what counts as a mistake, whether a taught version stays, and the words
  between the app and the helper (`LessonJob`, `LessonMessage`), and the same for
  a lesson of the lips (`LipLessonJob`, `EyeNumbers`, `LipLessonChooser`), which
  the app doesn't offer yet; see `docs/lip-lessons.md`. Pure, no
  dependencies, tested on Linux too.
- `Packages/LessonHelper` is `ramble-lessons`, which gives the lesson: MLX
  Swift, Swift 6.3, Apple silicon only, and a process of its own, so that a
  fault or its 4 GB of memory never touch a dictation. It takes its job on
  standard input and answers on standard output; `--lips` takes a `LipLessonJob`
  and gives a part for the lip reader. The app does not depend on it
  and offers lessons only if it finds it in `Contents/MacOS`.
  `./scripts/build-lesson-helper.sh` builds it, `scripts/build-dmg.sh` puts it
  into the image, and on Linux
  `SPM_CUDA=0 swift test --package-path Packages/LessonHelper` tests it.
- `apps/macos` contains the thin SwiftUI/AppKit application layer.
- `apps/ios` is the iPhone app: SwiftUI for iOS 26 on the same two packages
  (DictationCore's pure logic, not DictationAudio, whose capture is Core Audio
  HAL), recognizing with `OreAdapter`, because iOS forbids GPU work in the
  background and the transcribe.cpp binary has no iOS slice. Takes are kept by
  `TakeStore` and the person's dictionary by `WordBook`, both documented in
  README's privacy section. Intents that a widget
  button or control runs live in the `OpenRambleKit` package so the app,
  not the extension, performs them. The keyboard (`apps/ios/Keyboard`) hears
  and writes in place: `InPlaceDictation` runs the same engine on two CPU
  threads with the model in the shared container (`SharedModel`), its takes
  wait in `KeyboardTakes` until the app files them, and `KeyboardMemory`
  sends the red block to the app when the keyboard has too little memory. `./scripts/test-ios.sh` builds and tests it;
  `./scripts/upload-ios.sh` sends a build to TestFlight (raise
  `CURRENT_PROJECT_VERSION` in `apps/ios/project.yml` first).
- `apps/android` is the Android app (`is.waiwai.dictation`, minSdk 29, targetSdk
  36): Jetpack Compose in Bauspiel with a native Rust/C JNI library
  (`apps/android/native`, built via `./scripts/build-android-native.sh` with
  16 KB ELF alignment) wrapping `engine/` and `core/ramble-text`. Includes a
  native voice keyboard IME (`OpenRambleImeService`), Quick Settings tile, home
  screen widget, and `ACTION_SEND`/`ACTION_VIEW` audio/video import.
  `./scripts/test-android.sh` builds and tests it;
  `./scripts/build-android-release.sh` produces the signed `.aab` for Google
  Play, and `scripts/play-publish.py` uploads via the Play Developer API.
- `web/ramble` is Ramble in a browser tab: plain files, no framework and no
  bundler. `engine/` compiled by Emscripten recognizes, `core/ramble-web` cuts
  the sound and cleans the text, both in `worker.js`, off the thread that
  draws. The look, the reeds and most words are the desktop app's own files,
  which `lay.mjs` puts beside the page's. The model is the small one, kept in
  the browser's private storage. `./scripts/build-web.sh` builds
  `web/ramble/dist`, and `web/ramble/tests/page.test.mjs` walks through it in
  Chromium with the real model; `tests/any-browser.html` does it in whatever
  browser opens it. A server has to send COOP and COEP headers.
- `web/voices` is the recording app: plain files like `web/ramble`, with the
  desktop app's look laid beside them by `lay.mjs`. It is a game: `game/play.js`
  runs a story that is read aloud while the page itself plays more and more noise,
  `game/rules.js` decides what came through, `plan.js` what is read next,
  `keep.js` holds every take on the device, `parcel.js` makes the file that a
  person sends, and `mac/voices.py` checks it and sorts it in.
  Texts, consent and questions of law are in `web/voices/README.md`.
  `whisper/` is a second page with papers of its own: its recordings compare
  dictation apps and may never teach. It also films the face, which the game
  never does, so it runs only in an app of its own.
  `./scripts/test-voices.sh` tests all of it.
- `apps/voices-mac` is the recording app for a Mac, a small Swift package around
  those pages: `MacEar.swift` opens a MacBook's three microphones, `MacEye.swift`
  the camera for the whisper round alone (`ROUND=whisper build.sh`), `Pages.swift`
  gives the window its files and the sound, `ShareMenu.swift` is the Mac's own
  menu. `swift test --package-path apps/voices-mac` walks through it, and
  `apps/voices-mac/build.sh` builds the app, or a notarized ZIP for real people.
- Meeting recording lives at the application layer and stays out of `core/`:
  macOS uses Core Audio process taps (`MeetingCapture`, `MeetingStore`, the
  one window in `UI/Window`), and Windows/Linux use WASAPI loopback (`cpal` 0.18) and
  PipeWire/PulseAudio monitor capture inside
  `apps/desktop/src-tauri/src/meetings/` with offline post-recording echo
  cancellation and the same `MeetingSegmentPolicy`. Both platforms share the
  exact same on-disk `Recordings/<UUID>/` format (`audio.wav`, `meta.json`,
  `transcript.json`, `peaks.bin`, `.incomplete/<UUID>/` atomic publish, and
  startup crash recovery) with zero added network surface. Do not create a
  `ramble-meetings` crate in `core/`.

Screen recordings stay in this same macOS layer. ScreenCaptureKit supplies the
selected display, the existing aligned audio pipeline supplies WAV and AAC,
and an optional camera bubble is composited into a local H.264 MP4. This path
does not add a media server, cloud storage, YouTube integration, or another
network exception.

Optional camera lip reading stays in this same macOS layer. Turning **Also read
my lips** on requests camera access once; `LipCameraCapture.swift` and
`VisionFaceCuts.swift` open the camera only while the dictation key is held,
cut mouth crops in memory, and discard frames. `LocalASR` runs `ORE` lip
inference, sync (`camera_offsets.orso`, written only while the camera row is on
and expiring after 90 unused days), and optional normal-speech sum-only
adaptation behind the separate **Learn my lips** toggle (off by default) inside
`LipSums/` (`0700`/`0600`, excluded from backups, cleared synchronously by
**Forget** and **Delete all**), with zero added network surface.

LocalASR depends on DictationCore. Recognition runs in the application process,
a lesson in the helper's.
No package depends on the application layer.

### The shared core (cross-platform)

- `core/` is a Cargo workspace holding the dictation logic every platform
  shares: `ramble-core` (session machine, policies, gesture), `ramble-text`
  (pipeline, dictionary), `ramble-model` (installs), `ramble-audio`,
  `ramble-engine` (the only crate touching the recognition engine),
  `ramble-history`, `ramble-sync` (one dictionary and one set of numbers for a
  person's devices), `ramble-page` (a recording as one HTML file that asks
  nothing of the internet), `ramble-game` (Reed aloud, the game that proves a
  taught voice: its rules, its noise and its texts, held to `web/voices/game` by
  a recording), and `ramble-ffi` (the Swift boundary), whose Swift side the build
  writes with `ramble-bindgen`, which is no part of any app.
- `ramble-core` and `ramble-text` perform no I/O whatsoever: no files, no
  devices, no network, no clock of their own. Time arrives as a parameter and
  effects leave as values. `SessionMachine` is the whole dictation flow in that
  shape — feed it events, carry out the effects it returns — which is why the
  desktop runner decides nothing itself.
- `apps/cli` is the Linux tool and transcription server on ramble-engine;
  unix-only; it keeps only unnamed temporary files.
- `apps/desktop` is the Tauri app for Windows and Linux. Its network use is two
  modules and the gate checks them by filename.
- `scripts/build-ffi.sh` produces `Packages/RambleCoreFFI`, a Swift package whose
  implementation is Rust. Its output is generated, never committed. The Mac runs
  its text pipeline through it; the Mac and the iPhone reach the person's other
  devices through its target `RambleDevices`, so the protocol exists once.
- One recognizer everywhere: OpenRamble's own engine in `engine/`. Apple
  silicon Macs run its native Metal backend (`engine/src/ore_metal.m`, zero-copy
  mmap weights, fused simdgroup_matrix FastConformer encoder, GPU joint.enc);
  Intel Macs and iPhone run its pure-C SIMD kernels through `OreAdapter.swift`;
  Windows, Linux and the Linux server compile the pure-C sources (`ORE_NO_METAL`)
  through `ramble-engine`, whose `build.rs` builds it.
  `LocalTranscriber.shippingEngine()` returns `OreAdapter()` on every Apple
  platform. The engine chooses its kernels when a session opens, so every file
  outside `engine/src/ore_kernels_*.c` is compiled for the first x86-64
  processors and `scripts/check-desktop-portability.sh` reads the build to
  prove it. The engine follows transcribe.cpp's arithmetic where it must give
  the same words; `research/own-engine-2026-11/` holds the design note and the
  measurements, and `.github/workflows/engine-bench.yml` repeats them on
  hosted machines. `ramble-ffi` must not depend on `ramble-engine`.
- One way to cut a file: the server's `apps/cli/src/plan.rs` and the Mac's
  `FileAudioChunks.swift` carry the same planner, and both test suites pin the
  same cut frames. Change both or neither. The cut itself lives in
  `core/ramble-audio/src/pauses.rs`, where the server, the desktop app and
  Android share it for takes longer than the engine reads at once.
- These crates are ports of `Packages/DictationCore`, not a second design. While
  both exist, the Swift side is the source of truth and the Rust side follows.
- `core/conformance/` is what keeps them from drifting. The generator runs the
  shipping Swift pipeline over `corpus-text.json` and records what it produced;
  `cargo test -p ramble-text --test conformance` replays the same cases against
  the Rust port. Never edit a fixture by hand to make a test pass — a fixture is
  a recording, and changing it asserts the Mac behaves in a way it does not.
- Changing behaviour means changing it in both places and regenerating the
  fixtures in the same commit.

## Privacy and safety

- Never log dictated text, individual words, keystrokes, or user file names.
  Two stores persist audio and transcripts, and both are documented in
  `README.md`: dictation history, bounded by an explicit retention setting, and
  recordings, bounded by nothing except the person deleting them. The version of
  the model that learned a voice (`Models/Personal`) is a third thing with its
  own paragraph, and `LessonRecord` keeps only numbers about the last lesson; a
  lesson writes no words, no sound and no teacher's text to the disk. Anything
  that persists a fourth writes its README paragraph before it lands.
- Write to the clipboard only with
  `prepareForNewContents(with: .currentHostOnly)` and the required transient and
  concealed markers. A plain `clearContents()` can leak dictation through
  Universal Clipboard and is prohibited.
- Do not add telemetry, analytics, cloud sync, or third-party reporting SDKs.
- Surface failures to the user; never silently discard a recording or result.

## Release invariants

- The bundle identifier `is.waiwai.dictation` is permanent because existing
  Accessibility permission grants depend on it.
- The existing Sparkle EdDSA key is permanent. Never generate a replacement.
- Sign Sparkle nested code from the inside out. Do not use `codesign --deep` for
  signing because it can replace required nested entitlements.

See [docs/release.md](docs/release.md) and [AGENTS.md](AGENTS.md).

## Development

- Prefer a failing test before the implementation.
- Before committing: `scripts/test-on-linux.py` on Linux with Swift 6.4 (nearly all
  tests of `DictationCore` and `LocalASR`, and whether the text steps still write the
  fixtures; `scripts/test-on-linux.py VoicePack` runs only those that fit), or
  `./scripts/check.sh` on a Mac, which runs the core.
- The core, `scripts/ci/core-tests.txt`, is all that a version of the Mac app waits for:
  no lost word, the microphone, privacy, updates, a Ramble that opens. Every other test
  runs at night (`./scripts/check.sh --all` runs them now) and stops no version. "Red this
  morning" in the nightly run names what it found; whoever changed it last repairs it.
- Few tests, each for something that no other one finds. Before you add one, look for the
  one that walks the same way and change that: of the planted faults that all dictation
  tests found, half of the tests found 96 of 100. No test quotes a sentence
  of the screen: ask the table of words. None waits by the clock: hand it a clock. A class
  goes into the core only if its fault would lose words, show something private, break an
  update or keep Ramble from working.
- Keep policy decisions in small, pure types rather than view models.
- For Rust: `cargo test`, `cargo clippy --all-targets -- -D warnings`,
  `cargo fmt --all --check`.
- What was green for exactly the same files is not run again, here, in CI or at
  a release: `scripts/ci/proof.py`.
- No function may grow past what `scripts/check-long-functions.py` allows. The
  compiler copies an async function once for every `await` in it: the longest one
  of 0.71 took 13 GB and minutes in every build. Cut it into nested functions.
