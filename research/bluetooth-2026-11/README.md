# Bluetooth microphones: what OpenRamble does today and how to measure it

Written on 30 November 2026 from the code at 0.44.0. I had no AirPods and no
other Bluetooth microphone, so every statement about Bluetooth below comes
from reading the code. The only numbers are the ones in the next section.

## What is measured so far

The journal on the owner's Mac held 190 completed takes from 24 to 30
November 2026, made with 0.42.1 and 0.43.0. The builds that wrote them did not
record the kind of microphone yet. The Mac's default input on 30 November was
the built-in microphone, so most of the 190 takes are probably built-in takes.

| Microphone | Rate, Hz | Takes | Start p50 / p95 / max, ms | Lost p50 / p95 / max, ms | Takes that lost audio |
|---|---:|---:|---:|---:|---:|
| not recorded | n/a | 190 | 78 / 181 / 596 | 0 / 23 / 211 | 37 |

During the same week no take ended because the microphone was lost, and none
ended because the microphone did not start in time.

The repository holds one earlier observation of AirPods. On 27 October 2026
the stress lab ran while AirPods were the default input, and
[its README](../stress-lab-2026-10/README.md) says that the hands-free profile
took about 3.2 s to start and that every take lost its first words.

## How to produce the numbers

Every completed take now writes two more fields to the journal,
`microphoneKind` and `microphoneSampleRate`. `microphones.py` reads the
journal and prints one row per kind of microphone.

```bash
python3 -I research/bluetooth-2026-11/microphones.py
```

The owner's part takes about five minutes and needs a build that writes the
two fields:

1. Connect the AirPods and make them the Mac's input in System Settings,
   Sound, Input. Leave OpenRamble's Microphone setting on "System default".
2. Play music in the AirPods.
3. Dictate ten takes of the same sentence, such as "one two three four five
   six seven eight nine ten". Start speaking at the moment you press the key.
   Wait ten seconds between takes so that the music comes back.
4. Dictate two more takes of one or two words, and release the key within a
   second.
5. Run the script, and keep its output.
6. Write down what the script cannot see. For each take, note which first
   words are missing from the text. Note whether the music dropped to call
   quality and how many seconds it needed to come back.

The script's "Start" column is `microphoneStartupMilliseconds`, which ends at
the first frame that the device delivers. A headset may deliver silence for a
while after its first frame, so the missing first words in step 6 are the
better measure of what a person loses. The "Lost" column counts audio that the device
produced and the capture did not receive. It does not count words spoken
before the device started.

## What the app does today with a Bluetooth headset as the default input

**Which microphone.** With the Microphone setting on "System default", a take
records from the Mac's default input, which is the headset's own microphone.
The app does not switch to the built-in microphone. `CaptureInputs.open` in
[CaptureInput.swift](../../Packages/DictationCore/Sources/DictationAudio/CaptureInput.swift)
tries a Core Audio I/O proc first, and `HALCaptureInput` refuses any device
whose transport is Bluetooth, because nobody has measured a headset on that
path. The take then uses `EngineCaptureInput`, which is an `AVAudioEngine`
input node. On the built-in microphone the engine needed about 135 ms before
the device started, and the I/O proc needed about 48 ms.

**Which sample rate.** The take records at the rate that the headset's input
reports before the engine starts, and an `AVAudioConverter` turns it into
16 kHz mono from the first channel. A headset records in its call profile, so
I expect 16,000 or 24,000 Hz from AirPods. I have not seen the value on this
Mac, and the new journal field records it.

**Music in the headphones.** The app does nothing about playback. It does not
pause or lower other sound, and it shows no warning. macOS moves a Bluetooth
headset from its music profile to its call profile while an app records from
its microphone, and the call profile plays everything in call quality.
OpenRamble opens the microphone at key-down and stops it at key-up, so the
music drops for every take and comes back some time after the take. The app
never keeps the microphone open between takes.

**A slow start.** While the microphone starts, the panel shows its starting
mark, and after a moment the words "Turning on the microphone…". Words spoken
before the engine has started are not recorded. The controller ends a take
whose microphone has not started 5 s after key-down, with the notice "Starting
the microphone took too long. Dictation was stopped." A take that is released
before the headset has started records nothing. The person gets the same
notice at once when the key was held for 1.5 s or longer. After a shorter
press the person gets the notice when the microphone is still not open 0.5 s
after the release, and otherwise the take is dropped without a word.

**A device that changes during a take.** The outcome depends on the path.

- On the engine path, which every Bluetooth take uses, the app listens for
  `AVAudioEngineConfigurationChange` on its own engine. The engine posts it
  when the input or the output hardware changes its rate or its channel
  count, e.g., when the headset is taken out or moves to a phone. The take
  then ends with "The microphone or audio device was disconnected. Dictation
  stopped." and the journal gets an `audioConfigurationChanged` line. The
  audio recorded so far is kept for recovery when it is at least 0.35 s long.
  Nothing is transcribed or pasted on its own.
- The same notification can arrive at the start of a take, while the headset
  changes profile. The take then ends before it has recorded anything. I do
  not know how often it happens.
- On the I/O proc path, which the built-in microphone and USB microphones
  use, a take stays on the device that it opened. When AirPods connect in the
  middle of a take and macOS makes them the input, the take continues on the
  first microphone, and the next take opens the new default. The take ends in
  the way described above only when its own device disappears or changes its
  rate or its channel count.

