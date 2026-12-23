// The line a voice leaves, and the page of a year: what they show has to be
// what was heard, and nothing else.

import assert from "node:assert/strict";
import { test } from "node:test";

import { gusts, LINE, plantLine, reedsIn, stand } from "../ui/line.js";
import { plantYear } from "../ui/poster.js";

/** A quiet phrase, a pause and a loud phrase, in half decibels below full scale. */
const phrases = [...new Array(12).fill(70), ...new Array(9).fill(140), ...new Array(15).fill(36)];
const mean = (values) => values.reduce((sum, one) => sum + one, 0) / values.length;

test("a longer recording leaves a longer line, and an hour still fits a row", () => {
  const lengths = [1, 5, 20, 39, 3600].map(reedsIn);
  assert.deepEqual(lengths, [...lengths].sort((one, two) => one - two));
  assert.equal(reedsIn(0), LINE.short);
  assert.equal(reedsIn(3600), LINE.long);
});

test("the loud part is tall, deep and dark, and a pause is a stub", () => {
  const { reeds } = plantLine({ wind: phrases });
  const part = (from, to, name) => mean(reeds.slice(from, to).map((reed) => reed[name]));
  for (const name of ["length", "lean", "ink", "width"]) {
    assert.ok(part(21, 36, name) > part(0, 12, name), `loud over quiet: ${name}`);
    assert.ok(part(0, 12, name) > part(12, 21, name), `quiet over silent: ${name}`);
  }
  assert.ok(part(12, 21, "length") < 3);
});

test("a quiet microphone leaves the same line as a close one", () => {
  const far = gusts(phrases.map((one) => one + 80));
  for (const [at, gust] of gusts(phrases).entries()) assert.ok(Math.abs(gust - far[at]) < 1e-9);
});

test("silence and a fan that never stops leave no wind", () => {
  assert.ok(Math.max(...gusts(new Array(40).fill(255))) === 0);
  const fan = Array.from({ length: 40 }, (_, at) => 80 + (at % 2));
  assert.ok(Math.max(...gusts(fan)) < 0.3, String(Math.max(...gusts(fan))));
});

test("no reed leaves the row, also when a narrow row has fewer of them", () => {
  for (const room of [Infinity, 60]) {
    const line = plantLine({ wind: phrases, room });
    assert.ok(line.width <= room);
    for (const at of line.reeds.keys()) {
      const { tip } = stand(line, at);
      assert.ok(tip[1] >= 0 && tip[1] < line.height, `reed ${at}: ${tip}`);
    }
  }
});

test("a gust goes through the line where it plays, and nowhere else", () => {
  const line = plantLine({ wind: phrases });
  const moved = (at) => stand(line, at, { played: 0.5 }).tip[0] - stand(line, at).tip[0];
  assert.ok(moved(18) > 0.2, String(moved(18)));
  assert.ok(Math.abs(moved(2)) < 1e-6 && Math.abs(moved(34)) < 1e-6);
});

test("a new line grows from its first reed to its last", () => {
  const line = plantLine({ wind: phrases });
  const tall = (at, grown) => line.height - 1 - stand(line, at, { grown }).tip[1];
  assert.equal(tall(0, 0), 0);
  assert.ok(tall(0, 0.5) > 0 && tall(35, 0.5) === 0);
  assert.equal(tall(35, 1), tall(35));
});

/** Every day of `months` months of 2026: the 20th is the best, and on Sundays nothing is said. */
const year = (months) =>
  Array.from({ length: Math.round((Date.UTC(2026, months, 1) - Date.UTC(2026, 0, 1)) / 86_400_000) }, (_, at) => {
    const date = new Date(Date.UTC(2026, 0, 1 + at));
    const takes = date.getUTCDay() === 0 ? 0 : 1 + ((at * 7) % 9);
    return { day: 20260000 + (date.getUTCMonth() + 1) * 100 + date.getUTCDate(), words: at === 19 ? 4000 : takes * (12 + ((at * 37) % 90)), takes };
  });

test("every day has its reed, on the line of its month, and nothing leaves the page", () => {
  for (const months of [1, 2, 7, 12]) {
    const days = year(months);
    const { reeds, sun, width, height, base } = plantYear({ days });
    assert.equal(reeds.length, days.length);
    assert.equal(new Set(reeds.map(({ y }) => y)).size, months);
    assert.equal(sun.turn, reeds[19].turn, "the sun is with the best day");
    assert.ok(sun.x + sun.radius < width && sun.y - sun.radius > 0);
    for (const { x, y, length, lean } of reeds) {
      assert.ok(x > 0 && x + Math.sin(lean) * length < width && y - Math.cos(lean) * length > 0, "nothing leaves the page");
      assert.ok(y < base - height * 0.03, "the words under it stay free");
    }
  }
});

test("a day of long breaths bends deeper than one of many short ones", () => {
  const days = year(1).map((day) => ({ ...day, words: 400, takes: 10 }));
  days[5].takes = 1;
  const { reeds } = plantYear({ days });
  assert.ok(reeds[5].lean > reeds[4].lean + 0.3);
});

test("a year without a word has no sun", () => {
  assert.equal(plantYear({ days: year(2).map((day) => ({ ...day, words: 0, takes: 0 })) }).sun, null);
});
