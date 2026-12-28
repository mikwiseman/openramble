// The voice of one thing that was said, at the foot of its page: a button to
// hear it, a large line of reeds that plays, with the moments that were marked
// in it, and the time. A click on the line goes there, and so does a hand that
// is drawn along it.
//
// Nothing here has a clock of its own, except while the line grows: the sound
// says where it is, and at rest nothing is drawn.

import { onColours, paintOf, sharpen, still } from "../field.js";
import { drawLine, plantLine, LINE } from "../line.js";
import { app } from "./app.js";
import { clock, pill } from "./controls.js";
import { attribute, make, sign, write } from "./dom.js";
import { isPlainKey } from "./keys.mjs";
import { isRecording, lengthOf } from "./list-index.mjs";
import { FOOT, heardPart, measureLine, partUnder, picturesOf, placeOfKey } from "./said-rules.mjs";
import { hasSound, sound, voiceOf } from "./sound.js";

const GROWS = 900; // milliseconds
/** Who goes down the list with the arrow keys measures no voices on the way. */
const PASSES = 80; // milliseconds
/** Room for the last reeds, which bend beyond their feet, and over the tallest. */
const LEANS = 65;
const OVER = 8;
/** Silence, as line.js takes it. */
const SILENCE = 255;

/**
 * The line of `row`. `flags` are `{ id, at, label }`, `at` in seconds.
 * It fills the width it is given and is 152 high, less in a low window, and stands
 * higher or shorter where the Record button is over the page: see `.has-foot` in dictation.css.
 *
 *   setFlags(flags)  other moments
 *   paint(row)       the same thing said something new: how long it is
 *   close()          the page is left
 */
