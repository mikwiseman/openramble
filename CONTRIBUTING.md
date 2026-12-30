# Contributing

Thank you for helping. Ramble writes down what people say, on their own device. Every rule here protects that.

[Report a bug](#report-a-bug) · [Suggest an idea](#suggest-an-idea) · [Translate](#translate) · [Change the code](#change-the-code) · [Rules that do not bend](#rules-that-do-not-bend) · [Security](SECURITY.md)

## Report a bug

[Open a bug report](https://github.com/mikwiseman/openramble/issues/new/choose). The form asks for:

1. The version of Ramble and of your system.
2. The app you were dictating into.
3. What you did, what you expected, and what happened.

**Everything on GitHub is public.** Please leave out:

- recordings, and text you dictated. Make up a sentence that shows the same problem;
- names, addresses and file names. Look through a screenshot before you add it;
- anything about a call or a meeting with other people.

**The error report on the Mac.** Open Settings, Advanced, and choose "Save a report". It saves a ZIP on your Mac and sends it nowhere. It holds the versions, technical events, timings and error codes of the last seven days, and crash reports with personal parts removed. It holds no sound and no words. [What is in it](docs/diagnostics.md). Open it and look before you attach it.

If words were heard wrong, write which language, which microphone, and what kind of noise there was. One wrong word is rarely a bug. The same word wrong each time is worth a report.

A security problem goes by email, not into an issue: [SECURITY.md](SECURITY.md).

## Suggest an idea

Use the idea form in the same place. Say what you were trying to do and what got in the way. That helps more than a finished design.

## Translate

The apps are in 26 languages. If a sentence sounds wrong in yours, open an issue with the sentence and a better one. You do not need to touch the code.

If you want to, the words are here:

| App | Files |
|---|---|
| Mac | `Packages/DictationCore/Sources/DictationCore/Resources/<language>.lproj/` |
| iPhone, Apple Watch | the files called `Localizable.xcstrings` in `apps/ios` |
| Windows, Linux | `apps/desktop/src-tauri/l10n/<language>.json`, with an explanation of every string in `notes.json` |
| Android | `apps/android/app/src/main/res/values-<language>/strings.xml` |
| Browser | `web/ramble/words.json`, and the Windows and Linux files for the rest |

Keep the placeholders such as `{name}` and `%@`, and the name Ramble.

## Change the code

For anything larger than a fix, open an issue first, so that no work is wasted.

[How to build each app](docs/guide.md#build-from-source)

| Folder | What is in it |
|---|---|
| `apps/` | The apps: `macos` with its command-line tool, `ios` with its keyboard and the Apple Watch app, `android`, `desktop` (Windows and Linux), `cli` (Linux tool and server) |
| `web/ramble` | Ramble in a browser |
| `web/voices`, `apps/voices-mac` | An app of its own, in a browser and on a Mac: invited people record their voice to teach the speech model |
| `engine` | `ore`, our speech engine, in C and Metal |
| `core` | The logic the platforms share, in Rust |
| `Packages` | The logic and the recognition for the Mac and the iPhone, in Swift |
| `research` | Measurements and notes |

The Xcode projects are generated from `apps/macos/project.yml` and `apps/ios/project.yml`. Change those, not the `.xcodeproj`.

### Check your change

Run the part that covers what you changed:

| You changed | Run | Needs |
|---|---|---|
| `Packages`, `apps/macos` | `./scripts/check.sh` (`--all` for every test) | a Mac with Xcode |
| `Packages`, without a Mac | `./scripts/test-on-linux.py` | Swift 6.4 on Linux |
| `apps/ios` | `./scripts/test-ios.sh` | a Mac with Xcode 26 |
| `apps/android` | `./scripts/test-android.sh` | JDK 17, Android SDK and NDK |
| `core`, `apps/cli`, `apps/desktop` | `cargo test`, `cargo clippy --all-targets -- -D warnings` and `cargo fmt --all --check` | Rust |
| `engine` | `cmake -S engine -B build && cmake --build build && ctest --test-dir build` | CMake and a C compiler |
| `web/ramble` | `./scripts/test-web.sh` | Emscripten, Node |

For a pull request GitHub runs the ones that cover your change, and all the others at night.

On a Mac with the speech model installed, `./scripts/test-zero-network.sh` proves that dictation works without a network.

Three things that save a round of review:

- **Text rules exist twice.** Swift in `Packages/DictationCore` is the original, Rust in `core/ramble-text` follows it. Change both in one commit and make the fixtures in `core/conformance` again. Never edit a fixture by hand: it is a recording of what the Mac does.
- **A test first.** Run it against the old code and see it fail.
- **Small pull requests.** One thing each.

## Rules that do not bend

- The apps use the network only for what [the privacy page](docs/privacy.md) lists. `scripts/check-network-surface.sh` fails the build otherwise.
- No analytics, no telemetry, no crash reporting service, no cloud sync.
- Dictated text, words, keystrokes and file names never go into a log.
- Dictated text goes to the clipboard only with the marks that keep it on this device.
- A failure is shown to the person. A recording is never lost in silence.
- New dependencies are discussed first.

By sending a change you agree that it is published under the [MIT license](LICENSE).
