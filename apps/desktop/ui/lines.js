// The lines that voices left in History (line.js draws them). A line is measured
// from its sound when its row comes onto the screen. What was measured stays in
// memory, and only the lines on the screen are painted.

import { onColours, paintOf, sharpen, still } from "./field.js";
import { drawLine, LINE, plantLine } from "./line.js";

const GROWS = 700; // milliseconds
/** A row that only passes by is not measured. */
const PASSES = 80; // milliseconds
/** Room for the last reeds, which bend beyond their feet. */
const LEANS = 14;

/**
 * The lines of a list that scrolls in `root`. `measure` gives the voice of a
 * dictation by its id, `{ seconds, wind }`. `heard` says how many seconds of it
 * have been heard, or null while it is at rest. `play` is asked to play it from
 * a second on.
 */
export function voiceLines({ root, measure, heard, play }) {
  const voices = new Map(); // by the id of the dictation
  const shown = new Map(); // the lines on the screen, by the element they are in
  const ids = new WeakMap(); // whose line an element holds
  const inSight = new Set(); // the elements that are on the screen
  let newest = null;

  const sight = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) (isIntersecting ? show : leave)(target);
  }, { root, rootMargin: "200px 0px" });
  new ResizeObserver(() => { for (const line of shown.values()) line.lay(); }).observe(root);
  onColours(() => { for (const line of shown.values()) line.paint(); });

  async function show(host) {
    const id = ids.get(host);
    let isNew = false;
    inSight.add(host);
    if (!voices.has(id)) {
      await new Promise((passed) => setTimeout(passed, PASSES));
      if (!inSight.has(host)) return;
      voices.set(id, await measure(id));
      isNew = newest === id;
      if (isNew) newest = null;
    }
    if (!inSight.has(host) || shown.has(host) || !voices.get(id).wind.length) return;
    shown.set(host, lineIn(host, id, isNew && !still.matches));
    shown.get(host).lay();
  }
  /** Years of lines would fill the memory with pictures. */
  function leave(host) {
    host.replaceChildren();
    inSight.delete(host);
    shown.delete(host);
    if (!host.isConnected) sight.unobserve(host);
  }

  function lineIn(host, id, isNew) {
    const voice = voices.get(id);
    const canvas = document.createElement("canvas");
    const context = canvas.getContext("2d");
    host.append(canvas);
    let line = null;
    let began = isNew ? performance.now() : null;

    function lay() {
      const room = host.clientWidth - LEANS;
      canvas.hidden = room < LINE.short * LINE.gap;
      line = plantLine({ wind: voice.wind, room });
      canvas.style.width = `${line.width + LEANS}px`;
      canvas.style.height = `${line.height}px`;
      paint();
    }
    function paint() {
      const grown = began === null ? 1 : Math.min(1, (performance.now() - began) / GROWS);
      const at = heard(id);
      sharpen(canvas, context);
      drawLine(context, line, {
        ink: paintOf(canvas, "--ink").ink,
        played: at === null ? null : at / voice.seconds,
        grown,
        isStill: still.matches,
      });
      if (grown < 1) requestAnimationFrame(paint);
      else began = null;
    }
    canvas.addEventListener("click", (event) => {
      const box = canvas.getBoundingClientRect();
      const across = getComputedStyle(canvas).direction === "rtl" ? box.right - event.clientX : event.clientX - box.left;
      play(id, Math.min(0.999, Math.max(0, across / line.width)) * voice.seconds);
    });
    return { id, lay, paint };
  }

  return {
    /** The element for the line of the dictation `id`. It says nothing to a screen reader: Play does. */
    of(id) {
      const host = document.createElement("span");
      host.className = "voice-line";
      host.setAttribute("aria-hidden", "true");
      ids.set(host, id);
      sight.observe(host);
      // A row that is drawn again has its line at once.
      if ([...shown.values()].some((line) => line.id === id)) requestAnimationFrame(() => show(host));
      return host;
    },
    /** `id` was just made: its line grows when it is first seen. */
    grows(id) { newest = id; },
    /** `id` plays, or has stopped. */
    moved(id) { for (const line of shown.values()) if (line.id === id) line.paint(); },
  };
}
