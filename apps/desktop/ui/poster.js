// A year of one person's speaking as a page of writing that nobody can read:
// one reed for every day, a week is a word and a month is a line. The more was
// said that day, the taller the reed. The longer the person spoke in one breath,
// the deeper it bends. Nothing in it says what was said.
//
// The sun stands where the tip of the best day is. It is the recording light,
// on the day on which the most words were spoken into an open microphone.
//
// As in reeds.js everything here is plain numbers, with no clock and no page.

import { blade, clamp, ease, random, rgba } from "./reeds.js";

/** The mark of Ramble on a grid of 16 (design/marks/states/mark-ready.svg). */
const MARK = "M1 3.5H4.5V5.5C5.6 3.3 7.4 2 9.5 2V6.5C6.4 6.5 5 8 5 11V14H1Z M13 2.5a1.75 1.75 0 1 1 0 3.5a1.75 1.75 0 1 1 0 -3.5Z";

/** The picture, in points. It is saved at twice that. */
export const PAGE = { width: 1080, height: 1350 };

const monthOf = (day) => Math.floor(day / 100);
/** Whether `day`, as YYYYMMDD, is a Monday: there a new word begins. */
const isMonday = (day) => new Date(Date.UTC(Math.floor(day / 10000), (monthOf(day) % 100) - 1, day % 100)).getUTCDay() === 1;

/**
 * `days` go from the first of a month to the last one there is, without a gap:
 * `{ day, words, takes }`, the day as YYYYMMDD. Up to twelve months fit a page.
 */
export function plantYear({ days, width = PAGE.width, height = PAGE.height, seed = 7 }) {
  const next = random(seed);
  const months = new Set(days.map(({ day }) => monthOf(day))).size;
  const space = 1.2; // between two weeks, in days
  const side = width * 0.1;
  // The last reeds bend beyond the line: they get a little room there.
  const step = (width * 0.97 - side * 2) / (31 + 4.4 * space);
  // One month alone is large, and a whole year is a full page.
  const row = Math.min((height * 0.76) / months, step * 17);
  const top = height * 0.09 + (height * 0.76 - row * months) * 0.55;
  const tall = Math.min(row * 1.55, step * 20);
  const best = Math.max(1, ...days.map(({ words }) => words));
  const breaths = days.filter(({ words }) => words > 0).map(({ words, takes }) => words / Math.max(1, takes));
  const usual = breaths.sort((one, two) => one - two)[Math.floor(breaths.length / 2)] ?? 1;

  let line = 0;
  let along = 0;
  const reeds = days.map(({ day, words, takes }, at) => {
    if (at && monthOf(day) !== monthOf(days[at - 1].day)) {
      line += 1;
      along = 0;
    } else if (at && isMonday(day)) along += space;
    const x = side + (along + 0.5) * step;
    const y = top + row * (line + 1);
    const turn = at / days.length;
    along += 1;
    // A day without words is a dot.
    if (!words) return { x, y, length: step * 0.1, lean: 0, width: step * 0.16, ink: 0.35, turn };
    const much = Math.sqrt(words / best);
    const breath = words / Math.max(1, takes);
    const wind = breath / (breath + usual);
    const length = tall * (0.12 + 0.88 * much) * (0.96 + 0.08 * next());
    const lean = 0.08 + wind * wind + (next() - 0.5) * 0.08;
    // At the end of a line it bends no further than the page goes.
    const end = clamp((width - side * 0.7 - x) / length, 0, 1);
    return { x, y, length, lean: Math.min(lean, Math.asin(end)), width: step * (0.3 + 0.24 * much), ink: 0.62 + 0.38 * much, turn };
  });

  const chief = days.some(({ words }) => words > 0) ? reeds[days.findIndex(({ words }) => words === best)] : null;
  const radius = clamp(row * 0.62, width * 0.05, width * 0.085);
  const sun = chief && {
    x: Math.min(chief.x + Math.sin(chief.lean) * chief.length * 0.9, width - radius - side * 0.3),
    y: Math.max(chief.y - Math.cos(chief.lean) * chief.length * 0.9, radius + side * 0.3),
    radius,
    turn: chief.turn,
  };
  return { width, height, reeds, sun, left: side, right: width - side, base: height * 0.93 };
}

/**
 * Paints the page. `page`, `ink` and `sun` are [red, green, blue] and `face` is
 * the typeface. Under the writing stand `words` and `span`, how much was said
 * and in which months. `grown` goes from 0, an empty page, to 1: the page is
 * written from its first day to its last. `isMirrored` is for a language that is
 * written from the right.
 */
export function drawYear(context, year, { page, ink, sun: red, face }, { words, span, grown = 1, isMirrored = false }) {
  const { width, height, reeds, sun } = year;
  const up = (turn) => ease(clamp((grown * 1.25 - turn) * 5, 0, 1));
  context.save();
  context.fillStyle = rgba(page, 1);
  context.fillRect(0, 0, width, height);
  if (isMirrored) context.transform(-1, 0, 0, 1, width, 0);
  if (sun) {
    context.fillStyle = rgba(red, up(sun.turn));
    context.beginPath();
    context.arc(sun.x, sun.y + (1 - up(sun.turn)) * height * 0.02, sun.radius, 0, 6.2832);
    context.fill();
  }
  for (const reed of reeds) {
    const long = reed.length * up(reed.turn);
    if (long <= 0) continue;
    const { x, y, lean } = reed;
    const low = lean * 0.3;
    const path = new Path2D();
    blade(path, [x, y], [x + Math.sin(low) * long * 0.52, y - Math.cos(low) * long * 0.52], [x + Math.sin(lean) * long, y - Math.cos(lean) * long], reed.width, 0.3);
    context.fillStyle = rgba(ink, reed.ink);
    context.fill(path);
  }
  context.restore();

  context.save();
  const [start, side] = isMirrored ? [year.right, -1] : [year.left, 1];
  // A canvas that is not on the page does not know which way it is read.
  context.direction = isMirrored ? "rtl" : "ltr";
  context.textBaseline = "alphabetic";
  context.textAlign = isMirrored ? "right" : "left";
  context.fillStyle = rgba(ink, 1);
  context.font = `500 ${width * 0.026}px ${face}`;
  context.fillText(words, start, year.base);
  const after = context.measureText(words).width + width * 0.02;
  context.fillStyle = rgba(ink, 0.55);
  context.font = `400 ${width * 0.026}px ${face}`;
  context.fillText(span, start + side * after, year.base);
  // Where it is from: the address and the mark, at the other end.
  const size = width * 0.036;
  context.textAlign = isMirrored ? "left" : "right";
  context.fillText("ramble.is", isMirrored ? year.left + size * 1.35 : year.right - size * 1.35, year.base);
  context.fillStyle = rgba(ink, 1);
  context.translate(isMirrored ? year.left : year.right - size, year.base - (size * 14) / 16);
  context.scale(size / 16, size / 16);
  context.fill(new Path2D(MARK));
  context.restore();
}
