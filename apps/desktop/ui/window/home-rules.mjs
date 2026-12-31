// What Home says and where its days stand. Plain values and no page, as in
// HomeRules.swift on the Mac.

import { clamp, ease, random } from "../reeds.js";
import { begun } from "./list-index.mjs";
import { lengthSaid } from "./said-rules.mjs";
import { asked } from "./welcome-rules.mjs";

// ---------- the sentence ----------

const SLOT = /\{([A-Za-z]+)\}/;
/** The spaces that a line may break at: not the one that holds a French "!" to its word. */
const BREAKS = /[^\S\u00A0\u202F]+/u;

/**
 * A translated sentence as words, each of them a list of `{ text }` and
 * `{ slot }`, the name of a control. What stands between two spaces is one
 * word, "{who}." too, so a full stop never begins a line. Every language puts
 * the controls where it needs them.
 */
export function sentenceWords(template) {
  return template
    .replace(/[\u200E\u200F]/gu, "") // the page knows which way it runs
    .split(BREAKS)
    .filter(Boolean)
    .map((word) => word.split(SLOT).map((piece, at) => (at % 2 ? { slot: piece } : { text: piece })).filter((part) => part.slot || part.text));
}

/** `name` with a capital letter, for where it begins a sentence or stands alone. */
export const capital = (name, locale) => name.charAt(0).toLocaleUpperCase(locale) + name.slice(1);

// ---------- a dictation that runs ----------

/** The microphone is open, or about to be. */
export const isOpen = (phase) => ["starting", "listening", "handsFree"].includes(phase);
/** From the key to the words. */
export const isTaking = (phase) => isOpen(phase) || phase === "writing";

/** Whether the drawn key is down: under the mouse, as the real one, or because the app listens to a held one. */
export const isKeyDown = ({ phase, isPressed = false, isHeld = false, isHandsFree = false }) => isPressed || isHeld || (isOpen(phase) && !isHandsFree);

/** What the mouse does with the key. Held for so long, it is the real key; let go before, it opens the keys to choose from. */
export const HOLD = 220; // milliseconds

export function capPress() {
  let stage = "up"; // up, waiting, talking, or spent: down with nothing more to do
  return {
    get isDown() {
      return stage !== "up";
    },
    get isTalking() {
      return stage === "talking";
    },
    /** `isBusy`: something is being said already, and the mouse changes nothing about it. */
    down(isBusy) {
      stage = isBusy ? "spent" : "waiting";
    },
    heldLongEnough() {
      if (stage !== "waiting") return null;
      stage = "talking";
      return "start";
    },
    up() {
      const was = stage;
      stage = "up";
      return { waiting: "choose", talking: "stop" }[was] ?? null;
    },
    /** The mouse was taken away, or the page was: the microphone does not stay open behind it. */
    gone() {
      const was = stage;
      stage = "up";
      return was === "talking" ? "stop" : null;
    },
  };
}

/**
 * The lines under the sentence, `{ id, values, isProblem }`. While somebody
 * speaks it is how that ends. Otherwise it is where the words land, or what is
 * true instead: a system that lets no app type, one that reports only presses,
 * a microphone that is gone.
 */
export function underSentence({ phase, isHandsFree, hasKey, key, notices, isMicrophoneGone, learned = null }) {
  if (phase === "writing") return [{ id: "take.writing" }];
  const pressesOnly = notices.includes("notice.toggleOnly");
  if (isTaking(phase)) return [isHandsFree || pressesOnly ? { id: "home.pressAgain", values: { key } } : { id: "home.letGo" }];
  const lines = [];
  if (isMicrophoneGone) lines.push({ id: "settings.microphoneMissing", isProblem: true });
  // What the desktop has to ask stands on the card.
  if (asked(notices)) return lines;
  if (!hasKey) lines.push({ id: "notice.noKey", isProblem: true });
  else {
    const limits = ["notice.toggleOnly", "notice.clipboardOnly"].filter((one) => notices.includes(one));
    if (limits.length) lines.push(...limits.map((id) => ({ id })));
    else if (!isMicrophoneGone) lines.push({ id: "home.landing" });
  }
  if (learned !== null) lines.push({ id: "voiceLock.learning", values: { learned: String(learned) } });
  return lines;
}

/** As many words as an eye takes in at once. */
const FRESH = 9;
/** Only the last lines have room. A long dictation loses its start so many letters at a time, or its lines would break anew with every word. */
const PAGE = 600;

/** The end of what is being said: the newest words, and those before them. */
export function liveTail(text, page = PAGE) {
  let recent = text;
  const over = text.length - 2 * page;
  if (over > 0) {
    recent = text.slice(Math.ceil(over / page) * page);
    const space = recent.search(/\s/u);
    if (space >= 0) recent = recent.slice(space + 1);
  }
  const words = [...recent.matchAll(/\S+/gu)];
  const from = words.length > FRESH ? words.at(-FRESH).index : 0;
  return { quiet: recent.slice(0, from), fresh: recent.slice(from) };
}

