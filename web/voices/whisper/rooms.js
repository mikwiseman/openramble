// What a person does in the round, and how loud the two voices from the phone
// should be beside their whisper. Pure: words and numbers in, words and numbers out.

import { nameOf } from "../plan.js";

/** So many of the ten sentences are whispered in each room. The phone only has to be turned up on the way. */
export const ROOMS = { quiet: 4, softer: 3, even: 3 };

/**
 * Everything a person says, in order. The rooms always come one after the other,
 * and the ten sentences begin at another one for each person: so every sentence
 * is whispered in every room by somebody.
 */
export function stepsOf(words, language, set, turn) {
  const rooms = Object.entries(ROOMS).flatMap(([room, count]) => Array(count).fill(room));
  const texts = words.sets[set];
  return [
    { kind: "aloud", room: "quiet", text: words.aloud }, { kind: "lesson", room: "quiet", text: words.lesson },
    ...rooms.map((room, at) => ({ kind: "whisper", room, text: texts[(at + turn) % texts.length] })),
    { kind: "silent", room: rooms.at(-1), text: "" },
  ].map((step, at) => ({ ...step, at, name: nameOf(language, step.text) }));
}

/** So many dB the talkers stand under the whisper, at least and at most. */
export const UNDER = { softer: [4, 12], even: [-4, 4] };
/** So many dB softer than at the beginning, and the two have stopped: by themselves they never vary that much. */
export const GONE = 6;
/** The whole track of the page is so many dB long. */
const TRACK = 24;

/** The middle one of some numbers. */
export const middle = (values) => [...values].sort((one, two) => one - two)[Math.floor(values.length / 2)];

/**
 * Where talkers stand who are `talkers` dB loud beside a whisper of `whisper` dB:
 * `dot` is 0 for much too soft and 1 for much too loud, and `turn` says "louder",
 * "softer", or null when they are right.
 */
export function placeOf(talkers, whisper, room) {
  const [least, most] = UNDER[room];
  const under = whisper - talkers;
  const dot = Math.max(0, Math.min(1, 0.5 - (under - (least + most) / 2) / TRACK));
  return { under, dot, turn: under > most ? "louder" : under < least ? "softer" : null };
}
