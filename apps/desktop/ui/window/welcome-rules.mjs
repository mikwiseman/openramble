// The first run: when the window opens on it, what Ramble needs, and where each
// of these things stands. Plain values and no page, as in WelcomeRules.swift
// and FirstRun.swift on the Mac. A sentence is the id of its words, or
// `{ id, with }`.

/** What is remembered between two starts: the first run is over. */
export const DONE = "openramble.onboardingDone";
/** What a first run of several screens remembered. Nothing asks for it any more, and it goes when the first run is over. */
export const FORMER = ["openramble.onboardingStarted", "openramble.onboardingStep"];

/** An older model writes while the new one is on its way, so nothing waits for that. */
export const canDictate = (model) => Boolean(model.ready || model.previousReady);

/** Whoever has said something with Ramble is past the first run, also when its setup was left half way. */
export const hasSaid = ({ dictations = 0, recordings = 0, counted = 0 }) => dictations > 0 || recordings > 0 || counted > 0;

/** It plays once, on any computer that can dictate or be told how. */
export const isFirstRun = ({ isDone, model, hotkey, keyBlocked, ...said }) =>
  !isDone && !hasSaid(said) && !model.previousReady && Boolean(hotkey || keyBlocked);

/** And again at a start, while there is no speech model and nothing was ever said. */
export const begins = (now) => isFirstRun(now) || (now.isDone && !hasSaid(now) && Boolean(now.hotkey) && !canDictate(now.model));

// ---------- the three things ----------

/** `act` is what a press does: "settings", "again", or nothing where all is well. */
export function microphoneStep(microphone) {
  switch (microphone) {
    case "off":
      return { hint: "setup.micOffText", isDone: false, act: "settings" };
    case "missing":
      return { hint: "setup.micMissingText", isDone: false, act: "again" };
    default:
      return { hint: null, isDone: true, act: null };
  }
}

/** Limits of this computer that concern the key and what is typed with it. */
const ABOUT_THE_KEY = ["notice.toggleOnly", "notice.clipboardOnly"];

/** What a Wayland desktop has to ask the person, the first that is open. */
export const asked = (notices) => ["notice.askKeys", "notice.askTyping"].find((notice) => notices.includes(notice)) ?? null;

/** Where a desktop can ask for the key, that is what a press does: "ask". Where none can be had there is only how to get one: `steps`. */
export function keyStep({ hotkey, notices }) {
  const notes = notices.filter((notice) => ABOUT_THE_KEY.includes(notice));
  if (asked(notices)) return { hint: asked(notices), isDone: false, act: "ask", steps: [], notes };
  if (notices.includes("notice.noKey") || !hotkey) {
    return { hint: "notice.noKey", isDone: false, steps: ["setup.keyStep1", "setup.keyStep2", "setup.keyStep3", "setup.keyStep4"], notes: [] };
  }
  if (notices.includes("notice.keyStopped")) return { hint: "notice.keyStopped", isDone: false, steps: [], notes };
  return { hint: "try.how", isDone: true, steps: [], notes };
}

/** `act` is "get", "again" or "cancel". `share` is how much of a download is here, 0...1, or null without one. */
export function modelStep({ model, download, notices = [], language = "en" }) {
  const notes = [
    // The optional Hebrew files are separate from this download.
    language === "he" && !model.ready && "language.hebrew",
    notices.includes("notice.slowProcessor") && "notice.slowProcessor",
  ].filter(Boolean);
  if (download) {
    const share = download.total ? Math.min(1, download.received / download.total) : 0;
    return { hint: download.isStalled ? "voice.stalledProgress" : "welcome.modelShare", isDone: false, act: "cancel", share, notes };
  }
  if (model.ready) return { hint: "welcome.modelHere", isDone: true, act: null, share: null, notes };
  if (model.problem) return { hint: model.detail ?? "voice.missing", isDone: false, act: "again", share: null, notes };
  return { hint: model.previousReady ? "voice.previousReady" : "welcome.modelNote", isDone: false, act: "get", share: null, notes };
}

/** Limits that belong to none of the three. Damaged files are said where their things are. */
export const otherNotices = (notices) =>
  notices.filter((notice) => !["notice.noKey", "notice.askKeys", "notice.askTyping", "notice.keyStopped", "notice.slowProcessor", ...ABOUT_THE_KEY].includes(notice) && !notice.endsWith("Damaged"));

// ---------- what comes after them ----------

/** All that a dictation needs is here. */
export const canTry = ({ microphone, hotkey, notices, model }) =>
  microphone === "ready" && keyStep({ hotkey, notices }).isDone && canDictate(model);

/**
 * Teaching the voice is offered while the speech model is on its way, because
 * its own small model comes first, and never before anything was asked for.
 */
export function voiceStep({ voiceLock, model, download, isComing }) {
  if (voiceLock.profileReady && voiceLock.modelReady) return { isShown: true, isDone: true, isWaiting: false };
  return { isShown: voiceLock.modelReady || isComing || download !== null || canDictate(model), isDone: false, isWaiting: isComing };
}

/** Words in the practice field count when a dictation put them there, not the keyboard. */
export const hasLanded = ({ heardTake, text }) => heardTake && text.trim().length > 0;

/** What stands under "Try it": what goes on now, then what to do. A sign goes with what goes on. */
export function trial({ phase, landed }) {
  switch (phase) {
    case "listening":
    case "handsFree":
      return { sign: "live", hint: "take.listening" };
    case "writing":
      return { sign: null, hint: "take.writing" };
    case "noMicrophone":
      return { sign: "need", hint: "take.noMicrophone" };
    case "microphonePermission":
      return { sign: "need", hint: "take.microphonePermission" };
    case "waiting":
      return { sign: "need", hint: "take.notPasted" };
    default:
      return { sign: null, hint: landed ? "welcome.tried" : "dictating.handsFree" };
  }
}

/** A dictation runs. Its words are on their way to this page. */
export const isBusy = (phase) => ["listening", "handsFree", "writing"].includes(phase);

/**
 * The way out:
 *
 *   start    all is here
 *   notYet   something is missing. Start waits, and beside it stands a way on:
 *            Home says what is still missing
 *   done     it was opened from Settings to be read, and nothing holds the person
 *
 * A session that cannot watch a key has no key to wait for.
 */
export function exit({ isReplay, microphone, hotkey, notices, model }) {
  if (isReplay) return "done";
  const key = keyStep({ hotkey, notices });
  return microphone === "ready" && (key.isDone || key.steps.length > 0) && canDictate(model) ? "start" : "notYet";
}

/** How much of the field has grown. Bare ground would look broken, so it begins at a quarter, and it grows in steps. */
export function growth({ model, download }) {
  const share = download ? (download.total ? Math.min(1, download.received / download.total) : 0) : model.ready ? 1 : 0;
  return 0.25 + 0.75 * (Math.floor(share * 50) / 50);
}
