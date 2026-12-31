# Ramble writes down the whisper round

This lets Ramble itself, 0.79.1 for the Mac, write the text for every take that a person sent. It fills `answers/ramble.jsonl` for `count.py` in the folder above.

**It has never run on a Mac.** Everything around the app ran on Linux, see "What ran". The words of the real app, its aiming and its lips have not been seen yet.

## The way, and why

`mac/WhisperReader.swift` is laid beside the app's own tests, as `StressLab.swift` and `SpeedLab.swift` already are. The project takes every file of that folder, so no line that ships changes. The test starts the real `AppState` with `AppEnvironment.system()`, the one that the app starts with, and presses the key in code. Everything that isn't named in `Desk.init` is what ships: the models, both ears, aiming, Voice Lock, lips, the rules for what is pasted and what waits.

Ours are only the edges: the key, a field that keeps what is pasted, and a tape that plays the three microphones and the film in their own time.

What I didn't take:

- **The finished app with a virtual microphone and camera.** Ramble takes three channels only from a MacBook's own microphones and opens only its own camera. It would need a driver and a change of the app.
- **A tool on `LocalASR` alone.** The app decides in `AppState` which ear is asked, whether the lips have a say and whether a text waits. All of that would have to be written a second time, and the second version would be counted.

### How Ramble gets to know the two samples

Through the app's own two lessons, `startVoiceLockTeaching()` and `startVoiceLockExtraMarkTeaching(.whispered)`, the ones behind the Voice page. They ask for a `LessonMicrophone`. The test bundle has a class of that name, which plays the sample. The lessons themselves run line by line as they ship, and may refuse a sample. Then the reader says how many seconds counted and reads this person without it, as `RULE.md` wants. `samples` in each line says which ones Ramble took. It never plays a sample twice.

After that it turns on "Read my lips", as the first click on Home does.

### The row "nothing taught, no camera"

`ramble-new` begins with an empty folder: no voice, no lips, no camera. "Aim the microphones at me" and "More accurate English" are on, as in the row above, so only what the person gave makes the difference. **A new Ramble has both off**, so this row isn't Ramble as it comes out of the box. `RULE.md` says the same.

## On the Mac

Apple's chip, Xcode as for a release, the screen on and unlocked. It needs a microphone that says how far it is turned up, and every MacBook's own does. No microphone and no camera is opened, but Ramble asks this before each dictation, and without an answer it would silently stop asking whether only others spoke. The reader stops there, and also if somebody changes that microphone meanwhile.

Once:

1. Install Ramble 0.79.1 in `/Applications`. The private `aim-at-me.bin` is taken out of it and compared with the sum in the source.
2. Open it, turn on "Read my lips" and wait until everything is downloaded. The reader copies the four published models. What the Mac's owner taught Ramble is not copied.
3. Build out of the commit that `RULE.md` names. With another one the round isn't read. Here with 0.79.1, and with OPENRAMBLE as the folder of the repository:

```
git -C OPENRAMBLE worktree add --detach ~/ramble-0.79.1 14ecd5ce87dd8183a007e8676bb6ab590ec2d0a9
./read.sh build ~/ramble-0.79.1
```

macOS asks once whether Terminal may use the microphone, at the first run. Say yes: the app's lesson asks for it, though nothing is opened.

A try, with somebody who is never counted:

```
python3 OPENRAMBLE/web/voices/mac/voices.py --whispers --folder ~/Try receive --try
python3 -B ../prepare.py --rehearsal ~/Try ~/Try-Count
./read.sh --try ~/Try ~/Try-Count/answers/ramble.jsonl
```

The round:

```
./read.sh ~/Ramble\ Whispers ~/Ramble\ Whisper\ Count/answers/ramble.jsonl
./read.sh ~/Ramble\ Whispers ~/Ramble\ Whisper\ Count/answers/ramble.jsonl 004 017
```

OUT lies in `answers`, beside the `takes.json` of `prepare.py`. The first line reads everybody who counts by it. The second line reads only these two people. Whoever is in the file already is not read again, so after a stop the same line goes on. A person and row is added only when all 11 takes are there.

Time: the takes play in real time, with three seconds between them. I reckon with five minutes a person for both rows, two hours for 25. Not measured.

### What it refuses

- a take or person from a try, unless `--try` is said
- a person who took the consent back, or who isn't complete, or whose takes aren't from three microphones
- a build without `aim-at-me.bin`, or with another one
- a build from another commit than `RULE.md` names. Only `--try` doesn't ask for that
- a film that doesn't give every picture that the recorder counted. Each film is decoded once before its take plays, because a film that ends early looks like a face that left. If it breaks off while it plays, that stops the person too
- to run with the network open: `sandbox-exec` shuts it, and the test tries to connect and stops if it can

On the screen and in the log stand person, row, number of the take and how it went. Words stand only in OUT, which only you can read.

## What a line holds

