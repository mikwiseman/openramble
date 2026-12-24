// The field of Ramble with guests in it. The voice is the wind, as everywhere.
// Whoever makes noise stands between the far reeds and the near ones, has
// trodden them down, and shakes those beside them as loud as they are.

import { onColours, paintOf, sharpen, still } from "../field.js";
import { brush, draw as paintField, plant, step } from "../reeds.js";
import { make as el } from "./dom.js";
import { draw, placeOf } from "./folk.js";
import { GUESTS } from "./game-rules.mjs";

const SEED = 11;
/** A stage as wide as this holds everybody in full size. */
const FULL = 900;
/** Seconds in which somebody comes up out of the reeds, or goes down. */
const COMING = 0.7;
/** While nobody is heard a light gust goes over the field every eight seconds, as in field.js. */
const breeze = (time) => 0.34 * Math.max(0, Math.sin(time * 0.8 - 0.6)) ** 6;
/** A picture that takes more milliseconds, so many times in a row, gets fewer pixels: a computer without a graphics chip still has to hear and to answer. */
const LONG = 12;
const PATIENCE = 6;
const COARSEST = 0.5;
const ease = (part) => 1 - (1 - part) ** 3;
/** Comes a little too far up, and settles. */
const pop = (part) => 1 + 2.2 * (part - 1) ** 3 + 1.2 * (part - 1) ** 2;

