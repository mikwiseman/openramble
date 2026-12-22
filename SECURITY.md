# Security policy

Report vulnerabilities privately to hi@mikwiseman.com. Please do not open a
public issue before a fix is available, and never attach voice recordings or
dictated text. A written description is sufficient.

## Security-sensitive behavior

The following are considered vulnerabilities:

- transmitting audio, recognized text, or unrelated keystrokes off the person's
  own devices;
- storing that data outside the locations and retention rules documented in
  [`docs/privacy.md`](docs/privacy.md);
- accepting a device the person did not add, or an address outside the local
  network, for the shared dictionary ([`docs/sync.md`](docs/sync.md));
- bypassing model checksum verification;
- allowing an unsigned or incorrectly signed application update;
- using Accessibility permission to insert text or trigger actions outside the
  requested dictation flow.

On the Mac, recordings live under
`~/Library/Application Support/OpenRamble/Recordings` and remain there until
the person moves them to the Trash. Dictations live under `History` beside it,
for as long as "Keep dictations" says. A screen recording stores its local
`video.mp4` beside the WAV, transcript and metadata. Recovery audio after a
technical failure may remain under `RecoveredAudio` for up to seven days. Recognized text is never written to logs or sent to
a service. History and Recordings are part of Time Machine backups; `Takes`,
`RecoveredAudio`, the models and the voice profiles are left out.

The Mac app is intentionally not sandboxed because inserting text into other apps
requires Accessibility access. The presence of the global hotkey monitor and
the explicit model download from Hugging Face are documented product behavior,
not vulnerabilities by themselves.

## Release key

The Sparkle private key is stored outside the repository and CI. It is the only
key that can update existing installations and must never be regenerated. If a
compromise is suspected, stop publishing the update feed and begin an incident
response; do not create a replacement key as an automatic recovery step.
