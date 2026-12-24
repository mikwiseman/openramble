// The recording animation: a field of reeds, a red sun, and your voice as the
// wind. One drawing for every size, from the full stage to the small capsule.
//
// A field is plain numbers. `step` moves it by a time and a loudness, `draw`
// paints it on a 2D canvas, and neither keeps a clock of its own, so the Swift
// and Kotlin ports can be checked against the same numbers.

/** A repeatable random number in 0..<1: the same field grows on every platform. */
export function random(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let mixed = Math.imul(state ^ (state >>> 15), 1 | state);
    mixed = (mixed + Math.imul(mixed ^ (mixed >>> 7), 61 | mixed)) ^ mixed;
    return ((mixed ^ (mixed >>> 14)) >>> 0) / 4294967296;
  };
}

export const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
const mix = (from, to, amount) => from + (to - from) * amount;
export const ease = (amount) => amount * amount * (3 - 2 * amount);

export const MOTION = {
  tick: 1 / 120, // the springs always move in steps of this size
  wind: 0.62, // seconds a gust needs to cross the field
  lean: 0.95, // the furthest a reed bends, in radians
  rise: 0.42, // seconds for the field to grow
  days: 1.1, // seconds for the statistics to grow
  settle: 0.8, // seconds for the reeds to lie down as lines of text
  sink: 0.5, // seconds for the sun to go down when paused
};

/** Three rows of reeds on the stage, one in the capsule. Far reeds are fine and pale. */
const ROWS = {
  stage: [
    { gap: 5.5, height: 0.52, width: 0.9, ink: 0.2, stiff: 74, ears: 0 },
    { gap: 7.5, height: 0.66, width: 1.4, ink: 0.42, stiff: 56, ears: 0.1 },
    { gap: 13, height: 0.8, width: 2.3, ink: 0.9, stiff: 42, ears: 0.22 },
  ],
  capsule: [{ gap: 5, height: 0.8, width: 2, ink: 0.92, stiff: 90, ears: 0 }],
  days: [{ ink: 0.95, stiff: 60 }],
};

/** The lines of writing the reeds lie down as, each word as wide as a word is. */
function writing(count, width, height, size, next) {
  const lines = size === "stage" ? 5 : 1;
  // Lines longer than this are hard to read, so a wide window keeps margins.
  const inset = size === "stage" ? Math.max(width * 0.07, (width - 712) / 2) : width * 0.05;
  const space = size === "stage" ? 7 : 4;
  const words = [];
  for (let line = 0; line < lines; line += 1) {
    const full = (width - inset * 2) * (line === lines - 1 && lines > 1 ? 0.46 : 0.86 + 0.14 * next());
    for (let x = 0; x < full;) {
      const long = Math.min(full - x, (width - inset * 2) * (0.06 + 0.15 * next()));
      if (long > 6) words.push({ x: inset + x, y: height * (size === "stage" ? 0.32 + line * 0.075 : 0.5), length: long });
      x += long + space;
    }
  }
  return Array.from({ length: count }, (_, index) => words[Math.floor((index / count) * words.length)]);
}

export function plant({ width, height, size = "stage", seed = 7 }) {
  const next = random(seed);
  const reeds = [];
  const swell = [next() * 6.28, next() * 6.28, next() * 6.28];
  ROWS[size].forEach((row, depth) => {
    const edge = size === "stage" ? row.gap * 3 : -row.gap / 2;
    for (let x = -edge; x <= width + edge; x += row.gap) {
      const at = x + (size === "stage" ? (next() - 0.5) * row.gap * 0.9 : 0);
      const across = at / width;
      // Slow swells in the heights give the field a skyline of its own.
      const skyline =
        0.8 +
        0.11 * Math.sin(across * 5.1 + swell[depth]) +
        0.07 * Math.sin(across * 13.7 + swell[(depth + 1) % 3]);
      reeds.push({
        x: at,
        across,
        depth,
        length: height * row.height * skyline * (0.72 + 0.4 * next()),
        width: row.width * (0.8 + 0.4 * next()),
        ear: next() < row.ears,
        stiff: row.stiff * (0.85 + 0.3 * next()),
        own: next() * 6.28,
        lean: 0,
        speed: 0,
      });
    }
  });
  // Read from the left: the first reeds to lie down are the first words.
  const order = reeds.map((_, index) => index).sort((one, two) => reeds[one].x - reeds[two].x);
  const places = writing(reeds.length, width, height, size, next);
  order.forEach((index, turn) => { reeds[index].place = places[turn]; reeds[index].turn = turn / reeds.length; });
  return bare({ width, height, size, reeds });
}

