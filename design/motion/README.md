# Reeds in the wind

The recording animation, the same on every platform. Your voice is wind over a field of reeds, and the mark of Ramble is a reed.

**Where it stands.** In one place: the dictation window, while Ramble listens, and as the same small sign on a page that listens by itself. It is not at the foot of pages, not in progress and not behind numbers, because there it would say nothing. The rule is in [the book](../system/book/README.md). The Mac follows it; the other platforms still show larger fields and follow when each is next worked on. What is said below about a sun, a stage, the welcome and the field of days is for them and for the game.

| What happens | What you see |
| --- | --- |
| The microphone opens | The field grows out of the ground from the middle, and a red sun comes up. |
| You speak | The reeds bend, from the first to the last. The louder, the deeper. A reed that leans turns its face to the light, so a gust is a bright wave. |
| Nobody speaks | The reeds breathe. Noise that never stops, such as a fan, does not bend them. |
| Pause | The sun goes down and the field turns pale. |
| Stop | The reeds lie down, first to last, as lines of writing. The words come where the lines were. (On the Mac three plain dots stand there instead.) The lines are quiet, a tenth of the ink, beside a word that says what happens. In the small and the tiny window no word does, so there they have half of it. |

## Rules

- The sun is the recording light. It is up only while a microphone is open, so it is the one thing here that is red. In the small capsule there is no room for a sun, so the reeds themselves are red. In the tiny one the same field is seen from further away (`zoom`): reeds as wide as elsewhere would be six.
- One field for one recording. It starts from bare ground and ends as writing. Nothing loops, and on a page that does not record nothing moves by itself.
- A paused field, and lines of writing, come to rest: once the wind has left the reeds, no more pictures are drawn. While the microphone hears nothing the reeds only breathe, and about 20 pictures a second are enough.
- A window or a phone that changes its size keeps the moment: each reed goes on with the lean of the one that stood in its place.
- The loudness is the real one from the microphone. Never fake it, and never let the field move when no sound arrives: it is how a person sees that the microphone works.
- **The welcome** is the same field with nobody speaking: no sun, one light gust every eight seconds, and a pointer that moves over the reeds strokes them.
- **Reduce Motion:** the reeds stand still. The sun shows how loud it is, and "lying down" is a change without a movement.
- The animation says nothing to a screen reader. The state beside it does, in words.
- Text never stands on the reeds without a background of its own.

## The numbers

On the Mac the numbers are plain bars that stand still, and Home has only the total. On the other platforms the page of numbers is still the same field, seen by day: one reed for every day, as tall as the words said that day. A day without words is a short stub, and the best day carries an ear.

- The page shows four weeks, then eight, then twelve, as soon as there is something to fill them.
- The days grow once, in 1.1 seconds, the first one first. Then the field stands still. There is no sun, because no microphone is open.
- On Home of the window (Windows, Linux) the days also bend, as in the picture of the year: the longer the person spoke in one breath, the deeper (`YearDay.winds`). They rest there, and the last ones reach no further than the sheet. On the phones the days stand; without `winds` the field is the same everywhere.
- A finger or a pointer that moves along the field is a hand in the grass (`brush`): the reeds give way, and the day under it stands in full ink. Its date takes the place of the title, and its words take the place of the total. A phone gives a light tick for every day. When the hand is gone, today stands in full ink and the total is back.
- The field is a slider for the keyboard and for a screen reader, and it says the day and its words.
- **Reduce Motion:** the field is there at once, and no reed moves. The day under the hand still turns dark.
- On a phone the way in is the total itself, quiet, beside the title of History. It appears with the first dictated word. In the window of Windows and Linux the field stands on Home.

## The line

Every dictation leaves a line in the list of what was said: a small row of reeds beside its time. (A recording has its reeds when it is opened.) Each reed is one moment, first to last. The louder it was, the taller, the darker and the deeper bent; a pause is a row of stubs. It shows how something was said, and never what was said.

