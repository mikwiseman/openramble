// The first run's rules, kept out of the page so every one is tested
// (tests/onboarding.test.mjs) rather than discovered on a live screen.
//
// Three screens, one idea each:
//   1. welcome — what Ramble is, and "Get started" starts both downloads.
//   2. voice   — teach Ramble your voice (skippable with "Not now") while the
//                speech model downloads quietly at the bottom.
//   3. try     — a real dictation into a real field, key selector, and "Done".
//
// Nothing here holds a sentence. Every answer is an id in the language
// tables, so the page says it in the language in use.
//
// The conditions every rule reads, in one value:
//
//   microphone      "ready", "off" (Windows' privacy switch), "missing"
//                   (no input device), or null while it is being asked
//   keyBlocked      this session cannot notice the dictation key (Wayland)
//   model           the model report, and whether a download is running:
//                   { ready, previousReady, problem, downloading, downloadBytes }
//   phase           where a dictation is: "idle", "listening", "writing",
//                   "noMicrophone", "microphonePermission", "waiting"
//   trialSucceeded  a real dictation left words in the try-out
//   isReplay        opened again from Settings, to look

export const STEPS = ["welcome", "voice", "try"];

const index = (step) => STEPS.indexOf(step);

/** A dictation is running: the person is holding the key, or the words are being written. */
const busy = (c) => c.phase === "listening" || c.phase === "writing";

/** Voice v4 still dictates while v5 downloads, so nothing waits for v5. */
export const modelUsable = (model) => Boolean(model.ready || model.previousReady);

/**
 * Where the first run opens. Resumes on the exact saved screen after a
 * relaunch (for example after quitting mid-download or signing into X11).
 */
export function openingStep({ savedStep, started } = {}) {
  if (STEPS.includes(savedStep)) return savedStep;
  return started ? "voice" : "welcome";
}

/** Whether pressing "Get started" on screen 1 starts the combined download. */
export function downloadsOnStart(c) {
  return !c.keyBlocked && !c.model.ready && !c.model.downloading && c.model.downloadBytes > 0;
}

/** Whether screen 1 must surface an inline microphone fix before proceeding. */
export function welcomeMicrophoneIssue(c) {
  if (c.microphone === "off") return "off";
  if (c.microphone === "missing") return "missing";
  return null;
}

/**
 * The primary action for each screen:
 * - welcome: "Get started" (or fix microphone when off/missing)
 * - voice:   "Start" (the ring's action; footer holds Back and "Not now")
 * - try:     "Done"
 */
export function primary(step, c) {
  switch (step) {
    case "welcome":
      if (c.microphone === "off") return { id: "setup.openSettings" };
      if (c.microphone === "missing") return { id: "voice.retry" };
      return { id: "wizard.getStarted" };
    case "voice":
      return { id: "teach.start" };
    case "try":
    default:
      return { id: "wizard.done" };
  }
}

/** Why the primary button is disabled, or null when pressing it does something. */
export function buttonReason(step, c) {
  if (busy(c)) return "wizard.busy";
  return null;
}

/**
 * The line under the Welcome primary button: "One {size} download. No account."
 * Shown only on Welcome when a download will start and no mic problem blocks it.
 */
export function footnote(step, c) {
  if (step === "welcome" && !welcomeMicrophoneIssue(c) && downloadsOnStart(c)) {
    return { id: "wizard.downloadNote", size: c.model.downloadBytes };
  }
  return null;
}

/**
 * The quiet download status line shown at the bottom of screens 2 and 3
 * (and on screen 1 if a download already failed or is running). After a
 * download that was cancelled, or cut off when Ramble was closed, it offers
 * the download again.
 */
export function downloadLine(c, step) {
  if (c.model.downloading) return { kind: "downloading", id: "voice.downloading" };
  if (c.model.problem) return { kind: "problem", id: "voice.retry" };
  if (step !== "welcome" && !modelUsable(c.model) && downloadsOnStart(c)) return { kind: "missing", id: "voice.download" };
  return null;
}

/**
 * Can the person move from `from` to `to`? Always blocked while a live
 * dictation is running. Back is always allowed; forward is always allowed
 * because Voice Lock is skippable and Try it never traps the person.
 */
export function canJump(from, to, c) {
  if (busy(c) || from === to) return false;
  return STEPS.includes(from) && STEPS.includes(to);
}

/** Words in the try-out count when a real dictation put them there, not the keyboard. */
export function trialSucceeded({ heardTake, text }) {
  return heardTake && text.trim().length > 0;
}

/** What the try-out pad shows above the words: a sign, and its label. Live state first. */
export function trialShows({ phase, succeeded }) {
  switch (phase) {
    case "listening":
      return { sign: "listening", label: "take.listening" };
    case "writing":
      return { sign: "writing", label: "take.writing" };
    case "noMicrophone":
      return { sign: "need", label: "take.noMicrophone" };
    case "microphonePermission":
      return { sign: "need", label: "take.microphonePermission" };
    case "waiting":
      return { sign: "need", label: "take.notPasted" };
    default:
      return succeeded ? { sign: "done", label: "ready.title" } : { sign: null, label: "try.label" };
  }
}

/** Notices shown on Screen 3 (excluding notice.noKey, which gets its own Wayland card). */
export function tryNotices(notices) {
  return notices.filter((notice) => notice !== "notice.noKey" && !notice.endsWith("Damaged"));
}

/** Step index (1-based) for screen readers and counters ("2 of 3"). */
export function stepNumber(step) {
  const at = index(step);
  return at >= 0 ? at + 1 : 1;
}