/**
 * The statistics: one reed for each day, as tall as the words spoken that day.
 * A day without words is only a short stub, and the best day carries an ear.
 * No sound moves this field, only a hand (`brush`). `chosen` is the day that
 * is read out: the last one, today, until a person picks another.
 */
export function plantDays({ words, width, height, seed = 7 }) {
  const next = random(seed);
  const best = Math.max(1, ...words);
  const gap = width / words.length;
  const reeds = words.map((count, day) => ({
    x: (day + 0.5) * gap,
    across: (day + 0.5) / words.length,
    depth: 0,
    length: count > 0 ? height * (0.1 + 0.78 * Math.sqrt(count / best)) : 5,
    width: clamp(gap * 0.3, 1.2, 4) * (count > 0 ? 1 : 0.7),
    ear: count === best,
    stiff: 60 * (0.85 + 0.3 * next()),
    own: next() * 6.28,
    lean: 0,
    speed: 0,
    turn: 0,
    place: { x: 0, y: 0, length: 0 },
  }));
  return { ...bare({ width, height, size: "days", reeds }), chosen: words.length - 1 };
}

/** A hand moves through the days at `x`, `speed` points a second: the reeds there give way. */
export function brush(field, x, speed) {
  const push = clamp(speed / field.width, -3, 3) * 2.2;
  for (const reed of field.reeds) {
    const near = (reed.x - x) / (field.width * 0.035);
    reed.speed = clamp(reed.speed + push * Math.exp(-near * near), -9, 9);
  }
}

/**
 * The same moment on a field of another size: a window that is resized keeps
 * the field it had, not a new spring. Every reed goes on as the one that stood
 * where it stands now.
 */
export function replant(field, { width, height, seed = 7 }) {
  const next = plant({ width, height, size: field.size, seed });
  for (const name of ["time", "grown", "down", "lying", "written", "room", "level", "heard"]) next[name] = field[name];
  goOn(next, field);
  return next;
}

/** The reeds of `next` lean as those of `before` do at the same places. */
export function goOn(next, before) {
  const sorted = (reeds) => [...reeds].sort((one, two) => one.across - two.across);
  const known = sorted(before.reeds);
  if (!known.length) return;
  let near = 0;
  for (const reed of sorted(next.reeds)) {
    const away = (at) => Math.abs(known[at].across - reed.across);
    while (near + 1 < known.length && away(near + 1) <= away(near)) near += 1;
    reed.lean = known[near].lean;
    reed.speed = known[near].speed;
  }
}

/** The field stands as `phase` has it, and nothing but its own breath moves it. */
export function isBreathing(field, phase) {
  const settled = (phase === "listening" && field.down === 0) || (phase === "paused" && field.down === 1);
  return settled && field.grown === 1 && field.lying === 0 && field.level < 0.01
    && field.reeds.every((reed) => Math.abs(reed.speed) < 0.15);
}

/**
 * Whether another picture would differ from this one. Lines of writing lie
 * still, and so do bare ground and a paused field once the wind is gone: a page
 * that does not record comes to rest.
 */
export function isMoving(field, phase) {
  switch (phase) {
    case "resting": return field.grown > 0;
    case "writing": return field.grown < 1 || field.lying < 1;
    case "paused": return !isBreathing(field, phase);
    default: return true;
  }
}

/** A field before anything has grown. */
function bare({ width, height, size, reeds }) {
  return {
    width, height, size, reeds,
    rows: ROWS[size],
    time: 0,
    left: 0,
    grown: 0, // 0 bare ground, 1 the full field
    down: 0, // 0 the sun is up, 1 it has set (paused)
    lying: 0, // 0 standing, 1 lying as lines of text
    written: 0.1, // how dark those lines are
    room: 0, // how loud the place is when nobody speaks close by
    level: 0,
    heard: new Float32Array(128), // the loudness of the last second, newest first
  };
}

/** How loud it was `ago` seconds ago, between the two nearest samples. */
function loudness(field, ago) {
  const at = clamp(ago / MOTION.tick, 0, field.heard.length - 2);
  const whole = Math.floor(at);
  return mix(field.heard[whole], field.heard[whole + 1], at - whole);
}

/**
 * Moves the field on by `seconds`.
 * `level` is loudness 0...1; `phase` is listening, paused, writing or resting.
 */
export function step(field, seconds, level, phase = "listening") {
  field.left = Math.min(field.left + seconds, 0.1);
  while (field.left >= MOTION.tick) {
    field.left -= MOTION.tick;
    tick(field, phase === "listening" ? clamp(level, 0, 1) : 0, phase);
  }
  return field;
}

const toward = (value, goal, by) => (value < goal ? Math.min(goal, value + by) : Math.max(goal, value - by));

