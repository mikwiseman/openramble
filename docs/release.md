# Mac release process

This page is about the Mac app. The other apps are released on their own:

- Windows and Linux: the tag `desktop-v<version>` starts
  [`desktop-release.yml`](../.github/workflows/desktop-release.yml), which
  builds the packages and publishes them with the notes in
  `docs/release-notes/desktop-<version>.md`.
- iPhone and Apple Watch: `./scripts/upload-ios.sh` sends a build to TestFlight.
  "What's New" for the App Store is in `docs/release-notes/ios-<version>.md`.
- Android: `./scripts/build-android-release.sh` builds the signed bundle and
  `scripts/play-publish.py` uploads it to Google Play with the texts and the
  release notes in `apps/android/store/listing.json`.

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

## Preflight

The release script requires:

- a clean `main` branch exactly matching `origin/main`;
- a successful CI run for the same commit, or the complete local check, which
  the script then runs itself (`VERIFY=local`);
- matching marketing and bundle versions in `apps/macos/project.yml`;
- English release notes at `docs/release-notes/<version>.md`;
- an installed recognition model for both offline runtime checks;
  `WAI_MODELS_ROOT` is honoured by them, so keep a release-only copy
  (`~/.openramble/release-models`, installed with `asr-bench install`
  under that root) and export it for the release. A machine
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

That last step is not ceremony. `release.sh` alone ends by printing four things
to do by hand, and those four steps are where releases die: 0.11.1 was built
and version-bumped and never existed for anyone, because the tail was never
run and nothing said so. The feed kept serving 0.11.0 and looked healthy doing
it. A release is not a build that succeeded; it is a feed that serves it.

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

The script checks the shipping network surface, runs the package and
application tests, traces a recognition for network calls, and always creates a
fresh universal arm64/x86_64 archive and DMG from the checked-out SHA. It
rechecks that HEAD and tracked inputs stayed unchanged before the archive and
again after exact-DMG verification. Reusing an earlier artifact is deliberately
unsupported.

CI also runs `UNSIGNED_RELEASE_TOPOLOGY=1 ./scripts/build-dmg.sh`. That mode is
CI-only and ad-hoc signed, but it exercises the production product name,
permanent bundle identifier, Release configuration, archive layout, and DMG
name. It is structural coverage only; it cannot substitute for Developer ID,
notarization, Gatekeeper, or the release-time offline-recognition gate.

The build signs nested Sparkle components and the command-line tool from the
inside out, submits the DMG for notarization, staples the ticket, and verifies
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

## Symbols

`release.sh` archives the exact `.xcarchive`, including binaries and dSYMs, to
`~/.openramble/release-symbols/OpenRamble-<version>-symbols.zip` after verification.
It validates the app and CLI UUIDs, records version/build/source commit and binary
hashes, and refuses to overwrite a different build. This directory survives the
next build's cleanup. `ship.sh` uploads the ZIP alongside the DMG as a durable
backup on GitHub Releases. Keep these archives for every distributed version.
See [support reports](diagnostics.md) for symbolication and privacy limits.

## Publish

Upload the exact verified image and use the matching English notes:

```bash
VERSION=0.65.0
gh release create "v$VERSION" \
  "artifacts/dmg/OpenRamble-$VERSION.dmg" \
  "$HOME/.openramble/release-symbols/OpenRamble-$VERSION-symbols.zip" \
  --repo mikwiseman/openramble \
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
5. The main landing at `https://ramble.is/` shows this version and build
   and downloads the same DMG.
6. An older installed build can discover and install the update through
   Sparkle.

## Model files

Each app names one exact revision of its model in a committed manifest, with
the size and the SHA-256 of every file. `scripts/generate-model-manifest.py`
writes it. A new model needs a new manifest, updated credits in
`THIRD_PARTY_LICENSES.md`, the package tests, the offline checks and a written
comparison with the model before it.

The GitHub releases named `models-…` are the second place the apps download a
model from. Never delete them when old application releases are cleaned up.
