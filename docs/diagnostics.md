# Support reports

The shipping app has one export button: **Settings → General → Save a report**.
It creates a ZIP locally and reveals it in Finder. The user shares it manually.
There is no reporting service, custom crash handler, upload or post-crash prompt.

`SupportLogs/events-YYYY-MM-DD.jsonl` is an allowlisted event journal, enabled by
default, bounded to seven UTC dates and 5 MB total. On the Mac the folder is mode
`0700`, each file is mode `0600`, and both are excluded from backups (with retry
tracking if setting the exclusion fails). Turning the existing switch
off clears it. Writes run on a utility queue and close after each event. A process
crash preserves completed appends; power loss or an immediate crash before a
queued append reaches disk may lose the latest event. Export skips partial lines.
No free-text logging API is exposed.

Completed dictations include numeric audio/engine/file-read timings, the count
of pre-recognized segments and whether PCM came from the WAV. Recognition
failures record an allowlisted category and the native runtime status when
available, never the error description. Reports from 0.31.0 contain only the
overall completion time and a generic failure event, so they cannot identify
the cause of every failed recognition.

From 0.31.2, `dictationStageFailed` includes an allowlisted stage (capture freeze,
readable WAV, model preparation, or recognition), elapsed milliseconds, and a
timeout flag. `recognitionFallback` records a failed segment, retaining a native
numeric status when present. Successful recovery does not erase that fallback
event. Up to 0.33.0 it was also written as `noSegments` for every ordinary take
recognized whole, which was most takes; older journals still contain those lines.
Completed dictations also include capture-freeze, WAV-readiness and
model-preparation durations. These durations can overlap background work and
must not be summed as a total.

After 0.33.0, completed dictations also include `microphoneStartupMilliseconds`
and `pasteMilliseconds`. The first runs from the capture accepting the start to its
first 16 kHz frame. It is not key-down to speech: the built-in microphone then
spends about 180 ms more delivering near silence before the room is audible.
The second runs from key-up until ⌘V was sent. Sent is not landed: the target
app may accept the paste later, or never.

After 0.33.1, completed dictations also include `engineTotalMilliseconds`,
`diskReadBytes` and `engineIdleSeconds`. `engineMilliseconds` remains the tail
recognized after key-up; the total adds the pieces recognized while the person
spoke, one of which may still be running at key-up. `diskReadBytes` is what the
app process read from disk between key-down and the text: a few megabytes when
the model was resident, hundreds when it came back from swap.
`engineIdleSeconds` is how long the engine had not run when the key went down.
`lostAudioMilliseconds` is audio the microphone produced that the capture never
received, read from the device's own sample times: zero on an ordinary take.

After 0.38.0, completed dictations also include `readMilliseconds`: key-up until
the pasted text was first read by anyone. Minus `pasteMilliseconds` it is how
long the app in front took to accept the paste, which is the number that says
whether the clipboard comes back too soon for a slow application. A
`dictationWarning` now carries a `failureReason` when a paste did not land:
`pasteUnread` (sent, read by nobody), `pasteUnreadWhileTypingProtected`,
`pasteTargetChanged`, `pasteTargetGone`, `pasteBehindAnotherPaste`,
`pasteModifiersHeld`, `pasteWithoutAccessibility`, `pasteClipboardFailed` or
`pasteFailed`. A case name only: no words and no application name.

After 0.44.0, completed dictations also include `microphoneKind` and
`microphoneSampleRate`. The kind is how the take's microphone is attached to
the Mac: `builtIn`, `bluetooth`, `usb` or `other`, from the device's Core Audio
transport. The rate is what the device itself delivered, in Hz, before the
conversion to 16 kHz. A Bluetooth headset records in its call profile, at
8,000, 16,000 or 24,000 Hz, where the built-in microphone gives 44,100 or
48,000. Read beside `microphoneStartupMilliseconds`, they say whether a slow
start was a headset changing profile. The device's name is never written,
because it is often a person's name. `research/bluetooth-2026-11/microphones.py`
prints the start time and the lost audio for each kind.

