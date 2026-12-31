# Release process

Most of this page is about the Mac app. The other apps are released on their own:

- [Windows and Linux](#windows-and-linux)
- [Android](#android)
- iPhone and Apple Watch: `./scripts/upload-ios.sh` sends a build to TestFlight.
  "What's New" for the App Store is in `docs/release-notes/ios-<version>.md`.

Mac releases are Developer ID signed, notarized by Apple, stapled, checked by
Gatekeeper, signed for Sparkle with the permanent EdDSA key, uploaded to GitHub
Releases, and listed in the GitHub Pages appcast.

## Permanent identifiers

- Repository: `mikwiseman/openramble`
- Bundle identifier: `is.waiwai.dictation`
- Sparkle feed: `https://mikwiseman.github.io/openramble/appcast.xml`
- Download page: `https://ramble.is/` — the product's main landing. It
  pins the version, the build number and the DMG link, so every release must
  update it and the download links in the Voice v3 article. Both live in
  `waiwai` under `apps/web/src/app/ww/ramble/` in `page.tsx` and
  `voice-v3/page.tsx`, each guarded by its own `page.content.test.ts`.
- DMG name: `OpenRamble-<version>.dmg`

Do not change the production bundle identifier. Existing Accessibility grants
are attached to it.

Do not run Sparkle `generate_keys`. The public key embedded in existing builds
requires the matching private key. Recover the permanent key described in
[AGENTS.md](../AGENTS.md) if it is missing.

## Release-machine setup

Use an Apple Silicon Mac. The universal artifact check verifies both halves of
every binary without running them (slices, minimum system version, signature)
and runs this Mac's own half, including offline recognition. The Intel half is
built and run on an Intel Mac by CI's "Intel Mac" job, which a release requires
to be green on the commit it ships.

Do not run the Intel half on the release Mac. Until 0.42.1 the check did, under
Rosetta, and macOS 27 lists that under Legacy Software against OpenRamble's own
bundle identifier and warns the person at that Mac that OpenRamble "includes a
component that will not open in macOS 28". Intel support remains experimental:
native speed and microphone behavior on Intel hardware are not measured.

It needs Xcode 26.4 or newer, for Swift 6.3, and Xcode's Metal compiler, which
is a download of its own. [The lesson helper](#the-lesson-helper) is built with
both. This says whether they are there, and what to do if not:

```bash
xcodebuild -downloadComponent MetalToolchain
./scripts/build-lesson-helper.sh --check
```

Run once on a trusted Mac:

```bash
./scripts/bootstrap-release-secrets.sh
```

This validates or restores:

- the permanent Sparkle key at `~/.openramble/sparkle-key`;
- file-based App Store Connect API credentials;
- the dedicated offline Developer ID release keychain.

No login-keychain password or interactive prompt is required after the release
machine has been prepared.

### A new certificate every year

A Developer ID certificate lasts one year. The next one is made while the old one still
works, and only the Account Holder can do it. Apple asks for an intermediary: choose
**G2 Sub-CA**, because [any other may give a certificate that ends in 2027](https://developer.apple.com/help/account/certificates/replace-developer-id-certificates).

The new one has the same name as the old one, and both may lie in the keychain. The scripts
sign with the valid one that ends last, by its fingerprint, and say which it is.
`./scripts/early.py --try` proves it and publishes nothing. Never revoke the old one: Apple
then no longer lets the versions open that it signed.

## Preflight

The release script requires:

- a clean `main` branch exactly matching `origin/main`;
- the core of the tests green for exactly this code, wherever it ran; see
  [What a version waits for](#what-a-version-waits-for);
- matching marketing and bundle versions in `apps/macos/project.yml`;
- English release notes at `docs/release-notes/<version>.md`;
- an installed recognition model for both offline runtime checks;
  `WAI_MODELS_ROOT` is honoured by them, so keep a release-only copy
  (`~/.openramble/release-models`, installed with `asr-bench install`
  under that root) and export it for the release. The tests with real models
  look only there too, for the speaker models as well
  (`speaker-diarization-coreml`), and are skipped without it. A machine
  wiped for a from-scratch install test can then still cut a release, and the
  release never depends on the tester's own installation;
- a valid Developer ID identity and App Store Connect notarization key;
- the permanent Sparkle private key.

Live voice benchmarks and the optional manual evidence matrix are not release
requirements.

## Shipping

```bash
./scripts/ship.sh
```

That is the whole command, from any directory in the repository. It moves the
release worktree to `origin/main`, finds the Sparkle key, the signing identity
and the model root, runs the build below, creates the GitHub release, uploads
the image and its matching symbols archive, publishes the feed, and then **fetches the live feed off the
internet and reads it**. It either ends by printing that the version is live
and its image downloads, or it fails.

Use `./scripts/ship.sh --dry-run` to check that a release could run — version,
notes, keys, identity, model — without building anything.

Nobody merges into main between the last commit of a version and its feed: the script builds
only the newest main, and pushes the feed on top of it.

That last step is not ceremony. `release.sh` alone ends by printing four things
to do by hand, and those four steps are where releases die: 0.11.1 was built
and version-bumped and never existed for anyone, because the tail was never
run and nothing said so. The feed kept serving 0.11.0 and looked healthy doing
it. A release is not a build that succeeded; it is a feed that serves it.

### What a version waits for

The core, and nothing else: the classes of [`scripts/ci/core-tests.txt`](../scripts/ci/core-tests.txt),
one test in five. No word is lost, the microphone opens and closes, what is private stays
private, the next update arrives, Ramble opens and does what the keys say.
`./scripts/check.sh core` runs them, and it is the same command at GitHub ("Core on a Mac"),
on the Mac mini and on the Mac that makes the version. The first green answer counts.

| | Runs | Holds back |
|---|---|---|
| a pull request, a merge | what the change touches: Linux and Windows in five minutes, the core on one Mac | a merge waits for Linux and Windows, not for the Mac |
| a version for whoever tries things early | the core, beside the build | the version |
| a version for everybody | the core; an Intel Mac and the lesson helper if their code changed | the version |
| the night | every test on every platform, on the newest commit of main | nothing |

What the night found stands on the page of its run, under "Red this morning", with the last
change of each red test. `python3 scripts/ci/morning.py RUN` prints the same list for any run.
A pull request that should see all of it before a merge gets the label `all tests`.

Measured in December 2026: of 87 red tests in two days 12 had found a fault. Three times
fewer tests found 95 of 100 planted faults that all of them found, ten times fewer 78.

### Nothing is tested twice

A CI job that was green leaves a proof: a name made of the job and a checksum of
all files it could read, the workflow and the pinned Xcode among them
([`scripts/ci/proof.py`](../scripts/ci/proof.py)). A merge that changed nothing
finds the proof of its pull request, and the release finds it too. So

- `release.sh` runs here only what has no proof, by itself;
- `./scripts/check.sh` keeps the same kind of note on this Mac, committed or not,
  and `CHECK_AGAIN=1` runs everything nevertheless;
- the word of a Mac of our own counts for the core as well: `./scripts/early.py word green`
  sets it for one commit;
- the Intel half and the lesson helper's sums cannot run here. Their proofs hold until
  something changes in what they read, `engine/` above all. The script waits for GitHub
  while they run and stops if one is red. `RELEASE_WITHOUT="intel"` goes ahead without,
  when GitHub has no machine and somebody decided it;
- the proofs count only while this Mac has the Xcode that CI tests with
  (`scripts/ci/xcode-version`). To move to a new one, install it here, change the
  file, and check that GitHub's image named in `ci.yml` has it;
- the tests that dictate with the real model run at every release, because
  GitHub's machines have no model, and the image itself is always built, signed,
  opened and checked anew.

At night CI asks for no proof and runs everything. GitHub starts that run six to eight hours
late, so `ci.yml` asks for it in the evening. When GitHub has no machine for
a job and drops it, `again.yml` starts it again.

GitHub gives the account five Macs at a time, for all branches together. A pull
request that can wait gets the label `no mac`: it runs everything but the Mac
jobs, and taking the label off starts them. The label counts from the next push
on, so a new pull request asks for Macs until something is pushed to it again.

### Early versions

```bash
git push origin COMMIT:refs/heads/early/NAME   # GitHub gives a first answer, beside all others
./scripts/early.py                             # builds, tests the core, and out it goes

./scripts/early.py --after-round               # or: another Mac tests it, and out it goes after:
./scripts/early.py word green                  # said for this commit where `gh` is signed in
```

This Mac runs the core once it has compiled, while Apple checks the image, so it adds a
minute or two. With `--after-round` it runs no tests at all: when the image is finished, the
command waits for the word about the core on another Mac, and publishes within a minute and
a half of it. The word is a status named `round` of
the commit at GitHub, so only somebody who may push can say it; `word red` stops the version
and keeps the image. While one waits, the next is built, and each has its own number.
A number is given once, also when its image was never published: somebody may have it.

The person at this Mac can have it as soon as its core is green. `./scripts/bring.py`
waits for a quiet moment, without a dictation, a recording, a waiting draft, a call or an app
that listens, keeps the program with its settings and data in `~/.openramble/before-156.2`, and
puts the finished image into Applications under the number that the others will get.
`./scripts/bring.py back` is the way back.

`--try` does everything but publishing, and `./scripts/early.py` publishes
that image later, without standing in line behind a build. An image is kept
for a day, and built again only if the commit or the image is another one or something newer
went out meanwhile. On a branch under `early/` GitHub runs only the dictation tests on
Linux, so whoever made the change knows after five minutes if it lost a word, no Mac is
needed, and ten commits are tested at once. A push to a pull request, however, ends the tests of the push before it. `early.py`
deletes the branch when its version is out: the tag holds the commit from then on.

For the people who switched on early versions in Settings. It is made of any commit that
is on GitHub, needs no merge, and is for Apple silicon only. It stands in the same feed
under the channel `early`, which nobody else is offered, with a number like 153.2: higher
than the normal version before it and lower than the next one, so everybody comes back to
the normal way by themselves. On GitHub it is a pre-release with the tag `early-153.2`.

It is built in `~/.openramble/early/folder`, wherever it was asked for, so only what has
changed since the last one is compiled; a fresh checkout compiles for ten minutes and more.
The folder it was asked from can be worked in at once. Two builds wait for each other, a
finished image waits for nobody.
Everything runs with the lowest priority, so whoever works on that Mac goes first, their
dictation above all.
`./scripts/early.py --from-nothing` compiles all of it again.

Before anybody gets it, three questions are asked, because nothing repairs them later: are
the core of the tests green, does the finished app dictate without a network and open in an
empty home, and would the version that people have accept it as an update. All other tests
run at night and stop no version. If one turns out to be bad, `take-out` stops offering it.
That does not help those who have it already:

```bash
./scripts/early.py back early-153.1   # the last good one again, as 153.3
./scripts/early.py back v0.72.0       # or the last normal version
./scripts/early.py take-out 153.2     # only stop offering one
```

Take the last good early version if there is one. 0.72 has no switch for early versions:
whoever goes back to it is offered nothing before the next normal version.

What only early versions have is built along: transcribe.cpp, which reads the other model for
Russian, by `scripts/build-cohere-ear.sh` with cmake. A folder that has
it can't make a normal version: `scripts/release.sh` says so.

Two small files that the microphones and whispers need are not public: `aim-at-me.bin` and
`whisper-owner.bin`, in `Packages/LocalASR/Sources/LocalASR/Resources`. git ignores them, and
without them their tests are skipped. No version for people is built without them:
`python3 scripts/ci/proof.py weights` says which one is missing or another one.

`back` compiles nothing. It takes the published program, gives it a higher number and has
it signed and notarized once more. How long every step took, and which parts of the image
took longest, is in `~/.openramble/early/times.jsonl`.

An early version compiles file by file, a release each module as one whole: the optimizer
does a whole module on one processor core, minutes after every change. And it is made by
`xcodebuild build`, because `archive` always begins from nothing.
`SWIFT_COMPILATION_MODE=wholemodule ./scripts/early.py` builds an early one like a release.

### Build, sign, notarize, and update the feed

`ship.sh` calls this; run it directly only when you want the build without the
publish.

```bash
WAI_MODELS_ROOT="$HOME/.openramble/release-models" \
SPARKLE_KEY_PATH="$HOME/.openramble/sparkle-key" \
./scripts/release.sh
```

Never pipe it into `tail` or `head` to shorten the output. A pipeline reports
the exit code of its last command, so a refusal to build reads as a release
that worked — which is exactly how a release goes missing.

The script checks the shipping network surface, runs what has no proof yet,
dictates with the real model, traces a recognition for network calls, and always
creates a fresh universal arm64/x86_64 archive and DMG from the checked-out SHA. It
rechecks that HEAD and tracked inputs stayed unchanged before the archive and
again after exact-DMG verification. Reusing an earlier artifact is deliberately
unsupported.

CI also runs `UNSIGNED_RELEASE_TOPOLOGY=1 ./scripts/build-dmg.sh`. That mode is
CI-only and ad-hoc signed, but it exercises the production product name,
permanent bundle identifier, Release configuration, archive layout, and DMG
name. It is structural coverage only; it cannot substitute for Developer ID,
notarization, Gatekeeper, or the release-time offline-recognition gate.

The build signs nested Sparkle components, the command-line tool and the lesson
helper from the inside out, submits the DMG for notarization, staples the ticket, and verifies
Gatekeeper acceptance. It then mounts that exact read-only DMG and verifies the
app name, production bundle identifier, version, build, feed URL, permanent
public key, minimum macOS version, signatures, entitlements, architectures, and
resources. Finally, the packaged command-line tool (`openramble-cli`) loads the
installed model and recognizes a synthetic fixture while an OS sandbox denies
all network access. Only after those checks does the script sign the same DMG
with Sparkle EdDSA and update `docs/appcast.xml`.

The command-line tool links the complete `LocalASR` product, so its binary
contains the model downloader although it offers no command that downloads.
Do not describe this binary as transport-free: what a release proves is that it
recognizes speech while the system denies it the network.

### The lesson helper

"Learn my voice" is given by a second program in the app,
`Contents/MacOS/ramble-lessons` (`Packages/LessonHelper`). It is built with MLX,
which runs on Apple silicon only, so it is the one program in the image without
an Intel half. The app does not depend on it: it looks for the file, and an app
without it is whole and does not offer lessons.

- **Built** by `./scripts/build-lesson-helper.sh`, which `build-dmg.sh` calls
  after the archive. For a signed image it starts from nothing. It refuses an
  Xcode that is too old, a tag of MLX that has moved to another commit, a
  program for a newer macOS or another processor, missing Metal kernels, and MLX
  with JACCL.
- **Put** beside `openramble-cli`. Its Metal kernels go to
  `Contents/Resources/mlx-swift_Cmlx.bundle`, where MLX looks for them from the
  program's own folder and where the app's signature seals them. The licences of
  what is compiled in are in `Contents/Resources/lessons-LICENSES.txt`.
- **Signed** before the app, as `is.waiwai.dictation.lessons`, with the hardened
  runtime and no entitlements. MLX has macOS compile kernels while it runs, as
  Ramble's own engine does, and that needs none.
- **Checked** by `smoke-installed-artifact.sh` in the mounted image: arm64 and
  nothing else, macOS 14.0, kernels, licences, identifier, no entitlements. Then
  it runs `ramble-lessons --check-network`. MLX brings code for sockets, so the
  helper shuts the network for itself before anything else; here it tries to
  reach this Mac and a public address, and macOS has to refuse both. Do not run
  it under `sandbox-exec`: it could not shut its own network inside another
  sandbox, and stops.

A release has it only once `lesson-company-manifest.json` names the clips a lesson
cannot begin without. Until then the app offers no lessons, and `build-dmg.sh`,
`release.sh` and `ship.sh` leave the program out. `LESSON_HELPER=1` puts it in
all the same. `LESSON_HELPER=0` leaves it out.
Everyone who has switched the feature on then gets no more lessons with that
update.

A new version of MLX changes the version in `Packages/LessonHelper/Package.swift`
and the commit in `scripts/build-lesson-helper.sh`. Read what is new in it about
the network, and look for new licences.

For a Debug build, run `./scripts/build-lesson-helper.sh` once. Xcode takes the
result from `artifacts/lesson-helper` into `OpenRambleDev`.

## Symbols

`release.sh` archives the exact `.xcarchive`, including binaries and dSYMs, to
`~/.openramble/release-symbols/OpenRamble-<version>-symbols.zip` after verification.
It validates the UUIDs of the app, the CLI and the lesson helper, records version/build/source commit and binary
hashes, and refuses to overwrite a different build. This directory survives the
next build's cleanup. `ship.sh` uploads the ZIP alongside the DMG as a durable
backup on GitHub Releases. Keep these archives for every distributed version.
See [support reports](diagnostics.md) for symbolication and privacy limits.

## Publish

Upload the exact verified image and use the matching English notes:

```bash
VERSION=0.70.0
gh release create "v$VERSION" \
  "artifacts/dmg/OpenRamble-$VERSION.dmg" \
  "$HOME/.openramble/release-symbols/OpenRamble-$VERSION-symbols.zip" \
  --repo mikwiseman/openramble \
  --target "$(git rev-parse HEAD)" \
  --title "$VERSION" \
  --notes-file "docs/release-notes/$VERSION.md"
```

Commit and push the appcast change, then verify:

```bash
curl -fsSL https://mikwiseman.github.io/openramble/appcast.xml
```

The enclosure URL, byte length, build number, and EdDSA signature in the live
feed must exactly match the uploaded DMG.

## Final checks

1. `xcrun stapler validate` accepts the DMG.
2. `spctl --assess --type install --verbose=2` accepts the DMG.
3. The app inside the mounted image has the expected bundle identifier,
   version, build, update URL, and public key.
4. The packaged `openramble-cli` recognizes the synthetic fixture with
   `network*` denied by the OS, and the application contains no
   `openramble-asr-worker` from earlier versions.
5. The smoke test ended with "Lesson helper: arm64 alone, opened no connection
   when it tried".
6. The main landing at `https://ramble.is/` shows this version and build
   and downloads the same DMG.
7. An older installed build can discover and install the update through
   Sparkle.

## Windows and Linux

1. Raise the version in `Cargo.toml` and `apps/desktop/src-tauri/tauri.conf.json`,
   and that of our own crates in `Cargo.lock` and `apps/android/native/Cargo.lock`.
   `cargo metadata --locked` in both places says whether they agree. Write
   `docs/release-notes/desktop-<version>.md`.
2. When that commit is on `main`, tag it and push the tag:

   ```bash
   git tag "desktop-v$VERSION" && git push origin "desktop-v$VERSION"
   ```

3. The tag starts [`desktop-release.yml`](../.github/workflows/desktop-release.yml).
   GitHub builds the packages for Windows and for Linux and publishes each as
   soon as it is done: `.exe` and `.msi`, `.AppImage`, `.deb` and `.rpm`. The
   release is never marked as the latest one, because `releases/latest` has to
   stay the Mac's.
4. The workflow writes one line as the text of the release. Put the notes in:

   ```bash
   gh release edit "desktop-v$VERSION" --notes-file "docs/release-notes/desktop-$VERSION.md"
   ```

5. Check that all five files are there and carry the version, and start one of
   them on a real computer. The packages are not signed, so Windows warns about
   them. The app does not look for updates: the download page has to show the
   new files.

If a job failed after the tag was pushed and nothing was published, delete the
tag, fix the cause and tag again. Do not move a tag that people have downloaded
from.

## Android

Google Play takes a build from a machine with the upload key
(`~/.openramble/android-upload.jks` and its password beside it) and the service
account (`~/.google-play/service-account.json`). Today that is the release Mac.

1. Raise `versionCode` and `versionName` in `apps/android/app/build.gradle.kts`.
   Google never takes the same `versionCode` twice.
2. Bring `apps/android/store` up to date. `listing.json` holds the texts, in
   English only. `releaseNotesEnUs` is shown as "What's new".
3. Build, test and sign:

   ```bash
   ./scripts/build-android-release.sh
   ```

4. Try it, then publish it. Both commands need Python's `google-auth`. The
   first uploads everything, lets Google check it, and changes nothing:

   ```bash
   python3 scripts/play-publish.py --validate-only
   python3 scripts/play-publish.py --track production
   ```

   `--skip-listing` leaves the texts and pictures on Google Play as they are.
   Google then reviews the new version before people get it.

   A version that changes how a recording begins or ends goes to a part of the
   people first. Look at the crash reports in the Play Console a day later, then
   give it to all of them:

   ```bash
   python3 scripts/play-publish.py --track production --fraction 0.2
   python3 scripts/play-publish.py --to-everyone
   ```

Limits, which `play-publish.py` checks before it uploads: title 30 characters,
short description 80, full description 4,000, release notes 500, and two to
eight pictures. Pictures of 1080 x 1920 can also be shown in Google Play's
recommendations. They show the app's own screens, without prices, ranks, or
words such as "best", "new" and "download now".

These answers are given by hand in the Play Console. They follow from the code
and change only with it:

- **Data safety:** no data is collected and none is shared. The app connects to
  the internet only to download the speech model. The dictionary and the numbers
  go to devices the person added, over the local network, encrypted from one
  device to the other.
- **Foreground service:** the type is microphone. It lets a dictation go on when
  the person leaves the app.
- **Privacy policy:** `privacyPolicyUrl` in `listing.json`. The script does not
  send it.

## Model files

Each app names one exact revision of its model in a committed manifest, with
the size and the SHA-256 of every file. `scripts/generate-model-manifest.py`
writes it. A new model needs a new manifest, updated credits in
`THIRD_PARTY_LICENSES.md`, the package tests, the offline checks and a written
comparison with the model before it.

An extra model of the Mac can be finished before anybody is offered it. Until
then its manifest is marked `isPlaceholder`, the revision is all zeros, and the
app names it nowhere. To offer it, upload the file to both places, put the
revision into the manifest and take the mark out, and add the item to
`VoicePackManifests.published`. The package tests fail if only one of the last two
is done. `seeing-layers-manifest.json` waits like this. `TALKS.tsv`, which
`THIRD_PARTY_LICENSES.md` names, has to lie beside its file in both places.

The GitHub releases named `models-…` are the second place the apps download a
model from. Never delete them when old application releases are cleaned up.
