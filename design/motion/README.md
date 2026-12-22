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
- One field for one recording. It starts from bare ground and ends as writing. Nothing loops, and nothing moves on a page that does not record.
- The loudness is the real one from the microphone. Never fake it, and never let the field move when no sound arrives: it is how a person sees that the microphone works.
- **Reduce Motion:** the reeds stand still. The sun shows how loud it is, and "lying down" is a change without a movement.
- The animation says nothing to a screen reader. The state beside it does, in words.
- Text never stands on the reeds without a background of its own.

## One drawing, three languages

[reeds.js](../../apps/desktop/ui/reeds.js) is the drawing. It keeps no clock and touches no page: `plant` grows a field from a seed, `step` moves it by a time and a loudness, `draw` paints it. The ports are `Reeds.kt` on Android and `Reeds.swift` on Mac and iPhone.

[golden.json](golden.json) holds what a made-up recording does to three fields: where the reeds stand, and how far some of them lean at the end of every part. Every port is tested against it, each number to within 0.0005. To change the animation, change `reeds.js`, run `node design/motion/golden.mjs`, and change both ports in the same commit.

The statistics use the same field. `plantDays` grows one reed for every day, as tall as the words of that day.
