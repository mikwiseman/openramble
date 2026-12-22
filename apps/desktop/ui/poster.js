// A year of one person's speaking as a page of writing that nobody can read:
// one reed for every day, a week is a word and a month is a line. As tall as
// the words said that day, and bent by how loud they were said. Nothing in it
// says what was said.
//
// The sun is the recording light. It stands where the tip of the best day is,
// the day on which the most words were spoken into an open microphone.
//
// As in reeds.js everything here is plain numbers, with no clock and no page.

import { blade, clamp, ease, mix, MOTION, rgba } from "./reeds.js";

/** The mark of Ramble on a grid of 16 (design/marks/states/mark-ready.svg). */
const MARK = "M1 3.5H4.5V5.5C5.6 3.3 7.4 2 9.5 2V6.5C6.4 6.5 5 8 5 11V14H1Z M13 2.5a1.75 1.75 0 1 1 0 3.5a1.75 1.75 0 1 1 0 -3.5Z";

/**
 * `days` go from the first to the last: `{ words, wind, month, weekday }`, the
 * wind 0...1, the weekday 0 for the one a week begins with. A page that stands
 * has a line for each month, a page that lies one for every two. A single month
 * is that one line alone, large, with the empty page over it.
 */
export function plantYear({ days, width, height }) {
  const lies = width > height;
  const unit = Math.min(width, height);
  const isMonth = days.every((day) => day.month === days[0].month);
  const perLine = lies ? 2 : 1;
  const space = 1.3; // between two weeks, in days
  const lines = isMonth ? 1 : 12 / perLine;
  const longest = (isMonth ? 1 : perLine) * (31 + 4.4 * space) + space;
  const side = width * (isMonth && lies ? 0.17 : lies ? 0.08 : 0.1);
  const top = height * (lies ? 0.13 : 0.1);
  const row = (height * (lies ? 0.815 : 0.87) - top) / lines;
  // The last reeds bend beyond the line, those of a month the furthest: they get room there.
  const step = (width - side * 2 - unit * (isMonth ? 0.12 : 0.02)) / longest;
  const tall = isMonth ? Math.min(height * 0.45, step * 21) : row * 1.6;
  const best = Math.max(1, ...days.map((day) => day.words));

  let line = 0;
  let along = 0;
  const reeds = days.map((day, at) => {
    if (at && day.month !== days[at - 1].month && (day.month - days[0].month + 12) % perLine === 0) {
      line += 1;
      along = 0;
    } else if (at && day.weekday === 0) along += space;
    const spoke = day.words > 0;
    const thick = step * 0.42;
    const reed = {
      x: side + (along + 0.5) * step,
      y: isMonth ? height * (lies ? 0.74 : 0.7) : top + row * (line + 0.9),
      length: spoke ? tall * (0.15 + 0.85 * Math.sqrt(day.words / best)) : 0.01, // a day without words is a dot
      lean: Math.tanh(day.wind * 1.35) * MOTION.lean * (spoke ? 1.2 : 0),
      width: thick * (spoke ? mix(0.62, 1.12, day.wind) : 0.45),
      taper: spoke ? 0.3 : 1,
      ink: spoke ? mix(0.6, 1, day.wind) : 0.4,
      turn: at / days.length,
    };
    along += 1;
    return reed;
  });
  const chief = reeds[days.findIndex((day) => day.words === best)];
  const sun = chief && {
    x: chief.x + Math.sin(chief.lean) * chief.length * 0.92,
    y: chief.y - Math.cos(chief.lean) * chief.length * 0.92,
    radius: unit * (isMonth ? 0.095 : 0.068),
    turn: chief.turn,
  };
  return { width, height, unit, reeds, sun, left: side + step * 0.3, right: width - side, base: height * (lies ? 0.925 : 0.94) };
}

/**
 * Paints the page. `paint` holds page, ink and sun as [red, green, blue], and
 * `face`, the name of the typeface. `caption` is the one line under it. `grown`
 * goes from 0, an empty page, to 1; it is written from the first day to the
 * last. `chosen` is a day under a hand: the others step back.
 */
export function drawYear(context, year, { page, ink, sun: red, face }, { caption, grown = 1, chosen = null }) {
  const { width, height, unit, reeds, sun } = year;
  context.fillStyle = rgba(page, 1);
  context.fillRect(0, 0, width, height);
  if (sun) {
    const up = ease(clamp((grown * 1.25 - sun.turn) * 5, 0, 1));
    context.fillStyle = rgba(red, up);
    context.beginPath();
    context.arc(sun.x, sun.y + (1 - up) * unit * 0.02, sun.radius, 0, 6.2832);
    context.fill();
  }
  for (const [at, reed] of reeds.entries()) {
    const up = ease(clamp((grown * 1.25 - reed.turn) * 5, 0, 1));
    if (up <= 0) continue;
    const { x, y } = reed;
    const long = reed.length * up;
    const lean = reed.lean * up;
    const low = lean * 0.22;
    const path = new Path2D();
    blade(path, [x, y], [x + Math.sin(low) * long * 0.56, y - Math.cos(low) * long * 0.56], [x + Math.sin(lean) * long, y - Math.cos(lean) * long], reed.width, reed.taper);
    context.fillStyle = rgba(ink, chosen === null ? reed.ink : at === chosen ? 1 : reed.ink * 0.42);
    context.fill(path);
  }
  context.fillStyle = rgba(ink, 1);
  context.font = `400 ${unit * 0.0215}px ${face}`;
  context.textBaseline = "alphabetic";
  context.textAlign = "left";
  context.fillText(caption, year.left, year.base);
  const size = unit * 0.036;
  context.save();
  context.translate(year.right - size, year.base - (size * 14) / 16);
  context.scale(size / 16, size / 16);
  context.fill(new Path2D(MARK));
  context.restore();
}

/** The day whose reed stands nearest to a hand at `x`, `y`, or nothing beside the writing. */
export function dayAt(year, x, y) {
  let best = null;
  let least = (year.unit * 0.08) ** 2;
  for (const [at, reed] of year.reeds.entries()) {
    const away = (reed.x + reed.length * Math.sin(reed.lean) * 0.4 - x) ** 2 + (reed.y - reed.length * 0.4 - y) ** 2;
    if (away < least) [best, least] = [at, away];
  }
  return best;
}