**The Microphone setting is read once, at launch.** `AppState.setUp()` reads
the setting once and builds the one `MicrophoneCapture` with the numeric id of
the device. The recorder reads the setting again for every recording, and
dictation does not. The consequences below come from the code, and I have not
reproduced them on a device.

- A change of the Microphone setting does not change the microphone that
  dictation uses until the app is relaunched. A person who chooses the
  built-in microphone to keep the AirPods on music gets no effect at first.
- When the chosen microphone was not connected at launch, dictation follows
  the system default for the whole session, also after the chosen microphone
  connects.
- When the chosen microphone was connected at launch and then disconnects,
  every take fails, although Settings says "Dictation is using the system
  default." After the microphone reconnects, takes work again only when Core
  Audio gives the device the same numeric id.

## Compared with Handy and FluidVoice

| Subject | The other apps | OpenRamble today | Verdict |
|---|---|---|---|
| Start on the built-in microphone | Handy's maintainer reports about 80 ms on their own Mac for the microphone stream to open ([issue 1283](https://github.com/cjpais/Handy/issues/1283), 2 July 2026) | 78 ms at the median and 181 ms at the 95th percentile over 190 takes, from the accepted start to the first 16 kHz frame | The same level. The two numbers do not measure exactly the same span |
| Start on a Bluetooth microphone | In the same issue Handy's maintainer advises against Bluetooth unless the microphone stays open all the time. Wispr Flow recommends the built-in microphone, according to `research/voice-2026-11/notes/next-build.md` on the branch `claude/voice-2026-11` | About 3.2 s, seen once. Bluetooth takes use the slower engine path | Probably not better, and not measured |
| A take shorter than the headset's start | Not documented | The take records nothing and usually ends with a notice | Worse than an app that keeps the microphone open |
| A route change at the start of a take | FluidVoice 1.6.9 keeps recording through brief AirPods route and format changes. Its code allows a new start on the same Bluetooth device for 5 s | The take ends | Worse |
| A microphone that changes in the middle of a take | Handy discards the audio ([issue 2449](https://github.com/cjpais/Handy/issues/2449)) | The audio so far is kept for recovery. A take on the built-in microphone continues when only the default input changes | Better than Handy, worse than FluidVoice |
| Warning about headphone sound quality | FluidVoice 1.6.6 warns in Settings when the chosen input is Bluetooth | No warning | Worse |
| Music after the take | Handy's answer to the slow start is a microphone that is always on, which keeps the headset in call quality | The microphone closes at key-up | Better |
| A chosen microphone that reconnects | FluidVoice follows the device by its UID, and its code checks whether the UID has a new device id | The device id is fixed at launch | Worse |
| Measurement | Handy logs the time to open the stream | Start time and lost audio on every take, and now the kind of microphone and its rate | Better |

## Proposed fixes, smallest first

None of these is built here.

1. **Read the Microphone setting at every key-down.** Resolve the stored UID
   to a device when a take starts, and not once at launch. The change removes
   all three faults in the section about the setting. `MicrophoneCapture`
   would take a closure where it takes a value today.
2. **Say it in Settings.** When the microphone that a take would use is
   Bluetooth, show one line under the picker. The line says that a Bluetooth
   microphone starts slowly and that the headphones play in call quality
   during dictation. It also says that the built-in microphone avoids both.
   `MicrophoneKind` gives the condition.
3. **Name the cause in the notice.** When a take ends because a Bluetooth
   microphone had not started, say that the headset was still starting and
   name the built-in microphone as the way out.
4. **Start again once.** When the engine reports a configuration change
   before the first frame of a Bluetooth take, open the microphone again
   inside the same take. The 5 s deadline still bounds the wait.
5. **Keep recording through a change in the middle of a take.** When the
   microphone is lost, open the default input again within about 2 s and
   continue the same take. Count the gap as lost audio, and end the take as
   today when the second start fails. I would build this fix only after the
   journal shows how often `audioConfigurationChanged` happens.
6. **Decide the default from the numbers.** If AirPods need more than a few
   hundred milliseconds to start, record from the built-in microphone when the
   default input is a Bluetooth headset and the Mac has a usable built-in
   microphone. People who want the headset choose it in Settings. One change
   would remove the wait, the lost first words and the drop in music quality.
   The cost is a microphone that is farther from the mouth and that is absent
   when the lid is closed, so the owner should decide.
7. **Record two more facts in the journal.** Write the kind of microphone on
   `audioConfigurationChanged` and on a start that timed out, because those
   takes have no `dictationCompleted` line. Record how long the audio stayed
   at exact zero at the start of a take, which is the headset's dead time and
   does not depend on when the person began to speak.
8. **Try the I/O proc on Bluetooth.** The recorder already reads Bluetooth
   headsets with an I/O proc, and its comment says that the engine tap
   delivers zeros while a headset is in its call profile. Dictation sends
   Bluetooth to the engine only because the I/O proc was not measured there.
   With AirPods at hand, measure both paths.
9. **Write the README paragraph** about Bluetooth microphones once the
   numbers exist.

## A follow-up about the stress lab

The stress lab pins the built-in microphone by setting `inputDeviceUID` after
it has built the app state. By the reading in the section about the setting,
the lab's capture was already built with the system default at that point, so
the pin may have no effect. I did not run the lab to check.
