// The field of Ramble with guests in it. The voice is the wind, as everywhere.
// Whoever makes noise stands between the far reeds and the near ones, has
// trodden them down, and shakes those beside them as loud as they are.

import { onColours, paintOf, sharpen, still } from "../look/field.js";
import { brush, draw as paintField, plant, step } from "../look/reeds.js";
import { el } from "../dom.js";
import { draw, placeOf } from "./folk.js";
import { GUESTS } from "./rules.js";

const SEED = 11;
/** A stage as wide as this holds everybody in full size. */
const FULL = 900;
/** Seconds in which somebody comes up out of the reeds, or goes down. */
const COMING = 0.7;
const ease = (part) => 1 - (1 - part) ** 3;
/** Comes a little too far up, and settles. */
const pop = (part) => 1 + 2.2 * (part - 1) ** 3 + 1.2 * (part - 1) ** 2;

/** Puts the field into `host`. `loudOf(name)` says how loud a guest is now, `wind()` the voice, both 0...1. */
export function stage(host, { wind, loudOf }) {
  const [far, near] = [0, 1].map(() => el("canvas", { "aria-hidden": "true" }));
  const crowd = el("div", { class: "crowd", "aria-hidden": "true" });
  host.replaceChildren(far, crowd, near);
  const [behind, before] = [far.getContext("2d"), near.getContext("2d")];

  const guests = new Map(GUESTS.map((name) => {
    const one = { ...draw(name), ...placeOf(name), here: 0, wanted: false, isPlaying: false, loud: 0, peeks: 1 };
    crowd.append(one.node);
    one.node.style.visibility = "hidden";
    return [name, one];
  }));

  let field = null;
  let paint = null;
  let isLive = false;
  let last = 0;
  let frame = 0;
  let wide = 0;
  let high = 0;

  function lay() {
    wide = host.clientWidth;
    high = host.clientHeight;
    if (!wide || !high) return false;
    // A screen with very fine points doesn't need them all in a moving picture.
    const ratio = Math.min(2, window.devicePixelRatio || 1);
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

  function turn(now) {
    frame = requestAnimationFrame(turn);
    if (!field && !lay()) return;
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
    step(field, seconds, isStill ? 0 : wind(), "listening");
    if (!isLive) field.down = Math.min(1, field.down + seconds * 2.4 + 0.008);
    if (isStill) for (const reed of field.reeds) reed.lean = 0;
    const { reeds } = field;
    paintField(behind, { ...field, reeds: reeds.filter((reed) => reed.depth < 2), level: isStill ? wind() : field.level }, paint);
    paintField(before, { ...field, reeds: reeds.filter((reed) => reed.depth === 2) }, { ...paint, sun: null });
  }

  colour();
  const settled = onColours(colour);
  const resized = new ResizeObserver(() => { if (host.clientWidth !== wide || host.clientHeight !== high) lay(); });
  resized.observe(host);
  frame = requestAnimationFrame(turn);

  return {
    /** The sun is up while the microphone is open, and at no other time. */
    live(does) { isLive = does; },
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
