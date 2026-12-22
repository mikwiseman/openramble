// The line a voice leaves: a small row of reeds that keeps the wind of one
// recording. Every reed stands for its own moment and leans as the living field
// leaned then, so what one sees is how it was said, and never what was said.
//
// As in reeds.js everything here is plain numbers: no clock and no page, and the
// same loudness gives the same line on every platform.

import { blade, clamp, ease, mix, MOTION, pose, random, rgba } from "./reeds.js";

export const LINE = {
  gap: 3, // points between two reeds
  short: 12, // reeds in the shortest line: less than that is no line
  long: 100, // reeds in the longest one
  lie: 1.4, // how much deeper than in the living field a reed leans: it lies down as writing
};

/**
 * How many reeds a recording of `seconds` leaves. Twice as long is not twice as
 * wide, or an hour would leave a dictation nothing: 5 seconds are 22 reeds, a
 * minute is 77, and from two minutes on the line is full. A narrow row has room
 * for only `most` of them.
 */
export function reedsIn(seconds, most = LINE.long) {
  return Math.round(clamp(10 * Math.sqrt(Math.max(0, seconds)), LINE.short, Math.min(most, LINE.long)));
}

/**
 * The wind in `count` equal parts of a recording, 0...1. `loudness` is the real
 * one, 0...1, at equal steps. As in the living field only what rises above the
 * room is wind. A loud word in a quiet part counts for more than its share.
 */
export function windOf(loudness, count) {
  if (!loudness.length) return new Array(count).fill(0);
  const quiet = Float64Array.from(loudness).sort()[Math.floor(loudness.length * 0.1)] * 0.6;
  return Array.from({ length: count }, (_, at) => {
    const from = Math.floor((at * loudness.length) / count);
    const to = Math.max(from + 1, Math.floor(((at + 1) * loudness.length) / count));
    let sum = 0;
    for (let one = from; one < to; one += 1) sum += clamp((loudness[one] - quiet) / (1 - quiet), 0, 1) ** 2;
    return Math.sqrt(sum / (to - from));
  });
}

/** The line of a recording: its `loudness`, 0...1 at equal steps, over `seconds`. */
export function plantLine({ loudness, seconds, height = 22, most = LINE.long, seed = 7 }) {
  const next = random(seed);
  const wind = windOf(loudness, reedsIn(seconds, most));
  const reeds = wind.map((gust, at) => ({
    x: (at + 0.5) * LINE.gap,
    // Silence is a stub and a voice is a reed: the louder, the longer and the deeper.
    length: height * (0.1 + 1.1 * Math.tanh(gust * gust * 1.9)) * (0.88 + 0.24 * next()),
    width: LINE.gap * 0.42 * (0.85 + 0.3 * next()),
    lean: (Math.tanh(gust * 1.35) * MOTION.lean + (next() - 0.5) * 0.08) * LINE.lie,
    ink: 0.34 + 0.62 * clamp(gust * 1.3, 0, 1),
  }));
  return { width: wind.length * LINE.gap, height, reeds };
}

/** Where a reed of the line stands: foot, belly and tip. */
function stand(line, { x, length, lean }) {
  const y = line.height * 0.92;
  const low = lean * 0.26;
  return {
    foot: [x, y],
    belly: [x + Math.sin(low) * length * 0.52, y - Math.cos(low) * length * 0.52],
    tip: [x + Math.sin(lean) * length, y - Math.cos(lean) * length],
  };
}

/**
 * Paints the line, its left end at the origin. `ink` is [red, green, blue].
 * While it plays, `played` is the part that has been heard, 0...1: that part is
 * dark and the rest is pale.
 */
export function drawLine(context, line, { ink, played = null }) {
  for (const [at, reed] of line.reeds.entries()) {
    const heard = played === null ? 1 : (at + 0.5) / line.reeds.length <= played ? 1.25 : 0.42;
    const { foot, belly, tip } = stand(line, reed);
    const path = new Path2D();
    blade(path, foot, belly, tip, reed.width, 0.45);
    context.fillStyle = rgba(ink, Math.min(1, reed.ink * heard));
    context.fill(path);
  }
}

/**
 * The end of a recording: the reeds of `field`, lying as writing, get up again
 * as its `line`, whose left end is `at` = [x, y] on the field. `amount` goes from 0,
 * lines of writing, to 1, the line. The first reed is the first moment in both.
 */
export function gather(context, field, line, at, amount, { ink }) {
  const count = line.reeds.length;
  const led = new Set();
  for (const reed of [...field.reeds].sort((one, two) => one.turn - two.turn)) {
    const own = Math.min(count - 1, Math.floor(reed.turn * count));
    // Many reeds become one: the first of them stays, the others go into it.
    const leads = !led.has(own);
    led.add(own);
    const part = ease(clamp(amount * 1.7 - reed.turn * 0.7, 0, 1));
    const from = pose(field, reed);
    const goal = line.reeds[own];
    const to = stand(line, goal);
    const [foot, belly, tip] = ["foot", "belly", "tip"].map((name) => [
      mix(from[name][0], at[0] + to[name][0], part),
      mix(from[name][1], at[1] + to[name][1], part),
    ]);
    const path = new Path2D();
    blade(path, foot, belly, tip, mix(5, goal.width, part), mix(1, 0.45, part));
    context.fillStyle = rgba(ink, leads ? mix(from.ink, goal.ink, part) : from.ink * (1 - part));
    context.fill(path);
  }
}
