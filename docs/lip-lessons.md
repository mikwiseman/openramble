# Lessons for the lip reader

Ramble's lip reader knows many faces and not yours. A lesson teaches it one mouth: yours, from your own dictations, on your own Mac.
This page says what a lesson takes, what comes out, and how the app can give one: at a sitting, sixteen lines read
aloud, which it offers to nobody yet (below).

What it brought to ten people who had chosen nothing, and everything that didn't help: [research/lip-lessons-2026-12](../research/lip-lessons-2026-12/README.md).

## What a lesson takes

The eyes of the reader turn each picture of your face and your lips into 768 numbers. A lesson needs only those, never the picture.
Beside them stand the moments at which each word was said, and not the word. The words are in your History, under the same name.

`EyeNumbers` in `Packages/VoiceLessons` is this file: 2.3 MB a minute. No picture can be made of it. It is a face at work all the same, so it
is kept like the voice: for its owner alone, outside of backups, gone with one press.

A dictation may teach only if it is **surely the owner's**: a mouth Ramble knows (`KnownMouth`) and a voice that Voice Lock let in. Otherwise
the reader learns the neighbour. That isn't only a waste: five minutes of somebody else made the reader worse for its owner. The helper can't know
who spoke, so the app leaves out every dictation that waited for a click, came from a recording or a file, or is no longer in History.

`LipLessonChooser` cuts a dictation at its pauses into sentences of 2 to 12 seconds and leaves out what can't teach: numbers, signs, letters
that aren't English, speech that is far too fast or slow, a text that was corrected later. The newest dictations come first, up to 15 minutes.
Under 2 minutes there is no lesson.

## What comes out

A part of 19 MB that the reader wears: a scale and a shift for every norm, and a narrow pair of layers beside every matrix of its Conformer. The
reader itself never changes. The engine puts a part on and takes it off between two dictations (`ore_lips_wear`), and the text is the same as
before once it is off. A part belongs to one reader (`ore_lips_model_mark`), and every other refuses it.

## The exam

One sentence in five teaches nothing and only tests. Which one follows from the dictation's name, so no sentence ever changes sides. The app's own
engine reads them with today's reader, with the part in use and with the new one. The new one stays only if the words that were said got likelier
than with both others, and if that comes from the lips. If not, it is deleted and nothing has changed.

**Lips and not words.** A lesson also learns which words somebody likes and how long their sentences are. In a photo that never moves the words get
likelier too. So the same sentences are read once more while the reader looks at the lips of the sentences after them, just as many pictures. A
part stays only if the right lips make the words clearly likelier than other lips do (0.5 a piece; a photo has 0, people who can be read about 3)
and if the lesson brought more certainty with the right lips than with the others. One real person, 2.5 minutes: 64.7 to 67.2 of 100 with the right
lips, 3.3 to 3.4 with other ones.

The exam knows better and worse, not how much. It is no promise of fewer wrong words. Among the ten people it kept lessons that made one of them
0.4 wrong words of 100 worse, and none worse than that.

## How the app asks for one

`ramble-lessons --lips` reads a `LipLessonJob` from its standard input and answers with a `LipLessonMessage` a line, like a lesson of the voice.
It has no network, and it writes nowhere but in the folder it was given.

1. While lips are read and the person has said yes, take `ore_lips_rows` after a film was encoded and before the next begins. Give each word of
   the ear's text the pictures in which it was said: 25 a second, counted from the first picture, with the camera's delay taken off.
2. Once it is clear that the dictation is the owner's, write `EyeNumbers.data` with `PersonalFilePrivacy.writeOutOfBackup`. Never before.
3. Keep the newest 30 minutes or so, because about half of them can teach, and delete a file when its dictation is deleted.
4. When the Mac is idle and on power, as for the voice, start the helper with these files, the ear's text of each and the folder
   `Models/PersonalLips`.

Nothing else is needed to read with it. `OreLipsReader` looks there before every dictation (`PersonalLips`): a part that `lips.json`
names is worn from the next dictation on, and as soon as it is gone Ramble reads as everybody does. A part that is broken or belongs to another
reader is refused.

