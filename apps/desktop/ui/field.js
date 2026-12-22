// Puts the reeds of reeds.js on a page: their size, their colours, and when to
// move. Nothing runs while the field is bare.

import { draw, plant, step } from "./reeds.js";

const still = matchMedia("(prefers-reduced-motion: reduce)");
const forced = matchMedia("(forced-colors: active)");

/** Any colour of the page as [red, green, blue]. */
function rgb(colour) {
  const probe = document.createElement("canvas").getContext("2d");
  probe.fillStyle = colour;
  const hex = probe.fillStyle;
  return [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16));
}

/**
 * A living field on `canvas`. `ink` names the CSS colour of the reeds.
 * `phase` is resting, listening, paused or writing; `level` is loudness 0...1.
 */
export function grow(canvas, { size, seed, ink = "--ink" }) {
  const context = canvas.getContext("2d");
  let field = null;
  let phase = "resting";
  let level = 0;
  let last = 0;
  let frame = 0;
  let paint = null;

  function measure() {
    const { clientWidth: width, clientHeight: height } = canvas;
    if (!width || !height) return false;
    const ratio = window.devicePixelRatio || 1;
    if (!field || field.width !== width || field.height !== height || canvas.width !== Math.round(width * ratio)) {
      const grown = field;
      canvas.width = Math.round(width * ratio);
      canvas.height = Math.round(height * ratio);
      context.setTransform(ratio, 0, 0, ratio, 0, 0);
      field = plant({ width, height, size, seed });
      // A window that is resized keeps the field it had, not a new spring.
      if (grown) for (const name of ["time", "grown", "down", "lying", "room", "level", "heard"]) field[name] = grown[name];
    }
    return true;
  }

  function colours() {
    const style = getComputedStyle(canvas);
    const named = (name) => rgb(style.getPropertyValue(name).trim());
    paint = forced.matches
      ? { ink: rgb(style.color), sun: rgb(style.color), sunHigh: rgb(style.color) }
      : { ink: named(ink), sun: named("--live"), sunHigh: named("--brand-dot") };
  }

  const bare = () => phase === "resting" && field.grown === 0;

  function turn(now) {
    frame = 0;
    if (!measure()) return;
    if (still.matches) {
      // Reduce Motion: the reeds stand, and only the sun says how loud it is.
      for (let time = 0; time < 1; time += 0.1) step(field, 0.1, 0, phase);
      for (const reed of field.reeds) reed.lean = 0;
      field.level = level;
      draw(context, field, paint);
      return;
    }
    step(field, last ? (now - last) / 1000 : 0, level, phase);
    last = now;
    draw(context, field, paint);
    if (bare()) last = 0;
    else frame = requestAnimationFrame(turn);
  }
  const move = () => { frame ||= requestAnimationFrame(turn); };

  return {
    phase(next) {
      if (next === phase) return;
      if (phase === "resting") {
        // The last field is gone: a new recording starts from bare ground.
        field = null;
        last = 0;
        colours();
      }
      phase = next;
      if (next !== "listening") level = 0;
      move();
    },
    level(next) {
      level = Math.min(1, Math.max(0, next || 0));
      if (still.matches && phase !== "resting") move();
    },
    /** Bare ground at once, for a surface that has already left the screen. */
    clear() {
      cancelAnimationFrame(frame);
      frame = last = level = 0;
      phase = "resting";
      field = null;
      context.clearRect(0, 0, canvas.width, canvas.height);
    },
  };
}