| Field | |
|---|---|
| `person`, `take`, `at`, `kind`, `room` | as the recorder wrote them. `room` is the room that was asked for, not the measured one. |
| `row` | `ramble` or `ramble-new` |
| `text` | what stands in the field without a click |
| `waited`, `why` | what waited for a click, and the app's reason |
| `samples` | which of the two samples Ramble took |
| `aimed` | the small network aimed the three microphones |
| `lips` | nothing if the camera stayed shut. Else `used`, `outcome` in the app's words, `face` in percent, `pictures` a second |
| `notices` | what the app told the person, such as `nothingRecognized` |
| `seconds` | from the end of the sound to the words |
| `version`, `build`, `commit`, `models` | the last one is the SHA-256 of each model file |

## Where it differs from live

- **Three microphones from the first take on.** Live, Ramble has them only from the second take within five minutes.
- **The camera opens after 0.6 seconds, always.** Live it varies. The number comes from older notes and was not measured for this. This shows it on a MacBook that is in use: `log show --last 1d --predicate 'subsystem == "is.waiwai.dictation" AND category == "engine"' | grep -o 'opened=[0-9.]*s'`. The place for it is `untilTheCameraSees`.
- **The pictures went through a film** (H.264) before Ramble sees them.
- **The lesson hears the first of the three microphones, made louder**, as the app does while three are open. Live a lesson can also hear the usual single one.
- **Ramble learns from take to take**, as live: the whispers before may help the next one. The takes run in the order in which they were recorded, and each person and row begins with a fresh Ramble. A sentence that was asked for twice is there only once.
- **The speed is that of the Mac that reads**, not the person's.
- **It is built from the same source, not the notarised program itself.**
- English keyboard, and TextEdit as the app that gets the words.

### Reading twice gives slightly different words

Ramble reads ahead in every pause. If nothing is said after it, that reading stands, and it never hears the quiet at the end. Whether it was ready when the key came up depends on how fast the Mac was in that moment. So live, and here. On the bench five readings of the same ten sentences differed by up to 5 of 153 words. That is another reason to read once and never again because a text looks bad. Let nothing else run on the Mac meanwhile.

## What ran

On Linux, 30 December 2026, in a private copy of 0.79.1 with Swift 6.4.4 and the published models.

| What | What came out |
|---|---|
| Person 001, samples of 24 and 30 seconds, both rows | Both lessons took the samples. 22 lines, all aimed. The texts are nearly the sentences that were read. The silent take has an empty text and `nothingRecognized` |
| Person 002, samples of only 15 and 12 seconds | The one read aloud was taken, the whispered one wasn't: 10.6 of 12.0 seconds counted. Since then the recorder's texts last half a minute, and 20 seconds are the least |
| The film as a camera | About 30 pictures a second, the first 0.62 seconds after the key. It showed test bars, no face |
| The same takes read again, five times in all | Up to 5 of 153 words differ between two readings, see "Reading twice" |
| A person from a try, without `--try` | refused |
| No `aim-at-me.bin` | refused: "aim-at-me.bin isn't in this build." |
| 31 December: a film of which a part is gone, and one with damaged pictures | Both refused before the take: "gives 209 of 259 pictures" and "gives 68 of 209 pictures". Nothing of the person was kept |
| 31 December: a build from another commit than the one in `takes.json` | refused, and both commits are named |
| 31 December: person 002 again, after these three were built in | 22 lines, all aimed, each film whole |
| Started without `read.sh`, network open | refused: "The network is open. Start this with read.sh." |
| A person and row that OUT has already | skipped |
| Person 001 again, a day later | 22 lines, all aimed, 6 of 306 words differ from the reading before |

The bench has the real engine, the real capture of sound and pictures, and the app's two lessons, taken word for word from the source. Its `AppState` is a stand-in without the second ear, Voice Lock, lips and face finder, and its `aim-at-me.bin` is made up. **So the texts of the bench say nothing about Ramble's quality.** The speech is one LibriSpeech reader whose pitch was replaced by noise. None of the 40 sentences was used.

The bench itself, 7 GB with its toolchain and models, isn't kept here.

## Only a Mac can show this

Do it with one try, in this order.

| What | Command | Good is |
|---|---|---|
| It compiles against the real app | `./read.sh build ~/ramble-0.79.1` | `Built Ramble 0.79.1 from 14ecd5c...` |
| `AppState` starts inside the test, both samples are taken, the network is shut | `./read.sh --try ~/Try ~/try.jsonl 001` | 22 lines beginning with `READ`, no error |
| The real aiming | the same | `aimed=true` everywhere |
| Every film gives as many pictures as the recorder counted | the same | no line with `pictures.` at its end |
| Vision finds the face, and the lips are read | `grep -o '"lips":{[^}]*}' ~/try.jsonl` | `face` near 100, `pictures` near 30, `outcome` `had-a-say` or `asked-no-say` |
| Metal | `grep -o '"seconds":[0-9.]*' ~/try.jsonl` | about as fast as the app on this Mac |
| How much two readings differ | the same with another OUT, `~/try2.jsonl`, then compare `text` | a word or two |
| It writes what the app writes | the person of the try says the same sentences to Ramble live | about the same mistakes |

## Open

**Look at `notices` before counting.** A take where Ramble itself told of a fault, such as `notWrittenDown`, has an empty text and counts as missed. That is right: a person would have got nothing either.
