// How the teaching of a voice goes. Plain values and no page, as in
// VoiceRules.swift on the Mac: the app says what it heard, `hear` keeps what
// follows from it, and `stageOf` and `leadOf` say what the page shows.

/**
 * What is read aloud, one after another. The first two are written in the
 * café. The model knows all their words; it was never taught the name Ramble.
 */
export const LINES = ["teach.line3", "teach.line4", "teach.line1", "teach.line2"];
/** So much sound is taken from the microphone at once and judged. */
export const SECONDS_FOR_LINE = 3.5;
/** Under this it is the room and not a voice. */
export const VOICE = 0.08;
/** So long after a line was read nothing came of it: it is read once more. */
const PATIENCE = 1;

/** What can be done so that it goes on, by what the app says was wrong. */
export const ADVICE = {
  tooQuiet: "teach.tooQuiet",
  tooNoisy: "teach.tooNoisy",
  anotherVoice: "teach.anotherVoice",
  silence: "teach.silence",
};

/**
 * A lesson before its start. It goes on where the last one stopped, or from
 * nothing where a voice is known: that one stays until the new one is whole.
 *
 * `phase` is idle, starting, listening, stopped (and `problem` says why) or taught.
 */
export function fresh({ profileReady, unreadable, enrolledSeconds, requiredSeconds } = {}) {
  const required = requiredSeconds || 12;
  return {
    phase: "idle",
    required,
    enrolled: profileReady || unreadable ? 0 : Math.min(required, enrolledSeconds || 0),
    line: 0,
    advice: null,
    problem: null,
    spoken: 0, // seconds of voice since the line began
    last: null,
  };
}

/** The lesson after what the app heard at `at`, in seconds. */
export function hear(lesson, event, at) {
  const enrolled = Math.min(lesson.required, event.enrolledSeconds ?? lesson.enrolled);
  // Both come with the microphone closed.
  if (event.problem) return { ...lesson, phase: "stopped", problem: event.problem, advice: null, spoken: 0, last: null };
  if (event.done) return { ...lesson, phase: "taught", enrolled: lesson.required, advice: null, spoken: 0, last: null };
  let { line, advice, spoken } = lesson;
  if (event.accepted) [line, advice, spoken] = [(line + 1) % LINES.length, null, 0];
  else if (event.rejection in ADVICE) [advice, spoken] = [event.rejection, 0];
  else {
    const isVoice = event.level > VOICE;
    // The other advice stays until a line was good: it must not flicker.
    if (isVoice && advice === "silence") advice = null;
    if (isVoice && lesson.last !== null) spoken += Math.min(0.2, Math.max(0, at - lesson.last));
    if (spoken > SECONDS_FOR_LINE + PATIENCE) spoken = 0;
  }
  return { ...lesson, phase: "listening", enrolled, line, advice, spoken, last: at };
}

/** How many words of a line of `count` were read. Nobody knows the words here, only that somebody speaks. */
export const wordsRead = ({ spoken }, count) => Math.min(count, Math.floor((count * spoken) / SECONDS_FOR_LINE));

export const countWords = (line) => line.split(/\s+/).filter(Boolean).length;

/** A line cut where the voice is: what was read, and the rest. */
export function parted(line, words) {
  if (words <= 0) return ["", line];
  let left = words;
  for (const word of line.matchAll(/\S+/g)) {
    left -= 1;
    if (left === 0) return [line.slice(0, word.index + word[0].length), line.slice(word.index + word[0].length)];
  }
  return [line, ""];
}

/**
 * What the page shows: the phase of the lesson, and before it
 *
 *   needsModel   the small model that tells voices apart is not here
 *   getting      it is on its way
 *   ready        a press starts
 *
 * `isKnown`: the voice was taught before, and only the model was missing.
 */
export function stageOf(lesson, { modelReady, isComing, isKnown }) {
  if (lesson.phase !== "idle") return lesson.phase;
  if (!modelReady) return isComing ? "getting" : "needsModel";
  return isKnown ? "taught" : "ready";
}

/** The microphone is open. Red is shown only then. */
export const isListening = (stage) => stage === "listening";

/**
 * What was just read can be heard once more in a café, with a stranger beside
 * the person, to see what the voice is good for. It needs the speech model,
 * and a language that this one understands.
 */
export const canVisitCafe = ({ stage, wasRead, canWrite, language }) => stage === "taught" && wasRead && canWrite && language !== "he";

/**
 * What stands under the café's own text: the sentence over it and the text
 * written without the voice. Nothing where that is word for word the same.
 */
export function withoutVoice({ withVoice, without }) {
  const words = (text) => text.toLowerCase().match(/[\p{L}\p{N}]+/gu)?.join(" ") ?? "";
  if (!words(without)) return { id: "cafe.nothing", text: "" };
  return words(without) === words(withVoice) ? null : { id: "cafe.without", text: without };
}

/** The sentence over the line: what to do, what went wrong, or that it is done. */
export function leadOf(stage, lesson, cafe = null) {
  if (stage === "stopped") return lesson.problem;
  if (stage === "listening" && lesson.advice) return { id: ADVICE[lesson.advice] };
  return { id: stage !== "taught" ? "teach.lead" : cafe ? "cafe.lead" : "teach.known" };
}
/** Every sentence that can stand there while it goes on: the page keeps room for the longest, so nothing under it moves. */
export const LEADS = ["teach.lead", "teach.known", "cafe.lead", ...Object.values(ADVICE)];

/**
 * What a screen reader is told, and only with the microphone closed: what is
 * spoken while it listens would be learned as the voice.
 */
export const isSaid = (stage) => stage === "taught" || stage === "stopped";
