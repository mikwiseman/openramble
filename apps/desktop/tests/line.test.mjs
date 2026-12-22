// The line a voice leaves, and the page of a year: what they show has to be
// what was heard, and nothing else.

import assert from "node:assert/strict";
import { test } from "node:test";

import { LINE, plantLine, reedsIn, windOf } from "../ui/line.js";
import { dayAt, plantYear } from "../ui/poster.js";

/** A made-up recording, a value for every tenth of a second: a quiet phrase, a pause, a loud one. */
const phrases = [...new Array(40).fill(0.35), ...new Array(30).fill(0.03), ...new Array(40).fill(0.9)];
const mean = (values) => values.reduce((sum, one) => sum + one, 0) / values.length;

test("a longer recording leaves a longer line, and an hour still fits a row", () => {
  const lengths = [1, 5, 20, 60, 3600].map((seconds) => reedsIn(seconds));
  assert.deepEqual(lengths, [...lengths].sort((one, two) => one - two));
  assert.equal(lengths[0], LINE.short);
  assert.equal(lengths[4], LINE.long);
  assert.equal(reedsIn(3600, 40), 40, "a narrow row has room for fewer");
});

test("the loud part is long, deep and dark, and a pause is a stub", () => {
  const { reeds } = plantLine({ loudness: phrases, seconds: 11 });
  const part = (from, to, name) => mean(reeds.slice(Math.round(from * reeds.length), Math.round(to * reeds.length)).map((reed) => reed[name]));
  for (const name of ["length", "lean", "ink"]) {
    assert.ok(part(0.7, 1, name) > part(0, 0.33, name), `loud over quiet: ${name}`);
    assert.ok(part(0, 0.33, name) > part(0.4, 0.6, name), `quiet over silent: ${name}`);
  }
  assert.ok(part(0.4, 0.6, "length") < 4);
});

test("silence and a fan that never stops leave no wind", () => {
  assert.ok(Math.max(...windOf([], 12)) === 0);
  assert.ok(Math.max(...windOf(new Array(100).fill(0), 12)) === 0);
  const fan = Math.max(...windOf(new Array(100).fill(0.4), 12));
  assert.ok(fan < 0.25, String(fan));
});

test("the same recording leaves the same line, and no reed falls over", () => {
  const recording = { loudness: phrases.map((one) => Math.min(1, one * 1.4)), seconds: 11, seed: 3 };
  assert.deepEqual(plantLine(recording), plantLine(recording));
  assert.ok(plantLine(recording).reeds.every(({ lean }) => Math.abs(lean) < Math.PI / 2));
});

/** A made-up year: 2026, on which the 100th day is the best and Sundays are silent. */
const year = Array.from({ length: 365 }, (_, at) => {
  const date = new Date(Date.UTC(2026, 0, 1 + at));
  const weekday = (date.getUTCDay() + 6) % 7;
  return { words: at === 99 ? 4000 : weekday === 6 ? 0 : 300 + ((at * 37) % 900), wind: ((at * 13) % 100) / 100, month: date.getUTCMonth(), weekday };
});

test("every day of a year has its reed, on the line of its month", () => {
  for (const [width, height, lines] of [[400, 500, 12], [800, 450, 6]]) {
    const { reeds, sun } = plantYear({ days: year, width, height });
    assert.equal(reeds.length, 365);
    assert.equal(new Set(reeds.map(({ y }) => y)).size, lines);
    assert.equal(Math.max(...reeds.map(({ length }) => length)), reeds[99].length);
    assert.equal(sun.turn, reeds[99].turn, "the sun is with the best day");
    for (const { x, y, length, lean } of reeds) {
      assert.ok(x > 0 && x + Math.sin(lean) * length < width && y - length > 0 && y < height, "nothing leaves the page");
    }
  }
});

test("a month is one line, and a year without a word has no sun", () => {
  const month = plantYear({ days: year.slice(31, 59), width: 400, height: 500 });
  assert.equal(new Set(month.reeds.map(({ y }) => y)).size, 1);
  assert.equal(plantYear({ days: year.map((day) => ({ ...day, words: 0 })), width: 400, height: 500 }).sun, undefined);
});

test("a hand finds the day it is on", () => {
  const page = plantYear({ days: year, width: 400, height: 500 });
  const { x, y } = page.reeds[200];
  assert.equal(dayAt(page, x, y - 2), 200);
  assert.equal(dayAt(page, 2, 498), null);
});
