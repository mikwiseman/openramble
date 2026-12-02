# OpenRamble for iPhone, December 2026

This pass makes the iPhone app write your words while you speak, keep the sound
behind every word, find any take by its words, and learn your own words the way
the Mac does. `PROPOSAL.md` is the one-page proposal it started from, with the
decisions that wait for Mik. Nothing here adds network use.

## What a take does now

- **Words while you speak.** At each breath, a third of a second of quiet,
  the audio heard so far is recognized and shown in light ink. Someone who
  talks on without a breath is shown their words every four seconds. A shown
  word may still change, as "Goads" became "Goats" at the next look in the
  test below.
- **A long take is written piece by piece.** Once 15 seconds wait and the
  speaker pauses for 0.7 of a second, the audio up to the middle of the pause
  is recognized for keeps, and its words turn to full ink. That is the Mac's
  own cut rule (`SpeechSegmenter`), unchanged, so a cut never falls inside
  speech. When the take stops, only the part after the last piece is left.
  The rule is `LiveTake`, a pure type; `LiveWriting` carries it out.
- **Nothing can lose a take.** The recording is written to its file as it is
  heard, and the file is whole at every second. If any piece fails, or someone
  speaks for a minute without a pause, the take is written from its file when
  it ends, as before.
- **The sound behind every word.** Every take keeps when each word was said.
  Play it, and each word turns to full ink as it is spoken. Tap a word, and the
  take plays from there. Editing the text keeps this working: shown words are
  matched to the heard ones in order (`WordTimeline`), and a page that has been
  rewritten too much simply plays without ink.
- **Search, write again, your words.** Search finds a take by any of its
  words, in any order, ignoring capitals and accents. "Write Again" recognizes
  a take's recording once more, with the words you have taught since. "Your
  words" in Settings is the Mac's dictionary, applied by the Mac's
  `TextPipeline` and handed to the engine as vocabulary, kept in the Mac's
  export format so the list moves between the two as a file.

## Measured in the Simulator

All on the M4 Pro that runs the Simulator, with real FLEURS speech replayed
through the app (`-replay`), loudness-normalized to −20 LUFS.

| Take | Words on screen while speaking | Written after Stop |
|---|---|---|
| 40 s of four sentences with 1 s pauses, 55 s recorded | first words at the first breath, each sentence kept by the next pause | 0.8 s |
| 18 s, Russian | yes | 0.3 s |
| 10 s, English | yes | 0.3 to 0.4 s |
| The 55 s take written again from its file | | 2.0 s |

An iPhone is slower than an M4 Pro, so these times are a floor, not a promise.
The first thing to measure on a real iPhone is whether looks keep up with
speech on its four efficiency cores, and what they cost in battery.

## Findings

- **The two paths can disagree.** Writing the 55-second take again from its
  file gave "Goads seem to have been first domesticated", where the pieces cut
  at the speaker's pauses gave "Goats". The file planner cuts at most every 20
  seconds; the live pieces cut where the speaker paused. Each decode sees
  different context, so a word near a seam can come out differently. Neither
  path is right every time.
- **Quiet recordings get no words until the end.** The pause rule counts a
  frame as speech when its peak reaches 0.02. A FLEURS clip recorded at about
  −60 dBFS never does, so the page stayed empty and the take was written whole
  when it stopped, which is the safe failure. A phone held to the mouth is far
  louder than that.
- **"Remove Voice Model" left a 486 MB copy behind.** A download that finished
  while the app was closed waits in Caches to be installed. Removing the model
  did not delete that copy, so the space was not freed and the model came back
  at the next launch, from disk, with no network. Fixed: removing the model
  deletes the waiting copy too.
- **Two dark-mode bugs, both from tinting with the app's ink**, which is near
  white in the dark: the Download button's label was white on white, and the
  "Copy each take" switch lost its knob. Fixed.
- `safeAreaBar` behaves like a bottom toolbar and stays under the keyboard, so
  the search field was hidden while typing. The controls use `safeAreaInset`.
- In the accessibility tree, the More menu on the main page shows a second,
  nameless button at its own place. Three ways of building it gave the same
  result, while the system toolbar menu on the take page is clean. It should
  be checked with VoiceOver on a device.

## Screens

`screens/light.jpg` and `screens/dark.jpg`: first run, the empty page, a take
being spoken, the library, a take being played, search, Settings and Your
words.
