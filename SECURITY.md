# Security policy

Report a security problem privately to hi@mikwiseman.com. Please do not open a public issue before there is a fix. Never attach voice recordings or dictated text. A description in words is enough.

Fixes go into the newest version. Older versions get none.

## What counts as a security problem

- Sound, recognized text or keystrokes leave the device in any way that [the privacy page](docs/privacy.md) does not describe.
- They are stored somewhere else, or longer, than that page says.
- A device you did not add, or added and then removed, gets your dictionary or your numbers.
- A model is installed although its checksum is wrong.
- The Mac app installs an update that is not signed with our key.
- Ramble types text or presses keys outside of a dictation you asked for.
- A page made from a recording loads something from the internet, or runs code that came from the recording.

## Good to know

- The Mac app does not run in Apple's sandbox, because typing into other apps needs the Accessibility permission. Watching for the dictation key and downloading the speech model are intended.
- The Windows installers are not signed yet. Download them only from [our releases](https://github.com/mikwiseman/openramble/releases). GitHub shows the SHA-256 of every file there.
- On the Mac, recordings and History are ordinary files, so Time Machine backs them up. Sound of a take in progress, recovered sound and the voice profile are left out of backups. [Where everything is stored](docs/privacy.md#what-openramble-stores-locally)

## Release key

The private key that signs Mac updates is stored outside the repository and outside of CI. It is the only key that can update installed copies. It must never be generated again. If it may have leaked, stop publishing the update feed first. Do not make a new key as a quick way out.
