// Puts the reeds of reeds.js on a page: their size, their colours, and when to
// move. Nothing runs while nothing moves.

import { brush, draw, goOn, isBreathing, isMoving, plant, plantDays, replant, step } from "./reeds.js";

export const still = matchMedia("(prefers-reduced-motion: reduce)");
const forced = matchMedia("(forced-colors: active)");
const dark = matchMedia("(prefers-color-scheme: dark)");

const probe = document.createElement("canvas").getContext("2d");
/** Any colour of the page as [red, green, blue]. */
function rgb(colour) {
  probe.fillStyle = colour;
  const hex = probe.fillStyle;
  return [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16));
}

/** The colours of a field on `canvas`; `ink` names the CSS colour of the reeds. */
export function paintOf(canvas, ink) {
  const style = getComputedStyle(canvas);
  if (forced.matches) {
    const text = rgb(style.color);
    return { ink: text, sun: text, sunHigh: text, page: rgb("Canvas") };
  }
  const named = (name) => rgb(style.getPropertyValue(name).trim());
  return { ink: named(ink), sun: named("--live"), sunHigh: named("--brand-dot"), page: named("--page") };
}

/** Calls `then` when the page changes its colours, until what it gives is called. */
export function onColours(then) {
  const themed = new MutationObserver(then);
  themed.observe(document.documentElement, { attributeFilter: ["class"] });
  for (const query of [forced, dark]) query.addEventListener("change", then);
  return () => {
    themed.disconnect();
    for (const query of [forced, dark]) query.removeEventListener("change", then);
  };
}

/** Makes `canvas` as sharp as the screen it is on, or as `ratio` says. */
export function sharpen(canvas, context, ratio = window.devicePixelRatio || 1) {
  canvas.width = Math.round(canvas.clientWidth * ratio);
  canvas.height = Math.round(canvas.clientHeight * ratio);
  context.setTransform(ratio, 0, 0, ratio, 0, 0);
}

/** The wind on a field that hears nothing: a light gust every eight seconds. */
const breeze = (time) => 0.34 * Math.max(0, Math.sin(time * 0.8 - 0.6)) ** 6;

// A field as large as the window is a lot to paint for a computer without a
// graphics chip. It still has to answer while it paints, so there a picture
// gets fewer pixels, and as much time as it took is left to everything else.
/** So many milliseconds a picture may take. */
const LONG = 10;
/** The fewest pixels it gets for each point of the window, along a side. */
const COARSEST = 0.5;
/** So many pictures in a row take longer before they get fewer pixels: one can be late for another reason. */
const PATIENCE = 6;
/** So much of its pixels a picture keeps then. */
const FEWER = 0.6;
/** No picture leaves more milliseconds to everything else, however long it took: a computer that slept while it painted would stand still as long again. */
const LONGEST_REST = 100;
/** The most pixels this computer paints in time, as far as it is known. */
let most = Infinity;

/**
 * A living field on `canvas`. `ink` names the CSS colour of the reeds while the
 * microphone is open; after that they are writing, in the colour of words.
 * `phase` is resting, listening, paused or writing; `level` is loudness 0...1.
 * With `hears` false it is only a picture: no sun, because the sun says that
 * the microphone is open, and a light breeze in place of a voice.
 * `sides` are points left free at either side, where a bent reed reaches, and
 * with a `zoom` below 1 the same field is seen from further away. `written` is
 * how dark the lines of writing are.
 */