The helper keeps one part, the one that `lips.json` names, and deletes older ones. A part is never written over: an engine may have it open, and a
file that changes under it changes what it reads or ends the app. A new part gets a folder of its own, by renaming.

A dictation that is deleted while a lesson runs stops that lesson from keeping anything (`dictation-gone`); the next one goes without it.

## The first lesson, at one sitting

The page "Teach it my lips" (`AroundScene.teachLips`, `LipLesson`) shows a line, the person holds the dictation key and reads it aloud, and the next
one comes. Sixteen lines make a lesson, about two and a half minutes. Then the helper learns for a minute or two, with the page open or not.

- Aloud, because only then Ramble can hear that these words were said, and in whose voice. A line counts only if nearly its words were heard
  (`LipSitting`), Voice Lock could compare the voice and it was the owner's, and the mouth was in the picture for nine tenths of the line
  (`LipLessonFilm`). Otherwise it comes once more, and then another line takes its place.
- Every line is an ordinary dictation that is only tried: the camera is on while the key is held, and nothing goes to History. The reader's eyes
  see the film once more (`LipLessonCamera`, `OreLipEyes`), and only their numbers are written (`LipLessonDesk`, `Models/PersonalLips/reading`).
  They go when the lesson ends, when the page is left, and at the next start.
- Every fourth line that counts teaches nothing and only tests. The next lesson has other lines, because a part that has learned the lines of an
  exam would win it.
- `defaults write is.waiwai.dictation teachesLips -bool true` shows the button beside "Try it" for the lips. Nobody else has it. The
  helper's exam refuses a lesson with the wrong lips, but it can't see that somebody else read everything. So the voice decides which lines teach.

## From everyday dictations

No version does this yet (`AppState.learnsLipsFromDictations`): nobody is asked, and nothing is kept. It waits until people's own
dictations have shown that it helps. README and docs/privacy.md get their paragraphs back with it.

`EverydayLipsFilmTests` goes the whole way with the real app and a film (`scripts/learn-my-lips-film.sh`). On 31 December 2026 it ran on two Macs, on one
with drawn pictures and on one with a real face. Everything that has to be refused was refused: another face, no face, one's own face at another
sentence, another voice. The numbers stayed and went as they should. But the first lesson, from the few minutes that it begins with, passed its
exam and read new sentences no better, so that run is red. One person can't say what a lesson is worth; ten people did (the table in the research above). It says that
a pass of the exam after so few minutes is no gain yet.

There is no switch for it. The question before **Read my lips** says that Ramble learns how the lips move, and whoever turned them on without it is
asked once on Home (`AppState.lipsMayLearn`). A no stays a no, and **Learn my lips** in Settings asks again. Without a yes nothing is kept.
`EverydayLips` does the rest:

1. A dictation teaches only if it went in for its voice, Voice Lock could compare that voice, it was written for the ears' own words
   (`FinishedTake.mayTeachLips`) and the mouth was in the picture for nine tenths of it (`LipLessonFilm`).
2. The voice doesn't say whose face it was. So the reader looks once more, with the film and with nothing to see, and only where the film makes
   the heard words clearly likelier the numbers stay (`LipWitness`).
3. They lie in `Models/PersonalLips/dictations` (`LipLessonShelf`), the newest 30 minutes, and go with their dictation.
4. A lesson comes with 3 minutes, and again with 3 new ones, once a day at most: Mac on power, nobody at it for ten minutes, half a gigabyte free
   (`LipLessonNight`). It stands still while somebody dictates and ends when the power goes.
5. **Delete what it learned…**, behind the three dots beside **Read my lips**, and **Delete all** end it and take the numbers, what was learned and the yes. **Delete my voice** leaves them, as it
   leaves what was learned of the voice, but nothing new is learned before Ramble knows the mouth again.

## What isn't known yet

- With the ear beside it a taught reader brought nothing for words spoken aloud and did no harm. For whispers nobody has counted it. Its use is
  lips without a sound.
- The lesson at one sitting starts at once (0.9 GB), also where the Mac is short of memory. A voice lesson stands still meanwhile, but keeps its
  4 GB.
- `ORMINE` in the engine and `LipSums` belong to another reader, the one behind today's **Learn my lips** row. Both can't stand under the same name.
