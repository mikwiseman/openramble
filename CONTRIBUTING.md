# Contributing to OpenRamble

Thank you for contributing. The primary product promise is that dictated audio
and text stay on the person's own devices.

## Non-negotiable boundaries

- Network access is limited to explicit model downloads, Sparkle updates on the
  Mac, and the encrypted connection to the devices a person adds themselves, on
  the local network only. Scheduled update checks are enabled by default and
  can be disabled in Settings; downloading and installing an update always
  requires a click. `scripts/check-network-surface.sh` checks this in CI, and
  [docs/privacy.md](docs/privacy.md) describes it.
- Do not add analytics, telemetry, cloud sync, crash-reporting services, or new
  dependencies without prior discussion.
- Do not log speech, recognized text, keystrokes, or user file names.
- Clipboard writes must remain local to the current device.
- Do not include recordings or dictated text in issues or pull requests.

## Repository layout

- `Packages/DictationCore`: platform-independent dictation logic.
- `Packages/LocalASR`: model installation and local recognition.
- `apps/macos`: SwiftUI/AppKit application, system integrations, and the
  command-line tool.
- `apps/ios`: iPhone and iPad app, its keyboard and widgets, and the Apple Watch
  app.
- `apps/android`: Android app.
- `apps/desktop`: Windows and Linux app (Tauri).
- `apps/cli`: Linux command-line tool and transcription server.
- `core`: the dictation logic in Rust for the other platforms. It follows
  `Packages/DictationCore`, and `core/conformance` checks that both give the
  same text.
- `engine`: the recognition engine, in C.
- `web`: the browser version.

The Xcode projects are generated from `apps/macos/project.yml` and
`apps/ios/project.yml`; do not edit the generated `.xcodeproj`.

## Setup

These steps are for the Mac app. [The guide](docs/guide.md#build-from-source)
also has the iPhone build.

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble

swift test --package-path Packages/DictationCore
swift test --package-path Packages/LocalASR
./scripts/build-ffi.sh
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/macos/project.yml
open apps/macos/OpenRamble.xcodeproj
```

The development app uses a separate development bundle identifier,
`is.waiwai.dictation.dev`, so development permissions do not affect the release
app.

## Verification

Run the complete local check before submitting a change:

```bash
./scripts/check.sh
```

Useful focused variants are `./scripts/check.sh --fast` for package-only work
and `./scripts/check.sh --app` for application-only work.

When an installed model is available, also run:

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

Write comments that explain constraints and intent. Keep policies in testable
types and ensure every failure path produces a clear user-facing result.
