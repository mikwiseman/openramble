// What the page of a running recording says, and when. Plain values and no
// page, as in LiveRules.swift on the Mac.

/**
 * The words so far in two parts: the sentence that came last stands in ink and
 * what came before is quieter, so that the eye finds the place where words come
 * in. Only the end is read: an hour of words is not taken apart for its last ones.
 */
export function newest(text) {
  const words = text.trim();
  // A sentence ends with its mark, and maybe a quote, before a space.
  const end = /[.!?…。！？]["'”’»)\]]*\s+(?=\S)/gu;
  end.lastIndex = Math.max(0, words.length - 2000);
  let from = 0;
  for (let found = end.exec(words); found; found = end.exec(words)) from = end.lastIndex;
  return { quiet: words.slice(0, from), fresh: words.slice(from) };
}

/** What is recorded now: "microphone", or "both" with this computer's sound. One that never came is not named. */
export const soundOf = ({ kind, hearsComputer }) => (kind === "both" && hearsComputer !== false ? "both" : "microphone");
/** The computer's sound was asked for and does not arrive. */
export const isOneSided = ({ kind, hearsComputer }) => kind === "both" && hearsComputer === false;

/**
 * Whether words come while it runs. Those of a recording with the computer's
 * sound are written from the whole of it, and those of Voice Lock once it is
 * known whose they are. Covered ones are not sent.
 */
export const showsWords = ({ kind }, { isCovered, isOnlyMe }) => kind === "voice" && !isCovered && !isOnlyMe;

/** So many seconds before it ends by itself the page says so. */
export const WARNS = 60;
/** The seconds until the page has to say it: 0 is now, null never. */
export const warnsIn = ({ kind }, seconds, longest) => (kind === "voice" ? Math.max(0, longest - WARNS - seconds) : null);

/** What a recording that ended has to say, as the id of a sentence, or null. There is room for one: the first is the news. */
export function noteOf({ nothingToInsert, nothingRecognized, voiceLocked, keptApart, truncated }) {
  if (nothingToInsert) return "take.nothingToInsert";
  if (nothingRecognized) return "history.wordless";
  if (voiceLocked) return "take.voiceLocked";
  if (keptApart) return "history.keptApart";
  return truncated ? "take.truncated" : null;
}

/** Marked moments that are shown: the last few of them, the newest at the end. */
export const lastMarks = (flags, most = 6) => ({ marks: flags.slice(-most), isMore: flags.length > most });

/**
 * What the reeds do. While the microphone opens they stay as they are: bare
 * ground before the start, and after a pause the reeds that stand there.
 */
export const reedsFor = (phase) => ({ live: "listening", paused: "paused", saving: "writing" })[phase] ?? null;
