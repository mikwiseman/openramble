# Security policy

Write to **hi@mikwiseman.com**. Please do not open a public issue before there is a fix.

Say which version of Ramble and of your system you have, what you did, and what happened that should not have. Never send voice recordings or dictated text. A description in words is enough.

Only the newest version of each app gets fixes. Please check that the problem is still there in the newest one.

## What counts as a security problem

- Sound, recognized text or keystrokes leave your own devices, or go somewhere [the privacy page](docs/privacy.md) does not describe.
- They are stored somewhere else, or longer, than that page says, or they are in a log.
- A device you did not add, or added and then removed, gets your dictionary or your numbers, or Ramble talks to an address outside your local network. [How devices recognize each other](docs/sync.md)
- A model is installed although its checksum is wrong.
- The Mac app installs an update that is not signed with our key.
- Ramble types text or presses keys outside of a dictation you asked for.
- A page made from a recording loads something from the internet, or runs code that came from the recording.

## Good to know

- The Mac app does not run in Apple's sandbox, because typing into other apps needs the Accessibility permission. Watching for the dictation key and downloading the speech model are intended.
- The Windows installers are not signed yet. Download them only from [our releases](https://github.com/mikwiseman/openramble/releases). GitHub shows the SHA-256 of every file there.
- History and Recordings on the Mac are ordinary files, and Time Machine backs them up like your other documents. The sound of a dictation in progress, sound saved after an error, voice profiles, models and the keys of your devices are left out. [Where everything is stored](docs/privacy.md#what-ramble-stores)

## Release key

The private key that signs Mac updates is stored outside the repository and outside of CI. It is the only key that can update installed copies. It must never be generated again. If it may have leaked, stop publishing the update feed first. Do not make a new key as a quick way out.
