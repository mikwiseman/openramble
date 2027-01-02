// The prompt names say which question was on the page. The take has its own
// random id, as every recording does.
import { FRAME, percentile } from "../loud.js";

export function stepsOf(words, language) {
  return [
    ...words.talks.map((one) => ({ kind: "talk", prompt: one.id, tone: one.kind, text: one[language] })),
    ...words.sentences[language].flatMap((text, at) => words.faces.map(({ id }) => ({
      kind: "face", prompt: `sentence-${at + 1}`, face: id, text,
    }))),
  ].map((step, at) => ({ ...step, at }));
}

export const FULL = 40;
export const LIMIT = FULL + 10;

/** A third of a second at least 8 dB below the voice, or a quiet room. */
export function ends({ seconds, levels }) {
  if (seconds < FULL) return false;
  if (seconds >= LIMIT) return true;
  const quiet = Math.max(-52, percentile(levels, 0.9) - 8);
  return levels.slice(-Math.round(0.35 / FRAME)).every((level) => level <= quiet);
}
