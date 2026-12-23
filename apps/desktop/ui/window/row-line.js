// The small line of a voice in a row of the list: how long and how loud it was.
// It is measured when its row has stood on the screen for a moment, and painted
// once. Only the line of a dictation that has just been made grows, once.

import { onColours, paintOf, sharpen, still } from "../field.js";
import { drawLine, plantLine, reedsIn } from "../line.js";
import { make } from "./dom.js";
import { hasSound, voiceOf } from "./sound.js";
import { lengthOf } from "./list-index.mjs";

/** A row that only passes by is not measured. */
const PASSES = 80; // milliseconds
const HEIGHT = 17;
const GAP = 3;
/** The most reeds a row has room for, and the share of the reeds of the large line. */
const MOST = 34;
/** And beside the moment that a search found. */
const MOST_BESIDE = 22;
const SHARE = 0.36;
/** Room for the last reeds, which bend beyond their feet. */
const LEANS = 10;
const GROWS = 900; // milliseconds
/** When each of the new ones began to grow. Its row can be drawn again, and it does not grow twice. */
const began = new Map();

const painted = new Set();
/** The page is asked for its colours once, and not for every row. */
let ink = null;
onColours(() => {
  ink = null;
  for (const line of painted) line.paint();
});

/**
 * The line of `row`, and `line.close()` for when its row leaves the screen.
 * `isBeside`: a moment stands before it. `grows`: it has just been made.
 */
export function rowLine(row, { isBeside = false, grows = false } = {}) {
  const canvas = make("canvas", { className: "row-line", "aria-hidden": "true" });
  let planted = null;
  let isClosed = false;
  let frame = 0;
  const line = {
    node: canvas,
    paint() {
      if (!planted || !canvas.isConnected) return;
      const context = canvas.getContext("2d");
      sharpen(canvas, context);
      ink ??= paintOf(canvas, "--ink").ink;
      const grown = grows ? Math.min(1, (performance.now() - began.get(row.id)) / GROWS) : 1;
      drawLine(context, planted, { ink, grown, isStill: grown === 1 });
      cancelAnimationFrame(frame);
      if (grown < 1) frame = requestAnimationFrame(line.paint);
    },
    close() {
      isClosed = true;
      cancelAnimationFrame(frame);
      painted.delete(line);
    },
  };
  if (hasSound(row)) {
    setTimeout(async () => {
      if (isClosed) return;
      const { seconds, wind } = await voiceOf(row);
      if (isClosed || !wind.length) return;
      const reeds = Math.max(6, Math.min(isBeside ? MOST_BESIDE : MOST, Math.round(reedsIn(seconds || lengthOf(row)) * SHARE)));
      planted = plantLine({ wind, room: reeds * GAP, height: HEIGHT });
      canvas.style.width = `${planted.width + LEANS}px`;
      painted.add(line);
      grows &&= !still.matches;
      if (grows && !began.has(row.id)) began.set(row.id, performance.now());
      line.paint();
    }, PASSES);
  }
  return line;
}
