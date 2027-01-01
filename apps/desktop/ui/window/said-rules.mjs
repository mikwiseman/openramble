// What the page of a dictation shows, and when, and where a voice is in its
// line. Plain values and no page, as in SaidRules.swift on the Mac.

import { LINE } from "../line.js";
import { isRecording, isWordless } from "./list-index.mjs";

// ---------- the line at the top ----------

/** "Today, 7:14 AM", "Yesterday, 9:02 PM", and before that the date and the time. `seconds` since 1970. */
export function whenSaid(say, seconds, now = new Date()) {
  const midnight = (daysAgo) => new Date(now.getFullYear(), now.getMonth(), now.getDate() - daysAgo) / 1000;
  const isNear = seconds >= midnight(1) && seconds < midnight(-1);
  return isNear ? say.say("said.when", { day: say.dayHeading(seconds, now), time: say.time(seconds) }) : say.when(seconds);
}

/** "3 s", "31 min", "1 h 5 min". `RecordingTime.brief` on the Mac. */
export function lengthSaid(say, seconds) {
  const total = Math.max(0, Math.floor(seconds));
  const [h, min] = [Math.floor(total / 3600), Math.floor((total % 3600) / 60)];
  if (total < 60) return say.say("length.seconds", { n: total });
  if (!h) return say.say("length.minutes", { n: min });
  return min ? say.say("length.hoursAndMinutes", { h, min }) : say.say("length.hours", { n: h });
}

/** When a dictation was said and how long it took, for the line over it. */
export function lineOver(say, row, now) {
  const parts = [whenSaid(say, row.at, now)];
  if (row.seconds >= 1) parts.push(lengthSaid(say, Math.round(row.seconds)));
  return parts.join(" · ");
}

// ---------- the same words another way ----------

/** More than this many words can be read another way. */
const LONG = 25;
/** The largest words are for what is said in a breath. */
const LARGE = 140;

export const isLarge = (text) => text.length <= LARGE;
export function isLong(text) {
  const word = /\S+/g;
  for (let count = 0; count <= LONG; count += 1) if (!word.exec(text)) return false;
  return true;
}

/** What a dictation can be turned into: its name for the app, and the id of its name for the person. */
export const SHAPES = { bullets: "shape.bullets", action_items: "shape.actionItems", email: "shape.email", spec: "shape.spec", post: "shape.post" };
/** The shapes that many people ask for have a tab. */
const OFTEN = ["bullets", "action_items", "email"];
/** The words as they were said. */
export const AS_SAID = "said";

/**
 * The tabs over a dictation, none over a short one. One that has a shape keeps
 * them, or there would be no way back to its words. The shapes that few people
 * ask for wait in the menu beside them, and the one that is shown has a tab
 * like any other.
 */
export function tabsOver(text, shape = null) {
  if (!shape && !isLong(text)) return [];
  return [AS_SAID, ...Object.keys(SHAPES).filter((one) => OFTEN.includes(one) || one === shape)];
}
/** The shapes that have no tab. */
export const shapesLeft = (shape = null) => Object.keys(SHAPES).filter((one) => !OFTEN.includes(one) && one !== shape);

// ---------- what is on the page ----------

/** Whether a dictation can still be continued at `now`, in seconds since 1970. */
export const canContinue = (row, now) => Boolean(row.text.trim()) && !row.voiceLockSuppressed && row.continueUntil > now;

/**
 * What stands where the words are:
 *
 *   words         as they were said: each can be put right
 *   shaped        turned into something else
 *   wordless      nothing was recognized: it can be tried again
 *   locked        only sound, waiting for permission to transcribe everyone
 *   writing       it is being tried again
 *   anotherVoice  Voice Lock heard somebody else: covered until it is asked for
 *   theirWords    and then only to be read
 */
export function stateOf(row, { shape = null, isTryingAgain = false, isUncovered = false } = {}) {
  if (!row.text.trim()) {
    if (isTryingAgain) return "writing";
    return row.voiceLockSuppressed ? "locked" : "wordless";
  }
  if (row.voiceLockSuppressed) return isUncovered ? "theirWords" : "anotherVoice";
  return shape ? "shaped" : "words";
}

// ---------- several of them ----------

/** What is still chosen: in the library, and, where the list tells its `order`, still in the list. */
export function stillChosen(ids, rowOf, order = null) {
  const seen = order && new Set(order);
  return ids.filter((id) => rowOf(id) && (!seen || seen.has(id)));
}
/** Whether there are words to copy: the same dictations as `copySaid` of frame.js takes. */
export const canCopy = (row) => !isRecording(row) && !isWordless(row) && !row.voiceLockSuppressed;