// ---------- who is heard ----------

/** What can be said about the voice Ramble was taught, as `{ id, values }`, or null while there is nothing. */
export function aboutVoice({ enabled, modelReady, profileReady, unreadable, enrolledSeconds }, isComing, bytes) {
  if (!modelReady) return isComing ? { id: "voiceLock.gettingReady" } : { id: "voiceLock.modelMissing", bytes };
  if (unreadable) return { id: "voiceLock.unreadable" };
  if (profileReady) return { id: "voiceLock.known" };
  return enabled ? { id: "voiceLock.learning", values: { learned: String(Math.floor(enrolledSeconds || 0)) } } : null;
}
/** Whether "Only me" needs a lesson first: the page for that also gets the small model that tells voices apart. */
export const needsLesson = ({ modelReady, profileReady, unreadable }) => !modelReady || !profileReady || unreadable;

// ---------- the numbers ----------

/** "3 h 44 min saved over typing · 12 days in a row". What is still nothing is not said. */
export function facts(say, { minutesSaved, daysInARow }) {
  const all = [];
  if (minutesSaved >= 1) all.push(say.say("home.savedOver", { time: lengthSaid(say, minutesSaved * 60) }));
  // The system writes the days, so every language has its own plural.
  if (daysInARow > 1) all.push(say.say("home.inARow", { days: say.number(daysInARow, { style: "unit", unit: "day", unitDisplay: "long" }) }));
  return all.join(" · ");
}

/** The day, as YYYYMMDD. */
export const dayOf = (date) => date.getFullYear() * 10000 + (date.getMonth() + 1) * 100 + date.getDate();
/** What leads to a day in the field, which `date` is in: the newest thing that was said on it, or nothing where all of it was deleted. */
export function saidOn(date, rows) {
  const midnight = (after) => new Date(date.getFullYear(), date.getMonth(), date.getDate() + after) / 1000;
  const [from, to] = [midnight(0), midnight(1)];
  let newest = null;
  for (const row of rows) {
    const at = begun(row);
    if (at >= from && at < to && (!newest || at > begun(newest))) newest = row;
  }
  return newest?.id ?? null;
}

/**
 * How deep each day bends: by the words said in one breath, against the middle
 * one of all these days. 0 a day without words, 1 nobody reaches. `days` are
 * `{ words, takes }`, as in the picture of the year (`YearDay.winds`).
 */
export function winds(days) {
  const breath = ({ words, takes }) => words / Math.max(1, takes);
  const breaths = days.filter(({ words }) => words > 0).map(breath).sort((one, two) => one - two);
  const usual = breaths[Math.floor(breaths.length / 2)] ?? 1;
  return days.map((day) => (day.words > 0 ? (breath(day) / (breath(day) + usual)) ** 2 : 0));
}
/** The winds of the last `count` days. Before the year begins nothing was said. */
export function lastWinds(year, count) {
  const known = winds(year).slice(-count);
  return [...Array(count - known.length).fill(0), ...known];
}

/** Before the first dictation: the four weeks that it will be shown in. */
export const BARE = Array(28).fill(0);

/**
 * One reed for each day of `words`, the taller the more was said, and bent as
 * `bends` say. They stand between `side` and `width - side`, and the last ones
 * reach no further than the picture goes. A day without words is a stub.
 */
export function plantField({ words, bends = [], width, height, side, seed = 7 }) {
  const next = random(seed);
  const best = Math.max(1, ...words);
  const gap = (width - side * 2) / Math.max(1, words.length);
  return words.map((count, day) => {
    const [stiff, own] = [60 * (0.85 + 0.3 * next()), next()];
    const x = side + (day + 0.5) * gap;
    if (!count) return { x, tall: 5, rest: 0, width: clamp(gap * 0.2, 1.2, 2.4), ink: 0.35, stiff, words: 0 };
    const much = Math.sqrt(count / best);
    const tall = height * (0.1 + 0.76 * much);
    const lean = 0.1 + 0.6 * (bends[day] ?? 0) + (own - 0.5) * 0.12;
    return { x, tall, rest: Math.min(lean, Math.asin(clamp((width - 6 - x) / tall, 0, 1))), width: clamp(gap * (0.22 + 0.16 * much), 1.6, 6.5), ink: 0.42 + 0.5 * much, stiff, words: count };
  });
}

/** How far a reed is up when `grown`, 0...1, of the time is over: the first day goes first. `at` is its place, 0...1. */
export const isUp = (grown, at) => ease(clamp((grown * 1.25 - at) * 4, 0, 1));

// ---------- the picture of a year ----------

/** So much stays free beside it for the numbers in words. */
const BESIDE = 200;
/** The largest sheet of paper, four wide and five high, that has room in `width` and `height`. */
export function paperSize(width, height) {
  const high = Math.max(0, Math.min(height, ((width - BESIDE) * 5) / 4));
  return { width: Math.round((high * 4) / 5), height: Math.round(high) };
}
