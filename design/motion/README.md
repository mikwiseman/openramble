# Reeds in the wind

The recording animation, the same on every platform. Your voice is wind over a field of reeds, and the mark of Ramble is a reed.

| What happens | What you see |
| --- | --- |
| The microphone opens | The field grows out of the ground from the middle, and a red sun comes up. |
| You speak | The reeds bend, from the first to the last. The louder, the deeper. A reed that leans turns its face to the light, so a gust is a bright wave. |
| Nobody speaks | The reeds breathe. Noise that never stops, such as a fan, does not bend them. |
| Pause | The sun goes down and the field turns pale. |
| Stop | The reeds lie down, first to last, as lines of writing. The words come where the lines were. |

## Rules

- The sun is the recording light. It is up only while a microphone is open, so it is the one thing here that is red. In the small capsule there is no room for a sun, so the reeds themselves are red.
- One field for one recording. It starts from bare ground and ends as writing. Nothing loops, and on a page that does not record nothing moves by itself.
- A paused field, and lines of writing, come to rest: once the wind has left the reeds, no more pictures are drawn. While the microphone hears nothing the reeds only breathe, and about 20 pictures a second are enough.
- A window or a phone that changes its size keeps the moment: each reed goes on with the lean of the one that stood in its place.
- The loudness is the real one from the microphone. Never fake it, and never let the field move when no sound arrives: it is how a person sees that the microphone works.
- **The welcome** is the same field with nobody speaking: no sun, one light gust every eight seconds, and a pointer that moves over the reeds strokes them.
- **Reduce Motion:** the reeds stand still. The sun shows how loud it is, and "lying down" is a change without a movement.
- The animation says nothing to a screen reader. The state beside it does, in words.
- Text never stands on the reeds without a background of its own.

## The numbers

The page of numbers is the same field, seen by day: one reed for every day, as tall as the words said that day. A day without words is a short stub, and the best day carries an ear.

- The page shows four weeks, then eight, then twelve, as soon as there is something to fill them.
- The days grow once, in 1.1 seconds, the first one first. Then the field stands still. There is no sun, because no microphone is open.
- A finger or a pointer that moves along the field is a hand in the grass (`brush`): the reeds give way, and the day under it stands in full ink. Its date takes the place of the title, and its words take the place of the total. A phone gives a light tick for every day. When the hand is gone, today stands in full ink and the total is back.
- The field is a slider for the keyboard and for a screen reader, and it says the day and its words.
- **Reduce Motion:** the field is there at once, and no reed moves. The day under the hand still turns dark.
- The way in is the total itself, quiet, beside the title of History. It appears with the first dictated word.

## One drawing, three languages

[reeds.js](../../apps/desktop/ui/reeds.js) is the drawing. It keeps no clock and touches no page: `plant` grows a field from a seed, `step` moves it by a time and a loudness, `draw` paints it. The ports are `Reeds.kt` on Android and `Reeds.swift` on Mac and iPhone.

[golden.json](golden.json) holds what a made-up recording does to three fields: where the reeds stand, and how far some of them lean at the end of every part. In the field of days, a hand moves through as well. Every port is tested against it, each number to within 0.0005. To change the animation, change `reeds.js`, run `node design/motion/golden.mjs`, and change both ports in the same commit.

## The picture on GitHub

The README opens with the same field, bent by eleven seconds of a real voice. `node design/motion/hero.mjs` writes it, light and dark, as an SVG that moves by itself: it plays four times and then stands still, and with Reduce Motion it stands still from the start. Run it again after a change to `reeds.js`.