// ---------- the words, and when each was said ----------

/** The words of a text, each where it stands: `{ start, end }`, with the marks around it. */
export const wordsOf = (text) => Array.from(text.matchAll(/\P{White_Space}+/gu), ({ 0: word, index }) => ({ start: index, end: index + word.length }));

/** The word at the letter `offset`, or the one before the space it falls on; -1 before the first. */
export function wordNear(words, offset) {
  let low = 0;
  for (let high = words.length; low < high;) {
    const middle = (low + high) >> 1;
    if (words[middle].start <= offset) low = middle + 1;
    else high = middle;
  }
  return low - 1;
}

/** A word without the marks around it. */
export const bare = (word) => word.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "");
const lettersOf = (word) => Math.max(1, [...bare(word)].length);

/**
 * How much of a dictation was said before each of its words, 0 to 1. Nobody
 * keeps the time of a word, so it is reckoned by its share of the letters, as
 * `momentOfWord` in ui/moments.mjs does.
 */
export function sharesOf(text, words) {
  const shares = new Float64Array(words.length);
  let all = 0;
  words.forEach(({ start, end }, at) => {
    shares[at] = all;
    all += lettersOf(text.slice(start, end));
  });
  return all ? shares.map((before) => before / all) : shares;
}

/** How many words have been begun when `share` of the sound was heard. */
export function heardOf(shares, share) {
  let low = 0;
  for (let high = shares.length; low < high;) {
    const middle = (low + high) >> 1;
    if (shares[middle] <= share) low = middle + 1;
    else high = middle;
  }
  return low;
}

/** The next word that has a letter or a number in it, from `at` on or, with `by` -1, back. Without one, -1. */
export function wordFrom(text, words, at, by = 1) {
  for (; at >= 0 && at < words.length; at += by) if (bare(text.slice(words[at].start, words[at].end))) return at;
  return -1;
}

// ---------- the line of a voice ----------

/** The large line at the foot of a page, in points. `LineMeasure` on the Mac. */
export const FOOT = {
  height: 92,
  /** Room after the last reed, which bends that way. */
  tail: 24,
  /** Between two reeds before the line is made larger: at this distance they are as thick for their gap as in the design. */
  gap: 3.9,
  /** Reeds closer than this are no longer told apart. */
  closest: 5,
  /** A few seconds are a short line, and not a wide one of thick reeds. The line of a recording goes across the page. */
  widest: 9,
  widestAcross: 14,
};

/** How a line of `parts` reeds stands in `room`: how many of them, how much larger than in the list, and how wide. */
export function measureLine(parts, room, { isAcross = false } = {}) {
  const most = Math.max(LINE.short, Math.floor(room / FOOT.closest));
  const count = Math.max(1, Math.min(parts, most));
  const gap = Math.min(isAcross ? FOOT.widestAcross : FOOT.widest, Math.max(1, room) / count);
  return { count, scale: gap / FOOT.gap, width: gap * count };
}

/**
 * The part of a voice that was heard, 0 to 1, when it is `at` seconds in it.
 * Nothing at rest: before the start and after the end the line is whole.
 */
export function heardPart(at, length, isPlaying) {
  if (at === null || !(length > 0) || !(isPlaying || (at > 0 && at < length - 0.05))) return null;
  return Math.min(1, Math.max(0, at / length));
}

/** Pictures a second while it plays: enough that a gust never jumps from one reed to the next, and few where an hour goes by. */
export const picturesOf = (reeds, length) => Math.min(30, Math.max(4, length > 0 ? (reeds / length) * 12 : 30));

/** The part of a line under a hand at `x`. Where reading begins at the right, so does the line. */
export function partUnder(x, { left, width }, isMirrored) {
  if (!(width > 0)) return 0;
  const along = isMirrored ? left + width - x : x - left;
  return Math.min(1, Math.max(0, along / width));
}

/** So many seconds an arrow key goes. */
const SKIP = 5;
/** Where a key takes the voice from `at`, in seconds, or null for a key that is not for it. */
export function placeOfKey(key, at, length, isMirrored) {
  const by = { ArrowUp: SKIP, ArrowDown: -SKIP, ArrowRight: isMirrored ? -SKIP : SKIP, ArrowLeft: isMirrored ? SKIP : -SKIP, PageUp: SKIP * 6, PageDown: -SKIP * 6 }[key];
  if (key === "Home") return 0;
  if (key === "End") return length;
  return by === undefined ? null : Math.min(length, Math.max(0, at + by));
}