In 0.70.0, completed dictations also include the engine-internal breakdown of
the tail recognition call: `melMilliseconds`, `encodeMilliseconds`, and
`decodeMilliseconds`. Allowlisted event cases also cover empty recognitions
(`dictationUnrecognized`), camera and screen-setup lifecycle (`cameraChanging`,
`cameraChanged`, `cameraFailed`, `cameraEnabled`, `cameraDisabled`,
`screenSetupOpened`, `screenSetupClosed`), and voice-lesson steps and counts
(`lessonStarted`, `lessonVoices`, `lessonTeacher`, `lessonLearned`,
`lessonTested`, `lessonPaused`, `lessonResumed`, `lessonBetter`,
`lessonNotBetter`, `lessonTooLittle`, `lessonFailed`, `lessonStopped`). As
before, no words, audio, frames, or device names can enter the journal.

After 0.75.0, a dictation with the camera also writes `dictationLips`: whether
the camera opened (`cameraOpen`), how much of the time it saw a face
(`facePercent`), how many pictures came in a second (`picturesPerSecond`), and what
became of the lips (`result`): `had-a-say`, `asked-no-say`, `too-late`,
`another-language`, `no-english-model`, `spoken-aloud`, `nobody-spoke`, `not-aimed`
(a long take, or not the MacBook's own microphones) or `not-asked`. Where they were
asked and had nothing to say, `result` is the reason: `no-pictures`, `no-face` (not
there for half of the words), `several-faces`, `face-jumped`, `too-long`,
`reader-not-open` or `no-answer`.

After 0.75.0, two events say why whispering didn't work, in `whisper`:
`takeLeftBlank`, a take in which Voice Lock heard none of the person's words, and
`whisperLessonPiece`, one piece of the whisper lesson. `outcome` is `offered`
(its words were shown for a click) or `blank`, and in the lesson `counted` or the
reason why not. `route` is what the answer of the network for the three
microphones led to; `whisperPercent`, `nobodyPercent`, `alonePercent` and `keptDB`
are that answer. `pitchPercent`, `breathRiseDB` and `lowSoundDBFS` describe the
sound, `lessonLowSoundDBFS` the loudness of the taught voice, `likenessPercent`
how like it the piece was. Whole numbers only: no words, no sound and no voiceprint.

The ZIP contains `system.json`, `events.jsonl`, `README.txt`, and at most five
redacted Apple `.ips` crash reports (each source limited to 5 MB, last seven days).
Only reports with OpenRamble's bundle identifier and process name are accepted;
the bundled CLI is also identified by its fixed code-signing identifier.
The collector checks the user's and system DiagnosticReports folders, including
Retired. Inaccessible, malformed or unsupported reports are counted, never copied
raw. Native stack frames, offsets and image UUIDs remain usable for symbolication.
Free-form exception messages, thread names, queues, personal paths and identifiers
are omitted. No audio, text, image, user settings dump, other applications' logs
or whole-system log archive is included. An empty journal or unavailable crash
report still produces a useful ZIP with a clear explanation.

Every shipped release also preserves its exact `.xcarchive` in
`~/.openramble/release-symbols/OpenRamble-<version>-symbols.zip` and attaches that
archive to the GitHub release. `symbols.json` records build, source commit, binary
hashes and architecture UUIDs. Main-app and CLI dSYMs must match before publishing.
Download the matching release's symbol archive, extract it, and use Xcode or
`xcrun crashlog` / `atos` with the matching UUID and architecture. Rebuilding the
same source does not recreate a missing dSYM. A report with no stack frames cannot
be repaired by symbols; register addresses can sometimes locate the leaf frame.

Apple references (checked 2026-09-27):
- [Acquiring crash reports](https://developer.apple.com/documentation/xcode/acquiring-crash-reports-and-diagnostic-logs)
- [Symbolicating a crash report](https://developer.apple.com/documentation/xcode/adding-identifiable-symbol-names-to-a-crash-report)
- [Logging privacy](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code)

The performance research build below is separate. Its existing release prohibition
and `OPENRAMBLE_DIAGNOSTICS` gate remain unchanged.

# Performance diagnostics build

A diagnostics build is an ordinary build of OpenRamble that also writes one
durable record per dictation, describing where the time went and what the
machine was doing around it. It is meant for one person's own machine while a
latency question is open, and it is never distributed.

## Why it exists

Two blind spots made a real report ("sometimes a take takes ten seconds") not
diagnosable from the shipping signal:

1. **The system log rotates too fast.** `info`-level entries on a busy Mac are
   gone within hours, so a rare slow take is unreadable by the time anyone
   looks. The shipping `stop→text` line is now `notice` and carries the stage
   breakdown, which helps — but a durable file that never rotates helps more.
2. **A total cannot name a cause.** "Stop → text = 10 s" is the same number
   whether the model had to be loaded, the model was loaded but its pages had
   been reclaimed, the accelerator was busy with another process, or
   recognition was genuinely slow. Those are four different bugs.

So the record separates the stages, and samples the memory subsystem on both
sides of the take. If a resident engine was faulted back in, `workerPageins`
and `decompressions` rise across a take that never went near a model load. If
they stay flat while `enginePreparation` carries the seconds, the model was
simply not resident. If every stage is small and `stopToText` is not, the cost
is somewhere the stages do not cover yet, and that is worth knowing too.

## Building one

```bash
OPENRAMBLE_DIAGNOSTICS=1 ALLOW_DIRTY_BETA=1 ./scripts/build-installable-beta.sh
```

Same bundle identifier, same Developer ID, same designated requirement as a
release build — deliberately, so the existing Accessibility grant survives and
the instrumented app *is* the daily driver rather than a lookalike that never
sees the failure.

## Where the records go

`~/Library/Application Support/OpenRamble/Diagnostics/dictation-YYYY-MM-DD.jsonl`,
one JSON object per line. Nothing is ever uploaded; nothing is deleted
automatically.

Each record carries durations in seconds (`microphoneStartupSeconds`,
`captureFreezeSeconds`, `enginePreparationSeconds`, `recognitionSeconds`,
`engineProcessingSeconds`, `engineDispatchSeconds`, `poolReturnSeconds`,
`mainActorReturnSeconds`, `stopToTextSeconds`, `stopToPasteSeconds`), the take's
audio duration (`audioSeconds`) and `characterCount`, whether the engine was
ready when the person stopped speaking (`engineWasReady`), and a `machineAtStop`
/ `machineAtText` pair with the `delta` between them.

`recognitionSeconds` minus `engineProcessingSeconds` is everything the recognition round trip
cost that was not recognition: transport, scheduling, and page faults.

### Privacy

The rules do not relax for diagnostics. No dictated text, no words, no audio,
no user file names are recorded — only durations, counters, and a character
count. A diagnostics build makes no network request that a release build does
not; the file is local and stays local.

## Why it cannot be released

`OPENRAMBLE_DIAGNOSTICS` is a build setting that defaults to empty, so every
entry point compiles down to nothing in an ordinary build. A diagnostics build
also stamps `OpenRambleDiagnostics` into `Info.plist`, which makes the switch
verifiable on the artifact instead of on the shell that produced it:

- `scripts/check-diagnostics-surface.sh` fails if the source turns diagnostics
  on by default or if the guard is removed, and refuses an `.app` carrying the
  marker;
- `scripts/smoke-installed-artifact.sh` refuses a marked artifact, so
  `scripts/release.sh` cannot ship one even by accident;
- `scripts/check.sh` runs the source half of the gate on every check.

## Reading the records

```bash
DIR=~/Library/Application\ Support/OpenRamble/Diagnostics

# The slowest takes first, with the stage that owned each one.
cat "$DIR"/*.jsonl | python3 -c '
import json, sys
rows = [json.loads(line) for line in sys.stdin]
rows.sort(key=lambda r: -r["stopToTextSeconds"])
for r in rows[:20]:
    print(f"{r[\"timestamp\"]}  total={r[\"stopToTextSeconds\"]:.2f}s"
          f"  freeze={r.get(\"captureFreezeSeconds\") or 0:.2f}"
          f"  prepare={r.get(\"enginePreparationSeconds\") or 0:.2f}"
          f"  recognize={r.get(\"recognitionSeconds\") or 0:.2f}"
          f"  engine={r.get(\"engineProcessingSeconds\") or 0:.2f}"
          f"  audio={r.get(\"audioSeconds\") or 0:.1f}"
          f"  ready={r[\"engineWasReady\"]}"
          f"  workerPageins={r[\"delta\"][\"workerPageins\"]}")
'
```
