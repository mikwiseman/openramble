// Writes golden.json: what the recording animation does, as numbers. The
// drawing itself lives in apps/desktop/ui/reeds.js; the ports in Swift and
// Kotlin are tested against these numbers.
//
//   node design/motion/golden.mjs

import { writeFileSync } from "node:fs";
import { plantLine, reedsIn, stand } from "../../apps/desktop/ui/line.js";
import { plantYear } from "../../apps/desktop/ui/poster.js";
import { brush, plant, plantDays, step } from "../../apps/desktop/ui/reeds.js";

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
/** The hand that moves through the days, before the parts of the script it names. */
const hand = [
  { part: 1, x: 100, speed: 500 },
  { part: 3, x: 250, speed: -2400 },
  { part: 4, x: 240, speed: 90 },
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
  for (const [at, part] of script.entries()) {
    if (days) for (const move of hand) if (move.part === at) brush(field, move.x, move.speed);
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
    ...(days && { words: days, hand }),
    count: field.reeds.length,
    watched,
    reeds: watched.map((index) => planted(field.reeds[index])),
    states,
  };
}

/**
 * A made-up sound for the line: how loud it is, for each of its parts of 4,000
 * samples. Sample `at` is `((at * 37) % 201 - 100) * loud`, a number of 16 bits.
 */
const sound = { rate: 16000, part: 4000, loud: [0, 1, 40, 160, 12, 0, 0, 327, 90, 3, 200, 80, 7, 0, 25, 60, 300, 210, 9, 1, 0] };
const sampleOf = (at) => (((at * 37) % 201) - 100) * sound.loud[Math.floor(at / sound.part)];

/**
 * The wind of a recording of 16-bit samples, as the ports measure it: for each
 * reed the mean power of its part, in half decibels below full scale. Part `at`
 * begins with sample `floor(at * samples / count)`.
 */
function measure(samples, count, sample) {
  return Array.from({ length: count }, (_, at) => {
    const from = Math.floor((at * samples) / count);
    const to = Math.floor(((at + 1) * samples) / count);
    let power = 0;
    for (let one = from; one < to; one += 1) power += (sample(one) / 32768) ** 2;
    return power === 0 ? 255 : Math.min(255, Math.max(0, Math.floor(-20 * Math.log10(power / (to - from)) + 0.5)));
  });
}

/** The line of that sound: in a wide row, in a narrow one, and while it grows and plays. */
function recordLine() {
  const samples = sound.loud.length * sound.part;
  const wind = measure(samples, reedsIn(samples / sound.rate), sampleOf);
  const moment = { played: 0.42, grown: 0.6 };
  const room = 60;
  const spots = ({ foot, belly, tip }) => [...foot, ...belly, ...tip].map(short);
  const drawn = (line) => line.reeds.map(({ width, ink }, at) => ({ width: short(width), ink: short(ink), stand: spots(stand(line, at)) }));
  const wide = plantLine({ wind });
  return {
    sound,
    counts: [0, 0.4, 1, 5, 10, 38, 39, 3600].map((seconds) => ({ seconds, reeds: reedsIn(seconds) })),
    wind,
    reeds: drawn(wide),
    narrow: { room, reeds: drawn(plantLine({ wind, room })) },
    moving: { ...moment, stand: wide.reeds.map((_, at) => spots(stand(wide, at, moment))) },
  };
}

/** A made-up autumn, from 1 October to 23 December, with silent Sundays. */
function recordYear() {
  const days = [];
  for (let time = Date.UTC(2026, 9, 1); time <= Date.UTC(2026, 11, 23); time += 86_400_000) {
    const date = new Date(time);
    const at = days.length;
    const takes = date.getUTCDay() === 0 ? 0 : 1 + ((at * 7) % 11);
    const day = date.getUTCFullYear() * 10_000 + (date.getUTCMonth() + 1) * 100 + date.getUTCDate();
    days.push({ day, words: takes * (12 + ((at * 29) % 83)), takes });
  }
  const { reeds, sun, left, right, base } = plantYear({ days });
  const numbers = (one) => Object.fromEntries(Object.entries(one).map(([name, value]) => [name, short(value)]));
  return { days, reeds: reeds.map(numbers), sun: numbers(sun), left, right, base };
}

export function golden() {
  const recorded = Object.fromEntries(Object.entries(fields).map(([name, field]) => [name, record(field)]));
  const { days, ...year } = recordYear();
  // One reed, one day and one row of numbers is one line of the file.
  const rows = (list) => `[\n${list.map((one) => `   ${JSON.stringify(one)}`).join(",\n")}\n  ]`;
  const { reeds, narrow, moving, ...line } = recordLine();
  const blocks = JSON.stringify(line).slice(0, -1);
  return `${JSON.stringify({ frame: FRAME, script, fields: recorded }, null, 1).slice(0, -2)},
 "line": ${blocks},
  "reeds": ${rows(reeds)},
  "narrow": {"room": ${narrow.room}, "reeds": ${rows(narrow.reeds)}},
  "moving": {"played": ${moving.played}, "grown": ${moving.grown}, "stand": ${rows(moving.stand)}}},
 "year": {"left": ${year.left}, "right": ${year.right}, "base": ${year.base}, "sun": ${JSON.stringify(year.sun)},
  "days": ${rows(days)},
  "reeds": ${rows(year.reeds)}}
}\n`;
}

if (process.argv[1]?.endsWith("golden.mjs")) {
  writeFileSync(new URL("golden.json", import.meta.url), golden());
}
