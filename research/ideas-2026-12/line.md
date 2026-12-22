# Every voice leaves a line

A prototype for 0.67, December 2026. Nothing in the app uses it yet.

While you speak, the reeds bend in the wind of your voice. At the end they lie down as writing, and then they were gone. Now the last movement goes on: the lines of writing gather into one small line of reeds, and it stays beside the time of the dictation.

The drawing is [line.js](../../apps/desktop/ui/line.js) and [poster.js](../../apps/desktop/ui/poster.js), beside `reeds.js` and in its manner: numbers in, no clock, no page. The tests are in `apps/desktop/tests/line.test.mjs`.

## The line

One reed for each part of the recording, first to last. The louder it was, the longer, deeper and darker the reed; a pause is a row of stubs. The length grows with the square root of the time: 5 seconds are 22 reeds, a minute 77, from 100 seconds on 100.

**Where it is:** in the History list, between the time and the tools, for dictations and recordings alike. That place was empty, so no row grows. All lines begin at one edge, so the eye can go down them. The line is also the control: a touch plays from there, what was heard is dark, and the Play button of a dictation goes away. The length of a recording moves to the end of its line.

It helps most where words do not: a call of 43 minutes shows two lines of text, and a covered History shows two grey bars that mean nothing. There the line takes the place of the bars. For a short dictation with its words in sight it is a signature more than a tool.

**Where it is not:**

| Tried | Why not |
| --- | --- |
| At the end of the row | The tools come there under the pointer, and lines that end together cannot be compared. |
| Under the words | Every row grows by 34 points. |
| The page of one dictation, on phone, Windows and Linux | It looks good large, but there a tap on a word already plays from that word. Two controls for one thing. |
| An opened recording | It has its field already. |
| The Mac's list | It is a column of 248 to 390 points, so there is room for about 34 reeds. A minute and five minutes then look the same, and the list gets restless. |

**On the Mac** the line takes the place of the thin rule between the words of a dictation and its buttons. Nothing is added there, and a touch on it plays from that place.

## The page of a year

One reed for every day. A week is a word, a month is a line: a page of writing that nobody can read. As tall as the words said that day (by the square root, as on the page of numbers), as bent as they were loud. A day without words is a dot. A single month is one large line. Under it stand the number of words and the mark, and never a word of the person.

The red sun stands at the tip of the best day. It is the one exception to "red only for a live microphone", made for a picture that leaves the app: the sun is the recording light, on the day it saw the most words. If the rule should have no exception, the page also stands without it.

Thrown away: twelve rows of reeds in perspective (handsome, but no day can be found, and it could be anyone's), the whole year as one row (too dense on a phone, the days melt together), and a ring (it looks like an eye).

The way in would be one button, "Save picture", on the page of numbers, once a month has been filled.

## What it takes

| Part | Work |
| --- | --- |
| The wind of a dictation | Up to 100 bytes beside its row in History, measured once when it is saved. It goes when the row goes, and "Keep dictations: Never" writes none. This is a new thing on disk, so README's privacy section gets a sentence. |
| Older dictations | Measured from their sound when first shown. Without sound there is no line, and the row looks as it does today. |
| Recordings | Nothing new: `peaks.bin` has ten values a second. |
| The wind of a day | One more number for each day in the statistics, and in what a person's devices tell each other. It cannot be made up for the past: days before the update stand straight. |
| Mac, iPhone | `Line.swift` beside `Reeds.swift`, drawn in a `Canvas`; the numbers join `golden.json`. On the Mac it replaces the rule on the page of a dictation; on the iPhone the row is `CoveredHistoryRow` in `HomeView.swift`. The poster is saved through the system's save and share sheets. |
| Android | `Line.kt` beside `Reeds.kt`, the row in the list, and the share sheet. |
| Words | Two new ones in 26 languages: "Play from here" for a screen reader, and "Save picture". |
| Right to left | The line is mirrored, as the player's field is. |

## Not solved

- **A quiet microphone.** The scale of the app is -50 dBFS for nothing and -15 for a close voice. In 33 of 80 public clips (FLEURS) almost everything lies in the lowest quarter, and their line would be a row of stubs. The living field has the same gap. The line should be measured against how loud this person usually is, so that a quiet microphone still draws and an angry voice still stands out.
- **Short dictations look alike.** Under ten seconds there are too few reeds for a face of one's own.
- **The far end of a long recording is an average.** In an hour one reed is 36 seconds, so a touch lands near a moment, not on it.
- **Nobody has used it.** That one finds a dictation by its shape is a hope, seen on six made-up rows.

## What the pictures were made of

Public clips from FLEURS (CC BY 4.0), joined into longer recordings, some made louder and some quieter. The lines show the real loudness of the result. The year is made up from a seed. No recording or number of a real user was used.