/** Puts the field into `host`. `loudOf(name)` says how loud a guest is now, `wind()` the voice, both 0...1. */
export function stage(host, { wind, loudOf }) {
  const [far, near] = [0, 1].map(() => el("canvas"));
  const crowd = el("div", { class: "crowd" });
  host.replaceChildren(far, crowd, near);
  const [behind, before] = [far.getContext("2d"), near.getContext("2d")];

  const guests = new Map(GUESTS.map((name) => {
    const one = { ...placeOf(name), ...draw(name), here: 0, wanted: false, isPlaying: false, loud: 0, peeks: 1 };
    // The large one stands behind the small ones, so nobody is hidden on a phone.
    if (one.at === 0.5) crowd.prepend(one.node);
    else crowd.append(one.node);
    one.node.style.visibility = "hidden";
    return [name, one];
  }));

  let field = null;
  let paint = null;
  let isLive = false;
  let sun = "none"; // up, setting or none
  let isResting = false;
  // A screen with very fine points doesn't need them all in a moving picture.
  let ratio = Math.min(2, window.devicePixelRatio || 1);
  let late = 0;
  let free = 0; // no picture is begun before
  let last = 0;
  let frame = 0;
  let wide = 0;
  let high = 0;

  function lay() {
    wide = host.clientWidth;
    high = host.clientHeight;
    if (!wide || !high) return false;
    colour(); // a canvas has no colours before it is on the page
    sharpen(far, behind, ratio);
    sharpen(near, before, ratio);
    const old = field;
    field = plant({ width: wide, height: high, size: "stage", seed: SEED });
    field.full = field.reeds.map((reed) => reed.length);
    if (old) for (const name of ["time", "grown", "down", "room", "level", "heard"]) field[name] = old[name];
    const size = Math.min(1, Math.max(0.56, wide / FULL));
    for (const one of guests.values()) {
      const height = Math.min(one.high * high, one.high * 420) * (one.at === 0.5 ? Math.max(0.8, size) : size);
      one.size = [height * one.box[0] / one.box[1], height];
      Object.assign(one.node.style, { height: `${height}px`, width: `${one.size[0]}px`, left: `${one.at * wide - one.size[0] / 2}px` });
    }
    return true;
  }
  const colour = () => { paint = paintOf(near, "--ink"); };

  /** Called when the picture that was begun at `began` is painted. */
  function painted(began) {
    const took = performance.now() - began;
    late = took > LONG ? late + 1 : 0;
    free = late ? performance.now() + Math.min(took, 100) : 0;
    if (late < PATIENCE || ratio <= COARSEST) return;
    late = 0;
    ratio = Math.max(COARSEST, ratio * 0.77);
    lay();
  }

  function turn(now) {
    frame = isResting ? 0 : requestAnimationFrame(turn);
    const began = performance.now();
    if (isResting || began < free || (!field && !lay())) return;
    free = Infinity;
    setTimeout(painted, 0, began); // the browser paints first
    const seconds = Math.min(0.1, last ? (now - last) / 1000 : 0);
    last = now;
    const isStill = still.matches;
    for (const [name, one] of guests) {
      one.here = isStill ? Number(one.wanted) : Math.min(1, Math.max(0, one.here + (one.wanted ? seconds : -seconds) / COMING));
      one.node.style.visibility = one.here ? "visible" : "hidden";
      if (!one.here) continue;
      const loud = one.isPlaying ? loudOf(name) : 0;
      one.loud += (loud - one.loud) * (loud > one.loud ? 0.6 : 0.22);
      const up = one.wanted ? pop(one.here) : ease(one.here);
      one.node.style.transform = `translateY(${((1 - up * one.peeks) * one.size[1] * 1.06).toFixed(1)}px)`;
      one.move(isStill ? Math.min(0.5, one.loud) : one.loud, isStill ? 0 : now / 1000);
      if (!isStill && one.loud > 0.12) brush(field, one.at * wide + (Math.random() - 0.5) * one.size[0], (Math.random() - 0.5) * wide * 1.4 * one.loud);
    }
    // They stand on trodden reeds, or nobody would see them.
    field.reeds.forEach((reed, index) => {
      let tall = 1;
      for (const one of guests.values()) {
        if (!one.here) continue;
        const away = (reed.x - one.at * wide) / (one.size[0] * 0.56);
        tall = Math.min(tall, 1 - (reed.depth === 2 ? 0.76 : 0.6) * ease(one.here) * one.peeks * Math.exp(-(away ** 6)));
      }
      reed.length = field.full[index] * tall;
    });
    step(field, seconds, isStill ? 0 : isLive ? wind() : breeze(field.time), "listening");
    if (sun === "setting") field.down = Math.min(1, field.down + seconds * 2.4 + 0.008);
    if (field.down === 1 && !isLive) sun = "none";
    if (isStill) for (const reed of field.reeds) reed.lean = 0;
    const { reeds } = field;
    paintField(behind, { ...field, reeds: reeds.filter((reed) => reed.depth < 2), level: isStill ? wind() : field.level }, sun === "none" ? { ...paint, sun: null } : paint);
    paintField(before, { ...field, reeds: reeds.filter((reed) => reed.depth === 2) }, { ...paint, sun: null });
  }

  const settled = onColours(colour);
  const resized = new ResizeObserver(() => { if (host.clientWidth !== wide || host.clientHeight !== high) lay(); });
  resized.observe(host);
  frame = requestAnimationFrame(turn);

  return {
    /** The sun is up while the microphone is open, and at no other time. */
    live(does) {
      if (does === isLive) return;
      isLive = does;
      if (does && sun === "none" && field) field.down = 1; // it comes up
      sun = does ? "up" : "setting";
    },
    /** Nothing is painted while the field isn't on the page. */
    rest(does) {
      if (does === isResting) return;
      isResting = does;
      last = 0;
      if (!does) frame ||= requestAnimationFrame(turn);
    },
    /** Who stands in the field, and who of them makes noise. `peeks` lets only the head look out. */
    show(names, { playing = names, peeks = {} } = {}) {
      for (const [name, one] of guests) {
        one.wanted = names.includes(name);
        one.isPlaying = playing.includes(name);
        one.peeks = peeks[name] ?? 1;
        one.sleep(one.wanted && !one.isPlaying && !(name in peeks));
      }
    },
    close() {
      cancelAnimationFrame(frame);
      settled();
      resized.disconnect();
      host.replaceChildren();
    },
  };
}
