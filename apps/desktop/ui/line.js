// The line a voice leaves: a small row of reeds for one recording. Every reed
// is its own moment, as tall as the voice was loud then, so what one sees is how
// it was said, and never what was said.
//
// As in reeds.js everything here is plain numbers: no clock and no page, and the
// same wind gives the same line on every platform.

import { blade, clamp, ease, random, rgba } from "./reeds.js";

export const LINE = {
  gap: 3, // points between two reeds
  height: 22, // points, and no reed is taller
  short: 12, // reeds in the shortest line: with fewer it is no line
  long: 100, // reeds in the longest one, from 39 seconds on
};

/**
 * How many reeds a recording of `seconds` leaves: 36 for five seconds, 51 for
 * ten. Twice as long is not twice as wide, or an hour would leave a dictation
 * nothing.
 */
export const reedsIn = (seconds) => Math.floor(clamp(16 * Math.sqrt(Math.max(0, seconds)), LINE.short, LINE.long) + 0.5);

/** The value that `share` of all `values` lie below. */
function below(values, share) {
  const sorted = Float64Array.from(values).sort();
  return sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * share))];
}

/** `wind` in `count` parts, where a row has no room for all of it. */
function fewer(wind, count) {
  if (wind.length <= count) return wind;
  return Array.from({ length: count }, (_, at) => {
    const from = Math.floor((at * wind.length) / count);
    const to = Math.floor(((at + 1) * wind.length) / count);
    let power = 0;
    for (let one = from; one < to; one += 1) power += 10 ** (-wind[one] / 20);
    return -20 * Math.log10(power / (to - from));
  });
}

/**
 * How far each moment stands out of its recording, 0 to a little over 1. The
 * loud part of a recording is its own measure, so a quiet microphone leaves as
 * clear a line as a close one. A sound that never changes, such as a fan, does
 * not stand out of itself: it leaves none.
 */
export function gusts(wind) {
  const loudness = wind.map((one) => 10 ** (-one / 40));
  const loud = below(loudness, 0.95);
  const quiet = below(loudness, 0.1);
  const changes = Math.min(1, 2 * (1 - quiet / loud));
  return loudness.map((one) => changes * clamp((one - quiet * 0.8) / (loud - quiet * 0.8), 0, 1.15) ** 0.6);
}

/**
 * The line of a recording. `wind` is its loudness in equal parts, first to last,
 * in half decibels below the loudest a file can hold: 0 is that, 255 is silence.
 * A row with less `room` than the line is long gets one of fewer reeds.
 */
export function plantLine({ wind, room = Infinity, height = LINE.height, seed = 7 }) {
  const next = random(seed);
  const parts = fewer(wind, Math.max(LINE.short, Math.floor(room / LINE.gap)));
  const reeds = gusts(parts).map((gust, at) => ({
    x: (at + 0.5) * LINE.gap,
    // Silence is a stub and a voice is a reed: the louder, the taller, the darker and the deeper.
    length: height * (0.1 + 0.9 * gust) * (0.92 + 0.16 * next()),
    width: 1.5 * (0.7 + 0.5 * gust) * (0.9 + 0.2 * next()),
    lean: 0.12 + 0.55 * gust + (next() - 0.5) * 0.1,
    ink: Math.min(1, 0.35 + 0.65 * gust),
  }));
  return { width: reeds.length * LINE.gap, height, reeds };
}

/**
 * Where reed `at` stands: foot, belly and tip. While the line plays, `played` of
 * it has been heard, 0...1, and a gust goes through the reeds at that place. The
 * line of a new recording grows, `grown` 0...1, from its first reed to its last.
 */
export function stand(line, at, { played = null, grown = 1 } = {}) {
  const { x, length, lean } = line.reeds[at];
  const turn = (at + 0.5) / line.reeds.length;
  const long = length * ease(clamp((grown * 1.25 - turn) * 5, 0, 1));
  const away = played === null ? Infinity : ((turn - played) * line.reeds.length) / 1.8;
  const high = lean + 0.34 * Math.exp(-away * away);
  const low = high * 0.3;
  const y = line.height - 1;
  return {
    foot: [x, y],
    belly: [x + Math.sin(low) * long * 0.52, y - Math.cos(low) * long * 0.52],
    tip: [x + Math.sin(high) * long, y - Math.cos(high) * long],
  };
}

/**
 * Paints the line, its left end at the origin. `ink` is [red, green, blue]. What
 * has been heard is dark and the rest is pale. With `isStill`, for Reduce
 * Motion, no reed moves.
 */
export function drawLine(context, line, { ink, played = null, grown = 1, isStill = false }) {
  for (const [at, reed] of line.reeds.entries()) {
    const { foot, belly, tip } = stand(line, at, isStill ? {} : { played, grown });
    if (tip[1] === foot[1]) continue; // not out of the ground yet
    const path = new Path2D();
    blade(path, foot, belly, tip, reed.width, 0.35);
    const isHeard = played === null || (at + 0.5) / line.reeds.length <= played;
    context.fillStyle = rgba(ink, isHeard ? reed.ink : reed.ink * 0.36);
    context.fill(path);
  }
}