- **Nothing new is kept.** The line is measured from the sound of the dictation when its row comes onto the screen, away from the thread that draws, and stays in memory only. Without sound there is no line, and the row looks as it did.
- The loud part of a dictation is its own measure, so a quiet microphone leaves as clear a line as a close one. A noise that never changes leaves none.
- Longer is wider, but not in step: five seconds are 36 reeds, ten are 51, and from 39 seconds on the line is full with 100. A narrow row draws the same line with fewer reeds.
- All lines of a list begin at one edge, so the eye can go down them.
- **In a list** it is a signature. Beside the words of a dictation it is where the sound is: a press or a drag plays from there. On a phone it fills its row, so a short dictation gets more reeds there, and the flags stand on it as marks.
- While it plays, what was heard is dark and the rest is pale, and a gust goes through the reeds at the place that is heard. The Play button stays: it says what the line can do.
- The line of a dictation that was just made grows in 0.7 seconds, the first reed first. No other line moves by itself.
- **Reduce Motion:** the line is there at once and no reed moves. What was heard still turns dark.
- For a language that is written from the right it is mirrored.
- It says nothing to a screen reader: the time, the length and the Play button do.

## The page of a year

The page of numbers ends in a picture of up to twelve months: one reed for every day, a week is a word and a month is a line. It is a page of writing that nobody can read.

- The more words a day has, the taller its reed (by the square root, as in the field of days). The more words the person said in one breath, the deeper it bends: the words of a day by its dictations, against the middle one of all days (`words / takes`). A day without words is a dot.
- It begins with the first of a month: eleven months ago, or, if that came later, in the month of the first dictation. It ends today, so it is a page that is still being written. The past is all there from the first day on, because words and dictations of each day were always counted.
- The red sun stands at the tip of the best day. It is the recording light, on the day it heard the most words, and the only red thing here that is not a live microphone. Its red is that of the dot in the mark, on light and on dark paper.
- Under it stand how many words that is, which months, the address and the mark. Nothing the person said is on it.
- The picture is 1080 by 1350 points, saved at twice that, in the colours the app has at that moment. For a language that is written from the right the writing is mirrored, and its caption changes sides.
- The days grow once, in 1.6 seconds, the first one first. With Reduce Motion the page is there at once.
- **Phones:** it is the end of the page of numbers, and Share gives it away. **Windows, Linux:** a small one stands beside the numbers; a press opens it large, with Save picture. **Mac:** it is the last tab of the numbers.

## One drawing, three languages

[reeds.js](../../apps/desktop/ui/reeds.js) is the drawing. It keeps no clock and touches no page: `plant` grows a field from a seed, `step` moves it by a time and a loudness, `draw` paints it. [line.js](../../apps/desktop/ui/line.js) and [poster.js](../../apps/desktop/ui/poster.js) are the line and the page of a year, made the same way. The ports are `Reeds.kt`, `Line.kt` and `Poster.kt` on Android and `Reeds.swift`, `Line.swift` and `Poster.swift` on Mac and iPhone.

[golden.json](golden.json) holds what a made-up recording does to three fields: where the reeds stand, and how far some of them lean at the end of every part. In the field of days, a hand moves through as well. Under `line` it holds a made-up sound, its wind, and where every reed of its line stands: in a wide row, in a narrow one, and while it grows and plays. Under `year` it holds a made-up autumn and its page. Every port is tested against it, each number to within 0.0005 (0.005 for the page, which is large). To change the animation, change the drawing in JavaScript, run `node design/motion/golden.mjs`, and change both ports in the same commit.

## The picture on GitHub

The README opens with the same field, bent by eleven seconds of a real voice. `node design/motion/hero.mjs` writes it, light and dark, as an SVG that moves by itself: it plays four times and then stands still, and with Reduce Motion it stands still from the start. Run it again after a change to `reeds.js`.