export function grow(canvas, { size, seed, ink = "--ink", hears = true }) {
  const context = canvas.getContext("2d");
  let field = null;
  let sides = 0;
  let zoom = 1;
  let written = 0.1;
  let phase = "resting";
  let isLive = false;
  let level = 0;
  let last = 0;
  let frame = 0;
  let slow = 0;
  let paint = null;
  let free = 0; // no picture is begun before
  let late = 0; // so many in a row took long

  function measure() {
    const { clientWidth, clientHeight } = canvas;
    const [width, height] = [(clientWidth - sides * 2) / zoom, clientHeight / zoom];
    if (width <= 0 || height <= 0) return false;
    const sharp = window.devicePixelRatio || 1;
    const ratio = Math.min(sharp, Math.max(COARSEST, Math.sqrt(most / (clientWidth * clientHeight))));
    if (!field || field.width !== width || field.height !== height || canvas.width !== Math.round(clientWidth * ratio)) {
      sharpen(canvas, context, ratio);
      context.translate(sides, 0);
      context.scale(zoom, zoom);
      field = field ? replant(field, { width, height, seed }) : plant({ width, height, size, seed });
      field.written = written;
    }
    return true;
  }

  /** The field, and nothing left of the last one beside it. */
  function picture() {
    if (sides) context.clearRect(-sides / zoom, 0, canvas.clientWidth / zoom, field.height);
    draw(context, field, paint);
  }

  /** Called when the picture that was begun at `began` is painted. */
  function painted(began) {
    const now = performance.now();
    const took = now - began;
    late = took > LONG ? late + 1 : 0;
    free = late ? now + Math.min(took, LONGEST_REST) : 0;
    if (late < PATIENCE || !field || canvas.width <= Math.ceil(canvas.clientWidth * COARSEST)) return;
    late = 0;
    most = canvas.width * canvas.height * FEWER;
  }

  function turn(now) {
    frame = 0;
    const began = performance.now();
    if (began < free) return move();
    if (!measure()) return;
    free = Infinity;
    setTimeout(painted, 0, began); // the browser paints first
    if (still.matches) {
      // Reduce Motion: the reeds stand, and only the sun says how loud it is.
      for (let time = 0; time < 1; time += 0.1) step(field, 0.1, 0, phase);
      for (const reed of field.reeds) reed.lean = 0;
      field.level = level;
      picture();
      return;
    }
    step(field, last ? (now - last) / 1000 : 0, hears ? level : breeze(field.time), phase);
    last = now;
    picture();
    if (!isMoving(field, phase)) last = 0;
    // While no voice is heard the reeds only breathe, too slowly to need every
    // picture.
    else if (isBreathing(field, phase)) slow = setTimeout(move, 50);
    else move();
  }
  const move = () => {
    clearTimeout(slow);
    frame ||= requestAnimationFrame(turn);
  };
  function colour() {
    paint = paintOf(canvas, isLive ? ink : "--ink");
    if (!hears) paint.sun = null;
  }
  // A field that has come to rest is painted again for a window of another
  // size, and for a page of another colour.
  new ResizeObserver(() => { if (phase !== "resting") move(); }).observe(canvas);
  onColours(() => {
    if (!paint) return;
    colour();
    if (phase !== "resting") move();
  });

  return {
    /** `live` is false while the reeds already grow and the microphone still opens. */
    phase(next, live = next === "listening") {
      if (next === phase && live === isLive) return;
      if (phase === "resting") {
        // The last field is gone: a new recording starts from bare ground.
        field = null;
        last = 0;
        // What kept the computer busy may be over: a little sharper is tried again.
        most /= FEWER;
      }
      phase = next;
      isLive = live;
      colour();
      if (next !== "listening") level = 0;
      move();
    },
    /** Room beside the field, how far away it is seen from, and how dark its writing is. The page gives the canvas its size. */
    look(next) {
      if (next.sides === sides && next.zoom === zoom && next.written === written) return;
      ({ sides, zoom, written } = next);
      field = null; // planted anew: one of the same size would keep the last way of looking at it
      if (phase !== "resting") move();
    },
    level(next) {
      level = Math.min(1, Math.max(0, next || 0));
      if (still.matches && phase !== "resting") move();
    },
    /** Everything before this part of the whole is dark: it has been heard. */
    play(part) {
      field.played = part;
      move();
    },
    /** A hand at `x`, moving by `speed` points a second. */
    brush(x, speed) {
      if (!field || still.matches) return;
      brush(field, x, speed);
      move();
    },
    /** Bare ground at once, for a surface that has already left the screen. */
    clear() {
      cancelAnimationFrame(frame);
      clearTimeout(slow);
      frame = last = level = 0;
      phase = "resting";
      field = null;
      canvas.width = canvas.width; // empties it, whatever its scale is
    },
  };
}

/** Room beside the days, where the outermost reeds bend to. The page's own margin is wider. */
const SIDE = 20;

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
    field = plantDays({ words, width: canvas.clientWidth - SIDE * 2, height: canvas.clientHeight });
    if (old) {
      Object.assign(field, { grown: old.grown, chosen: old.chosen, played: old.played });
      goOn(field, old);
    }
    if (still.matches) field.grown = 1;
    paint = paintOf(canvas, "--ink");
    sharpen(canvas, context);
    context.translate(SIDE, 0);
    move();
  }
  const quiet = () => field.grown === 1 && field.reeds.every((reed) => Math.abs(reed.speed) < 0.002);

  function turn(now) {
    frame = 0;
    step(field, last ? (now - last) / 1000 : 0, 0);
    context.clearRect(-SIDE, 0, canvas.clientWidth, field.height);
    draw(context, field, paint);
    last = quiet() ? 0 : now;
    if (last) move();
  }
  const move = () => { frame ||= requestAnimationFrame(turn); };

  lay();
  const resized = new ResizeObserver(() => {
    if (canvas.clientWidth !== field.width + SIDE * 2 || canvas.clientHeight !== field.height) lay();
  });
  resized.observe(canvas);
  const settled = onColours(() => {
    paint = paintOf(canvas, "--ink");
    move();
  });
  return {
    /** The day that is read out. */
    choose(day) {
      field.chosen = day;
      move();
    },
    /** Everything before this part of the whole is dark: it has been heard. */
    play(part) {
      field.played = part;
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
      settled();
      cancelAnimationFrame(frame);
      context.clearRect(-SIDE, 0, canvas.width, canvas.height);
    },
  };
}
