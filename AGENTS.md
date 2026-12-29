# Release secrets and publishing

Code conventions are documented in [CLAUDE.md](CLAUDE.md), and the build and
release process is documented in [docs/release.md](docs/release.md). This file
only describes release state that must not be stored in the repository.

For experiments, ideas and competitor notes, start with [the shared research index](research/README.md). Record measured outcomes and reasons to revisit a decision there.

## How this project is worked on

Small changes, landed often, released often. That is the whole method, and it
is a reaction to what happened without it: 0.11.1 was built, version-bumped,
and never existed for anyone — the release was a build plus four manual steps,
the steps were never run, and nothing anywhere said so. The feed kept serving
the previous version and looked healthy doing it.

So:

- **Commit and push as work finishes**, not when a theme is complete. A branch
  that holds a week of work is a week nobody can use and a week of unmerged
  risk.
- **Release often.** `./scripts/ship.sh` is the whole release, one command, and
  it ends by fetching the live feed and reading the version out of it. If
  shipping is cheap, shipping frequently is the obvious thing to do; the script
  exists to keep it cheap.
- **A release is a feed that serves it, not a build that passed.** Verify by
  fetching, never by trusting an exit code. Never pipe a release script through
  `tail` — a pipeline reports its last command's status, so a refusal to build
  reads as success.
- **Do not add machinery to work around machinery.** A previous round of
  well-meant complexity made recognition slower, not faster. When something is
  wrong, prefer removing to adding, and find the cause before building a guard
  against the symptom.
- **Verify by looking.** Tests cannot see a control that renders as a checkbox
  instead of a switch, a border under the close button, or a window that opens
  behind the editor. Screenshot the running app and read it.
- **Bump the patch digit.** Frequent releases and a fast-climbing minor number
  are not the same thing. A fix, a layout correction, a moved control — those
  are 0.17.1, 0.17.2. The minor digit is for something a person would notice
  as new: a feature, a setting they did not have. Shipping often should not
  make the version look like the app was rewritten weekly.
- **A test that passes against the broken code is worse than no test.** Before
  trusting a new test, run it against the unfixed behaviour and watch it fail.

## Sparkle private key

The Sparkle private key moves between trusted release machines. It belongs to
the product, not to an Apple account.

| Item | Value |
|---|---|
| Storage | 1Password, `Development` vault |
| Item ID | `mnt44t2qfcoavybwxokaqxx6se` |
| Secret reference | `op://Development/mnt44t2qfcoavybwxokaqxx6se/password` |
| Local path | `~/.openramble/sparkle-key`, mode `0600` |
| Public half | `SUPublicEDKey` in `apps/macos/project.yml` |

The public key is embedded in every distributed build. An installed copy will
only accept an update signed by the matching private key. Losing the private
key and generating another pair would permanently strand existing users.

Therefore, **never run `generate_keys` for this product**. If the key cannot be
found, recover the existing key instead of creating a new one.

The private key is deliberately stored outside the macOS login keychain so it
can be recovered after loss of a release machine.

## Preparing a release machine

```bash
./scripts/bootstrap-release-secrets.sh
```

The script validates an existing Sparkle key or restores it from 1Password,
then validates file-based App Store Connect credentials. It never prints key
contents or credential identifiers.

The machine must have `~/.appstoreconnect/config.json` and the selected `.p8`
under `~/.appstoreconnect/private_keys/`; both files must have mode `0600`.

## App Store Connect and Developer ID

Notarization normally uses an App Store Connect Team API key:

- config: `~/.appstoreconnect/config.json` with `key_filepath`, `key_id`, and
  `issuer_id`;
- key: `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`;
- both files use mode `0600`;
- recovery backup: 1Password `Development`, item ID
  `zavvctbf6g4el7ygzphjb7mvu4`.

Release scripts never read App Store Connect credentials directly from
1Password. Transfer them between trusted release machines through a secure
channel and verify them with `xcrun notarytool history --key ... --key-id ...
--issuer ...`.

A Developer ID Application certificate with its private key is also required.
It can be installed through Xcode or recovered from the archived `.p12`. Check
available identities with `security find-identity -v -p codesigning`.

Autonomous releases use a dedicated release keychain rather than the login
keychain:

| Item | Path |
|---|---|
| Keychain | `~/.openramble/release.keychain-db` |
| Keychain password | `~/.openramble/release-keychain-password` |
| Recovery identity | `~/.openramble/developer-id.p12` |
| `.p12` password | `~/.openramble/developer-id-export-password` |

All four files use mode `0600`. `scripts/bootstrap-release-secrets.sh` unlocks
the release keychain without a GUI, puts it first in the user search list, and
selects the Developer ID identity by fingerprint. If the keychain is missing,
the script can restore it from the encrypted `.p12` and password files.

## Release

```bash
SPARKLE_KEY_PATH="$HOME/.openramble/sparkle-key" \
./scripts/release.sh
```

The release script requires a clean `main` branch that matches `origin/main`
and whose core of tests (`scripts/ci/core-tests.txt`) was green for exactly this code,
at GitHub, on a Mac of ours or on this one; it runs what wasn't. All other tests run at
night. It validates release notes,
offline runtime behavior, the Developer ID signature, notarization, stapling,
Gatekeeper acceptance, and the exact Sparkle EdDSA signature of the DMG.

Live voice benchmarks and the manual release matrix may be collected as audit
evidence, but neither is a release requirement. Never fabricate results or
automatically replace missing evidence with `pass`.

## Application identifier

The bundle identifier `is.waiwai.dictation` is permanent because existing
macOS Accessibility permission grants are attached to it. Changing it would
force every user to grant permission again. `scripts/build-dmg.sh` enforces
this identifier. The Android app uses the same application ID
(`is.waiwai.dictation`).

## Android upload keystore and Play publishing

| Item | Value |
|---|---|
| Developer account | `WaiWai, LLC` (`6438726122763823249`), App ID `4974346823417858486` |
| Upload keystore (local) | `~/.openramble/android-upload.jks` (`0600`, alias `openramble`) |
| Keystore password (local) | `~/.openramble/android-upload-password` (`0600`) |
| Play service account (local) | `~/.google-play/service-account.json` (`0600`) |
| Upload keystore (1Password) | `Development` vault, item ID `gnd6gyefysr6552eicnepzrwge` |
| Signing configuration (1Password) | `Development` vault, item ID `x4uo5ikwifa3bpvgrrvbyyov6m` |
| Play service account (1Password) | `Development` vault, item ID `pgi2t4v6kqaid4zemhz2qdypyu` |
| Upload cert SHA-256 | `03:FA:0C:BA:5B:7A:80:05:4F:E5:A2:FE:9B:30:58:3B:F3:E2:F3:5F:4E:1E:BC:35:FA:36:93:F3:FC:ED:1B:C7` |

Build a signed `.aab` with `./scripts/build-android-release.sh` and upload via
`python3 scripts/play-publish.py`.
