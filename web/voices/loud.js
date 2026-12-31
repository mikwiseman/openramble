// How loud it is: the voice, the room and the music. Pure numbers in, a word
// out. Loudness is in dB, 0 for the loudest a microphone can say.

/** Loudness is measured over so many seconds. */
export const FRAME = 0.05;
/** Below this a microphone gives nothing at all: it is switched off. */
export const SILENT = -95;
/** From here on a sample has hit the end of the scale, 1. */
export const EDGE = 0.999;

export function decibels(power) {
  return power > 0 ? Math.max(-120, 10 * Math.log10(power)) : -120;
}

/** The value that `part` of all values stay under. */
export function percentile(values, part) {
  if (!values.length) return -120;
  const sorted = [...values].sort((one, two) => one - two);
  return sorted[Math.min(sorted.length - 1, Math.floor(part * sorted.length))];
}

/** Loudness of a stretch of frames as an ear adds it up. */
export function mean(levels) {
  if (!levels.length) return -120;
  return decibels(levels.reduce((sum, level) => sum + 10 ** (level / 10), 0) / levels.length);
}

/**
 * What a take holds: how loud its loud frames are (the voice), how loud its
 * quiet ones (everything else), and for how many seconds somebody speaks.
 */
export function measure(levels) {
  const voice = percentile(levels, 0.9);
  const room = percentile(levels, 0.1);
  const line = Math.max(room + 8, voice - 20);
  return { voice, room, spoken: levels.filter((level) => level >= line).length * FRAME };
}

/**
 * The fewest seconds of voice in which `text` can be read aloud. Most people
 * read 15 letters a second, and nobody 32.
 */
const fastest = (text) => text.length / 32;

/**
 * Whether a take read in quiet is one: "silent", "little", "close" or null.
 * `peaks` is the part of its samples that hit the end of the scale.
 */
export function trouble({ levels, peaks, text }) {
  const { voice, room, spoken } = measure(levels);
  if (voice <= SILENT) return "silent";
  if (peaks > 0.001) return "close";
  if (voice - room < 6 || spoken < fastest(text)) return "little";
  return null;
}