function tick(field, level, phase) {
  const dt = MOTION.tick;
  field.time += dt;
  field.grown = toward(field.grown, phase === "resting" ? 0 : 1, dt / (field.size === "days" ? MOTION.days : MOTION.rise));
  // At rest everything fades where it is: the sun does not come up to leave.
  if (phase !== "resting") {
    field.down = toward(field.down, phase === "listening" ? 0 : 1, dt / MOTION.sink);
    field.lying = toward(field.lying, phase === "writing" ? 1 : 0, dt / MOTION.settle);
  }
  // Noise that never stops is not wind: only what rises above the room moves the reeds.
  field.room += (level - field.room) * (level > field.room ? 0.0014 : 0.02);
  const wind = clamp((level - field.room) / (1 - field.room), 0, 1);
  // A gust comes at once and leaves slowly.
  field.level += (wind - field.level) * (wind > field.level ? 0.22 : 0.05);
  field.heard.copyWithin(1, 0);
  field.heard[0] = field.level;

  const calm = 1 - field.down;
  for (const reed of field.reeds) {
    const gust = loudness(field, reed.across * MOTION.wind + (2 - reed.depth) * 0.03);
    const breath = Math.sin(field.time * 1.15 + reed.across * 7 + reed.depth) * 0.045
      + Math.sin(field.time * 2.3 + reed.own) * 0.012;
    const flutter = Math.sin(field.time * 11 + reed.own) * 0.1 * gust;
    const goal = field.size === "days" ? Math.sin(reed.own) * 0.06 : (Math.tanh(gust * 1.35) * MOTION.lean + flutter) * calm + breath * (0.35 + 0.65 * calm);
    // A light spring: it leans, swings back past straight, and settles.
    reed.speed += ((goal - reed.lean) * reed.stiff - reed.speed * 7.2) * dt;
    reed.lean += reed.speed * dt;
  }
}

export function rgba([red, green, blue], alpha) {
  return `rgba(${red},${green},${blue},${alpha.toFixed(3)})`;
}

/** Where a reed stands now, from its foot over its belly to its tip, and how dark it is. */
export function pose(field, reed) {
  const { height, rows, reeds, size } = field;
  const row = rows[reed.depth];
  // The field grows outward from the middle, where the sun comes up, and the
  // days grow as they came: the first one first.
  const grown = ease(clamp(size === "days" ? field.grown * 1.8 - reed.across * 0.8 : field.grown * 1.7 - Math.abs(reed.across - 0.5) * 1.4, 0, 1));
  // Each reed lies down in its turn, first to last, as writing does.
  const lying = ease(clamp(field.lying * 1.6 - reed.turn * 0.6, 0, 1));
  const { place } = reed;
  const lean = mix(reed.lean + (size === "days" ? (1 - grown) * 0.6 : 0), Math.PI / 2, lying);
  const long = mix(reed.length * grown, place.length, lying);
  const foot = [mix(reed.x, place.x, lying), mix(height * (size === "stage" ? 1.01 : size === "days" ? 0.995 : 0.97), place.y, lying)];
  const low = mix(lean, lean * 0.22, 1 - lying);
  const tip = [foot[0] + Math.sin(lean) * long, foot[1] - Math.cos(lean) * long];
  const belly = [foot[0] + Math.sin(low) * long * 0.56, foot[1] - Math.cos(low) * long * 0.56];
  // A leaning reed turns its face to the light, so a gust is a bright wave.
  const light = reed === reeds[field.chosen] || reed.across <= field.played ? 1 : (size === "days" ? 0.4 : 0.46) + 0.54 * clamp(Math.abs(reed.lean) * 1.6, 0, 1);
  const ink = mix(row.ink * light * mix(1, 0.6, field.down) * grown, field.written, lying);
  return { grown, lying, foot, belly, tip, ink };
}

/** Steps of ink between nothing and full: finer than an eye can tell. */
const SHADES = 48;
/** Reeds are filled together with those that stand in the same so many points: a
 * shape as wide as the window takes a computer without a graphics chip twice as long. */
const COLUMN = 64;

