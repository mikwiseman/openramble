// The recording animation, as numbers. `design/motion/golden.json` is what the
// Swift and Kotlin ports are held to, so it has to be what this page does.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { golden } from "../../../design/motion/golden.mjs";
import { draw, isMoving, MOTION, plant, replant, step } from "../ui/reeds.js";

const stage = () => plant({ width: 640, height: 320, seed: 7 });
const farthest = (field) => Math.max(...field.reeds.map((reed) => Math.abs(reed.lean)));
/** Moves `field` for `seconds`, `level` being a number or a loudness by time. */
function move(field, seconds, level, phase = "listening") {
  for (let time = 0; time < seconds; time += 1 / 60) step(field, 1 / 60, typeof level === "function" ? level(time) : level, phase);
  return field;
}

test("the numbers of the other platforms are the ones this page moves by", () => {
  const recorded = readFileSync(new URL("../../../design/motion/golden.json", import.meta.url), "utf8");
  assert.deepEqual(JSON.parse(recorded), JSON.parse(golden()), "run node design/motion/golden.mjs, and change the Swift and Kotlin ports with it");
});

test("a voice bends the reeds, and noise that never stops does not", () => {
  const noise = move(stage(), 20, 0.4);
  assert.ok(farthest(noise) < 0.12, `steady noise: ${farthest(noise)}`);
  const voice = move(noise, 0.5, 0.8);
  assert.ok(farthest(voice) > 0.4, `a voice above it: ${farthest(voice)}`);
});

test("no reed is ever blown over", () => {
  const field = stage();
  let most = 0;
  for (let second = 0; second < 8; second += 1) most = Math.max(most, farthest(move(field, 1, (time) => (time % 0.3 < 0.15 ? 1 : 0))));
  assert.ok(most < Math.PI / 2, String(most));
});

test("the sun is up only while the microphone is open", () => {
  const field = move(stage(), 1, 0.3);
  assert.equal(field.down, 0);
  assert.equal(move(field, MOTION.sink + 0.05, 0.3, "paused").down, 1);
  assert.equal(move(field, MOTION.sink + 0.05, 0.3).down, 0);
  assert.equal(move(field, MOTION.settle + 0.05, 0, "writing").lying, 1);
  move(field, MOTION.rise + 0.05, 0, "resting");
  assert.deepEqual([field.grown, field.down], [0, 1], "and does not come up to leave");
});

test("a page that does not record comes to rest", () => {
  const field = move(stage(), 2, 0.7);
  assert.ok(isMoving(field, "listening"));
  assert.ok(isMoving(field, "paused"), "the wind is still in the reeds");
  move(field, 4, 0, "paused");
  assert.ok(!isMoving(field, "paused"));
  assert.ok(isMoving(field, "listening"), "a recording that goes on moves again");
  assert.ok(isMoving(field, "writing"));
  assert.ok(!isMoving(move(field, 2, 0, "writing"), "writing"));
  assert.ok(!isMoving(move(field, 2, 0, "resting"), "resting"));
});

test("a field of another size keeps the moment, and its reeds keep their lean", () => {
  const field = move(stage(), 1, 0.8);
  const wider = replant(field, { width: 900, height: 320 });
  assert.equal(wider.grown, field.grown);
  assert.ok(farthest(field) > 0.4 && Math.abs(farthest(wider) - farthest(field)) < 0.05);
});

test("a picture is a few shapes, and none as wide as the window", () => {
  // Without a graphics chip a shape costs as much as the box around it.
  const shapes = [];
  let given = 0;
  globalThis.Path2D = class {
    left = Infinity;
    right = -Infinity;
    constructor() { given += 1; }
    moveTo(x) { this.left = Math.min(this.left, x); this.right = Math.max(this.right, x); }
    quadraticCurveTo(_x, _y, x) { this.moveTo(x); }
    arc(x) { this.moveTo(x); }
    ellipse(x) { this.moveTo(x); }
    closePath() {}
  };
  const context = {
    clearRect() {},
    save() {},
    restore() {},
    fillRect() {},
    createLinearGradient: () => ({ addColorStop() {} }),
    fill: (path) => shapes.push(path.right - path.left),
  };
  try {
    const field = move(plant({ width: 1920, height: 1080, seed: 7 }), 2, (time) => (time % 0.3 < 0.15 ? 0.8 : 0.1));
    draw(context, field, { ink: [0, 0, 0], sun: null, sunHigh: null });
    assert.ok(Math.max(...shapes) < 1920 / 3, `the widest is ${Math.max(...shapes)} points`);
    assert.ok(shapes.length < field.reeds.length, `${shapes.length} shapes for ${field.reeds.length} reeds`);
    assert.equal(shapes.length, given, "each is painted once");
  } finally {
    delete globalThis.Path2D;
  }
});