export function footLine(frame, row, { flags = [] } = {}) {
  const { say } = app;
  const node = make("div", { className: "foot" });
  if (!hasSound(row)) {
    node.append(make("p", { className: "foot-none" }, say.say("said.noSound")));
    return { node, setFlags() {}, paint() {}, close() {} };
  }

  const isMirrored = say.direction === "rtl";
  const play = pill({ icon: "ic-play", title: say.label("page.play"), kind: "ink", does: "play", act: () => frame.playSaid(row.id) });
  play.classList.add("foot-play");
  const canvas = make("canvas", { "aria-hidden": "true" });
  const context = canvas.getContext("2d");
  const place = make("div", { className: "foot-place", role: "slider", tabIndex: 0, "aria-label": say.say("page.field"), "aria-valuemin": 0, dataset: { does: "seek" } });
  const pins = make("div", { className: "foot-pins" });
  const room = make("div", { className: "foot-line", hidden: true }, canvas, place, pins);
  const time = make("span", { className: "foot-time" });
  node.append(play, room, time);

  let length = 0;
  const takeLength = (seconds) => {
    length = seconds || length;
    time.style.minWidth = `max(40px, ${clock(length).length}ch)`; // the line keeps its width while the time runs
  };
  takeLength(lengthOf(row));
  let wind = null; // how loud each part was
  let measure = null;
  let line = null;
  let width = 0; // of the room, as it was told last
  let sharp = 0;
  let isClosed = false;

  // ---------- where it is ----------
  /** The place under the hand, in seconds, until it lets go. */
  let held = null;
  const isIt = () => sound.id === row.id && sound.isPlaying;
  const drawn = {}; // what the line and the button show
  let drawnAt = 0;

  /** Twenty times a second while it plays, and it writes and draws only what is new. */
  function follow() {
    const at = held ?? sound.heard(row.id);
    const isPlaying = held === null && isIt();
    const part = heardPart(at, length, isPlaying || held !== null);
    if (isPlaying !== drawn.isPlaying) {
      const name = say.label(isPlaying ? "page.pause" : "page.play");
      play.replaceChildren(sign(isPlaying ? "ic-pause" : "ic-play"));
      play.title = name;
      play.setAttribute("aria-label", name);
    }
    const second = part === null ? 0 : Math.floor(Math.min(at, length));
    write(time, clock(part === null ? Math.round(length) : second));
    attribute(place, "aria-valuenow", second);
    attribute(place, "aria-valuemax", Math.round(length));
    attribute(place, "aria-valuetext", say.say("said.position", { at: clock(second), length: clock(Math.round(length)) }));
    const isLate = performance.now() - drawnAt >= 1000 / picturesOf(line?.reeds.length ?? 0, length);
    if (part !== drawn.part && (isLate || !isPlaying || drawn.part === null)) draw(part);
    drawn.isPlaying = isPlaying;
  }

  // ---------- the reeds ----------
  let began = null; // when it began to grow
  let frameOf = 0;
  let ink = null;

  function lay() {
    if (!wind || !width) return;
    measure = measureLine(wind.length, width - FOOT.tail, { isAcross: isRecording(row) });
    line = plantLine({ wind, room: (measure.count + 0.5) * LINE.gap, height: FOOT.height / measure.scale });
    // A large line has thinner reeds for the gap between them than a small one.
    for (const reed of line.reeds) reed.x *= FOOT.gap / LINE.gap;
    canvas.style.width = `${measure.width + LEANS}px`;
    place.style.width = `${measure.width}px`;
    pins.style.width = `${measure.width}px`;
    sharp = 0;
    draw(drawn.part ?? null);
  }
  function draw(part) {
    drawn.part = part;
    if (!line) return;
    drawnAt = performance.now();
    const grown = began === null ? 1 : Math.min(1, (drawnAt - began) / GROWS);
    if (sharp !== devicePixelRatio) {
      sharp = devicePixelRatio; // another size, or another screen
      sharpen(canvas, context);
    }
    ink ??= paintOf(canvas, "--ink").ink;
    const { scale } = measure;
    context.setTransform(sharp, 0, 0, sharp, 0, 0);
    context.clearRect(0, 0, measure.width + LEANS, FOOT.height + OVER);
    context.setTransform(sharp * scale, 0, 0, sharp * scale, 0, sharp * OVER);
    drawLine(context, line, { ink, played: part, grown, isStill: still.matches });
    cancelAnimationFrame(frameOf);
    if (grown < 1) frameOf = requestAnimationFrame(() => draw(drawn.part));
    else began = null;
  }

  async function listen() {
    const voice = await voiceOf(row);
    if (isClosed) return;
    if (!length) takeLength(voice.seconds);
    // On a line of stubs its places can still be found.
    wind = voice.wind.length ? voice.wind : new Array(LINE.short * 4).fill(SILENCE);
    const isNew = room.hidden;
    room.hidden = false;
    if (isNew && !still.matches) began = performance.now();
    width = room.clientWidth;
    lay();
    pin();
    follow();
  }

  // ---------- a hand, and the keyboard ----------
  const hold = (at) => {
    // Snatches of sound under a moving hand are only noise.
    if (held === null && isIt()) sound.pause();
    held = at;
    follow();
  };
  const letGo = (isHeardFrom) => {
    if (held === null) return;
    const at = held;
    held = null;
    // At the very end there is nothing left to hear.
    if (isHeardFrom && at < length - 0.05) sound.play(row, at);
    else sound.seek(row, at);
  };
  const under = (event) => partUnder(event.clientX, place.getBoundingClientRect(), isMirrored) * length;
  place.addEventListener("pointerdown", (event) => {
    if (!event.isPrimary || event.button !== 0) return;
    place.setPointerCapture(event.pointerId);
    hold(under(event));
  });
  place.addEventListener("pointermove", (event) => {
    if (held !== null && place.hasPointerCapture(event.pointerId)) hold(under(event));
  });
  place.addEventListener("pointerup", () => letGo(true));
  place.addEventListener("pointercancel", () => {
    held = null;
    follow();
  });
  let wasPlaying = false; // when a key was pressed
  place.addEventListener("keydown", (event) => {
    if (!isPlainKey(event)) return;
    if (event.key === " " || event.key === "Enter") event.repeat || frame.playSaid(row.id);
    else {
      const to = placeOfKey(event.key, held ?? sound.heard(row.id) ?? 0, length, isMirrored);
      if (to === null) return;
      wasPlaying ||= isIt();
      hold(to);
    }
    event.preventDefault();
    event.stopPropagation();
  });
  const release = () => {
    letGo(wasPlaying);
    wasPlaying = false;
  };
  place.addEventListener("keyup", release);
  place.addEventListener("blur", release);

  // ---------- the moments ----------
  function pin() {
    if (!length) return;
    pins.replaceChildren(...flags.map(({ id, at, label }) => {
      const name = say.say("said.moment", { time: clock(at) });
      const one = make("button", { type: "button", className: "foot-pin", title: label || name, "aria-label": label ? `${label}, ${name}` : name, dataset: { does: `flag-${id}` } }, make("i", { "aria-hidden": "true" }));
      one.style.insetInlineStart = `${Math.min(1, at / length) * 100}%`;
      one.addEventListener("click", () => sound.play(row, at));
      return one;
    }));
  }

  const resized = new ResizeObserver(() => {
    if (room.clientWidth === width) return;
    width = room.clientWidth;
    lay();
  });
  resized.observe(room);
  // In a low window it stands beside the Record button, which is as wide as its
  // words. Under the list that lies over the page nothing moves.
  const beside = new ResizeObserver(([{ target }]) => {
    if (!frame.shape.showsList) node.style.setProperty("--record", `${target.offsetWidth}px`);
  });
  const record = frame.host.querySelector(".record");
  if (record) beside.observe(record);
  const calm = onColours(() => {
    ink = null;
    draw(drawn.part ?? null);
  });
  const quiet = sound.on(follow);
  follow();
  let waits = setTimeout(listen, PASSES);

  return {
    node,
    setFlags(next) {
      flags = next;
      pin();
    },
    paint(next) {
      if (!next?.id || next === row) return;
      const isLonger = lengthOf(next) !== lengthOf(row);
      row = next;
      if (!isLonger) return;
      takeLength(lengthOf(row));
      clearTimeout(waits);
      waits = setTimeout(listen, 0);
    },
    close() {
      isClosed = true;
      clearTimeout(waits);
      cancelAnimationFrame(frameOf);
      resized.disconnect();
      beside.disconnect();
      calm();
      quiet();
    },
  };
}

/**
 * A page with a voice at its foot: what is said scrolls above it. `scroll` is
 * what scrollPage of controls.js gives.
 */
export const pageWithFoot = (scroll, foot) => make("div", { className: "has-foot" }, scroll, foot);