/** Paints the field. `paint` holds ink, sun and sunHigh as [red, green, blue]; `sun` null draws none. */
export function draw(context, field, paint) {
  const { width, height, reeds, size } = field;
  const stage = size === "stage";
  context.clearRect(0, 0, width, height);
  if (stage && paint.sun) sun(context, field, paint);
  // Reeds of one shade that stand together are filled together: a field of
  // hundreds is then a few dozen shapes to paint. The far row is painted before
  // the near one, and in a row the pale ones before the dark ones.
  let shades = new Map();
  let depth = 0;
  const fill = () => {
    for (const shade of [...shades.keys()].sort((one, two) => one - two)) {
      context.fillStyle = rgba(paint.ink, shade / SHADES);
      for (const path of shades.get(shade).values()) context.fill(path);
    }
    shades = new Map();
  };
  for (const reed of reeds) {
    if (reed.depth !== depth) { fill(); depth = reed.depth; }
    const { grown, lying, foot, belly, tip, ink } = pose(field, reed);
    const shade = Math.round(ink * SHADES);
    if (grown <= 0 || shade === 0) continue;
    let columns = shades.get(shade);
    if (!columns) shades.set(shade, (columns = new Map()));
    const column = Math.floor(foot[0] / COLUMN);
    let path = columns.get(column);
    if (!path) columns.set(column, (path = new Path2D()));
    blade(path, foot, belly, tip, mix(reed.width, stage ? 5 : 3, lying), mix(0.3, 1, lying));
    if (reed.ear && lying === 0) ear(path, belly, tip, reed, grown);
  }
  fill();
  if (stage && field.lying < 1) mist(context, field);
}

/** One reed: widest at the foot, thin at the tip, and round at both ends. */
export function blade(path, foot, belly, tip, thick, taper) {
  const half = thick / 2;
  const low = Math.atan2(belly[1] - foot[1], belly[0] - foot[0]) + Math.PI / 2;
  const high = Math.atan2(tip[1] - belly[1], tip[0] - belly[0]) + Math.PI / 2;
  const middle = (low + high) / 2;
  const waist = half * mix(taper, 1, 0.6);
  // From the middle line to the edge of the reed: at the foot, the belly and the tip.
  const [footX, footY] = [Math.cos(low) * half, Math.sin(low) * half];
  const [bellyX, bellyY] = [Math.cos(middle) * waist, Math.sin(middle) * waist];
  const [tipX, tipY] = [Math.cos(high) * half * taper, Math.sin(high) * half * taper];
  path.moveTo(foot[0] + footX, foot[1] + footY);
  path.quadraticCurveTo(belly[0] + bellyX, belly[1] + bellyY, tip[0] + tipX, tip[1] + tipY);
  path.arc(tip[0], tip[1], half * taper, high, high + Math.PI, true);
  path.quadraticCurveTo(belly[0] - bellyX, belly[1] - bellyY, foot[0] - footX, foot[1] - footY);
  path.arc(foot[0], foot[1], half, low + Math.PI, low, true);
  path.closePath();
}

/** The seed head on some of the reeds: a slim drop that ends at the tip. It is
 * drawn the same way round as the blade, or the two would cut a hole. */
function ear(path, belly, tip, reed, grown) {
  const angle = Math.atan2(tip[1] - belly[1], tip[0] - belly[0]);
  const long = (6 + reed.length * 0.045) * grown;
  const [x, y] = [tip[0] - Math.cos(angle) * long * 0.7, tip[1] - Math.sin(angle) * long * 0.7];
  path.moveTo(x + Math.cos(angle) * long, y + Math.sin(angle) * long);
  path.ellipse(x, y, long, reed.width * 0.85, angle, 0, 6.2832, true);
}

/** The feet of the reeds are lost in mist, so the field has no hard edge. */
function mist(context, field) {
  const { width, height } = field;
  const fade = context.createLinearGradient(0, height * 0.72, 0, height);
  const deep = 1 - ease(field.lying);
  fade.addColorStop(0, "rgba(0,0,0,0)");
  fade.addColorStop(1, `rgba(0,0,0,${deep})`);
  context.save();
  context.globalCompositeOperation = "destination-out";
  context.fillStyle = fade;
  context.fillRect(0, height * 0.72, width, height * 0.28);
  context.restore();
}

/** The sun is the recording light: up while the microphone is open. */
function sun(context, field, paint) {
  const { width, height } = field;
  const up = ease(field.grown) * (1 - ease(field.down));
  if (up <= 0) return;
  const radius = Math.min(width * 0.8, height) * 0.145 * (1 + field.level * 0.06);
  const x = width * 0.5;
  const y = mix(height * 0.86, height * 0.4, up);
  // Not over the edge of the field, where the light would be cut.
  const reach = Math.max(radius, Math.min(radius * (2.3 + field.level * 1.5), y));
  const glow = context.createRadialGradient(x, y, radius * 0.7, x, y, reach);
  glow.addColorStop(0, rgba(paint.sunHigh, (0.16 + 0.14 * field.level) * up));
  glow.addColorStop(1, rgba(paint.sunHigh, 0));
  context.fillStyle = glow;
  context.fillRect(x - reach, y - reach, reach * 2, reach * 2);
  const face = context.createLinearGradient(x, y - radius, x, y + radius);
  face.addColorStop(0, rgba(paint.sunHigh, up));
  face.addColorStop(1, rgba(paint.sun, up));
  context.fillStyle = face;
  context.beginPath();
  context.arc(x, y, radius, 0, 6.2832);
  context.fill();
}
