// Writes golden.json: what the recording animation does, as numbers. The
// drawing itself lives in apps/desktop/ui/reeds.js; the ports in Swift and
// Kotlin are tested against these numbers.
//
//   node design/motion/golden.mjs          writes the file
//   node design/motion/golden.mjs --check  fails when it is out of date

import { readFileSync, writeFileSync } from "node:fs";
import { plant, plantDays, step } from "../../apps/desktop/ui/reeds.js";

const words = [0, 120, 940, 310, 0, 0, 2210, 1480, 75, 640, 0, 1999, 505, 1210];
const fields = {
  stage: { width: 640, height: 320, size: "stage", seed: 7 },
  capsule: { width: 72, height: 28, size: "capsule", seed: 3 },
  days: { width: 336, height: 120, words, seed: 11 },
};

/** A made-up recording: a quiet room, two phrases, a pause, a phrase, writing, the end. */
const script = [
  { seconds: 0.5, phase: "listening", from: 0.04, to: 0.04 },
  { seconds: 0.7, phase: "listening", from: 0.1, to: 0.8 },
  { seconds: 0.4, phase: "listening", from: 0.8, to: 0.05 },
  { seconds: 0.6, phase: "listening", from: 0.55, to: 0.35 },
  { seconds: 0.7, phase: "paused", from: 0.6, to: 0.6 },
  { seconds: 0.5, phase: "listening", from: 0.3, to: 0.9 },
  { seconds: 1.0, phase: "writing", from: 0, to: 0 },
  { seconds: 0.5, phase: "resting", from: 0, to: 0 },
];
const FRAME = 1 / 60;

const short = (value) => Number(value.toFixed(6));
const pick = (reeds) => reeds.map((_, index) => index).filter((index) => index % Math.ceil(reeds.length / 9) === 0);

const planted = (reed) => ({
  x: short(reed.x),
  across: short(reed.across),
  depth: reed.depth,
  length: short(reed.length),
  width: short(reed.width),
  ear: reed.ear,
  stiff: short(reed.stiff),
  own: short(reed.own),
  turn: short(reed.turn),
  place: [short(reed.place.x), short(reed.place.y), short(reed.place.length)],
});

function record({ words: days, ...place }) {
  const field = days ? plantDays({ words: days, ...place }) : plant(place);
  const watched = pick(field.reeds);
  const states = [];
  for (const part of script) {
    const frames = Math.round(part.seconds / FRAME);
    for (let frame = 0; frame < frames; frame += 1) {
      step(field, FRAME, part.from + ((part.to - part.from) * frame) / frames, part.phase);
    }
    const { time, grown, down, lying, room, level } = field;
    const state = { time, grown, down, lying, room, level };
    for (const name of Object.keys(state)) state[name] = short(state[name]);
    states.push({ ...state, leans: watched.map((index) => short(field.reeds[index].lean)) });
  }
  return {
    ...place,
    ...(days && { words: days }),
    count: field.reeds.length,
    watched,
    reeds: watched.map((index) => planted(field.reeds[index])),
    states,
  };
}

export function golden() {
  const recorded = Object.fromEntries(Object.entries(fields).map(([name, field]) => [name, record(field)]));
  return `${JSON.stringify({ frame: FRAME, script, fields: recorded }, null, 1)}\n`;
}

const file = new URL("golden.json", import.meta.url);
if (process.argv[1]?.endsWith("golden.mjs")) {
  if (process.argv.includes("--check")) {
    if (readFileSync(file, "utf8") !== golden()) {
      console.error("design/motion/golden.json is out of date; run node design/motion/golden.mjs");
      process.exit(1);
    }
  } else {
    writeFileSync(file, golden());
  }
}
