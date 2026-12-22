// Puts the reeds of reeds.js on a page: their size, their colours, and when to
// move. Nothing runs while the field is bare.

import { brush, draw, plant, plantDays, step } from "./reeds.js";

const still = matchMedia("(prefers-reduced-motion: reduce)");
const forced = matchMedia("(forced-colors: active)");

/** Any colour of the page as [red, green, blue]. */
function rgb(colour) {
  const probe = document.createElement("canvas").getContext("2d");
  probe.fillStyle = colour;
  const hex = probe.fillStyle;
  return [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16));
}

/** The colours of a field on `canvas`; `ink` names the CSS colour of the reeds. */
function paintOf(canvas, ink) {
  const style = getComputedStyle(canvas);
  if (forced.matches) {
    const text = rgb(style.color);
    return { ink: text, sun: text, sunHigh: text };
  }
  const named = (name) => rgb(style.getPropertyValue(name).trim());
  return { ink: named(ink), sun: named("--live"), sunHigh: named("--brand-dot") };
}

/** Makes `canvas` as sharp as the screen it is on. */
function sharpen(canvas, context) {
  const ratio = window.devicePixelRatio || 1;
  canvas.width = Math.round(canvas.clientWidth * ratio);
  canvas.height = Math.round(canvas.clientHeight * ratio);
  context.setTransform(ratio, 0, 0, ratio, 0, 0);
}

/** The wind on a field that hears nothing: a light gust every eight seconds. */
const breeze = (time) => 0.34 * Math.max(0, Math.sin(time * 0.8 - 0.6)) ** 6;

/**
 * A living field on `canvas`. `ink` names the CSS colour of the reeds.
 * `phase` is resting, listening, paused or writing; `level` is loudness 0...1.
 * With `hears` false it is only a picture: no sun, because the sun says that
 * the microphone is open, and a light breeze in place of a voice.
 */
export function grow(canvas, { size, seed, ink = "--ink", hears = true }) {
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
      sharpen(canvas, context);
      field = plant({ width, height, size, seed });
      // A window that is resized keeps the field it had, not a new spring.
      if (grown) for (const name of ["time", "grown", "down", "lying", "room", "level", "heard"]) field[name] = grown[name];
    }
    return true;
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
    step(field, last ? (now - last) / 1000 : 0, hears ? level : breeze(field.time), phase);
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
        paint = paintOf(canvas, ink);
        if (!hears) paint.sun = null;
      }
      phase = next;
      if (next !== "listening") level = 0;
      move();
    },
    level(next) {
      level = Math.min(1, Math.max(0, next || 0));
      if (still.matches && phase !== "resting") move();
    },
    /** A hand at `x`, moving by `speed` points a second. */
    brush(x, speed) {
      if (field && !still.matches) brush(field, x, speed);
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

/**
 * The statistics on `canvas`: a reed for each day of `words`. It grows once,
 * from the first day to today, and then stands still until a hand moves it.
 */
export function growDays(canvas, words) {
  const context = canvas.getContext("2d");
  let field = null;
  let paint = null;
  let last = 0;
  let frame = 0;

  function lay() {
    const old = field;
    field = plantDays({ words, width: canvas.clientWidth, height: canvas.clientHeight });
    if (old) Object.assign(field, { grown: old.grown, chosen: old.chosen });
    if (still.matches) field.grown = 1;
    paint = paintOf(canvas, "--ink");
    sharpen(canvas, context);
    move();
  }
  const quiet = () => field.grown === 1 && field.reeds.every((reed) => Math.abs(reed.speed) < 0.002);

  function turn(now) {
    frame = 0;
    step(field, last ? (now - last) / 1000 : 0, 0);
    draw(context, field, paint);
    last = quiet() ? 0 : now;
    if (last) move();
  }
  const move = () => { frame ||= requestAnimationFrame(turn); };

  lay();
  const resized = new ResizeObserver(() => {
    if (canvas.clientWidth !== field.width || canvas.clientHeight !== field.height) lay();
  });
  resized.observe(canvas);
  return {
    /** The day that is read out. */
    choose(day) {
      field.chosen = day;
      move();
    },
    /** A hand at `x`, moving by `speed` points a second. */
    brush(x, speed) {
      if (still.matches) return;
      brush(field, x, speed);
      move();
    },
    clear() {
      resized.disconnect();
      cancelAnimationFrame(frame);
      context.clearRect(0, 0, canvas.width, canvas.height);
    },
  };
}
