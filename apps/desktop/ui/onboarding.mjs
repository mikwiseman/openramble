// The first run's rules, kept out of the page so every one is tested
// (tests/onboarding.test.mjs) rather than discovered on a live screen.
//
// Five screens, one idea each: what the app does, what this computer must
// allow, the first real dictation, everything else it can do, and where it
// lives afterwards. The same steps and the same gates as the Mac's
// OnboardingStep.swift; what differs is only what Windows and Linux can ask.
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
//   phase           where a take is: "idle", "listening", "writing",
//                   "noMicrophone", "microphonePermission", "waiting"
//   trialSucceeded  a real take left words in the try-out, or it was skipped
//   isReplay        opened again from Settings, to look

export const STEPS = ["welcome", "setup", "try", "tour", "ready"];

/** What setup needs, in the order each depends on the one before. */
export const TASKS = ["microphone", "key", "model"];

const index = (step) => STEPS.indexOf(step);

/** A take is running: the person is holding the key, or the words are being written. */
const busy = (c) => c.phase === "listening" || c.phase === "writing";

/** Voice v4 still dictates while v5 downloads, so nothing waits for v5. */
const usable = (model) => Boolean(model.ready || model.previousReady);

/**
 * Where the window opens. A run that got past the welcome resumes at setup:
 * after signing in to another session, after a quit mid-download.
 */
export function openingStep({ started }) {
  return started ? "setup" : "welcome";
}

function taskDone(task, c) {
  switch (task) {
    case "microphone":
      return c.microphone === "ready";
    case "key":
      return !c.keyBlocked;
    default:
      return usable(c.model);
  }
}

/** The first thing setup still needs, or null when it has everything. */
export function currentTask(c) {
  return TASKS.find((task) => !taskDone(task, c)) ?? null;
}

export function isTaskDone(task, c) {
  return taskDone(task, c);
}

/**
 * What setup's one button does now. It is the task in hand, and dead only
 * while the answer is on its way, while a download runs, or while the fix is
 * outside the app ("wait").
 */
export function setupAction(c) {
  switch (currentTask(c)) {
    case "microphone":
      if (c.microphone === "off") return "openMicrophoneSettings";
      if (c.microphone === "missing") return "checkMicrophone";
      return "wait";
    case "key":
      // Only signing in to another session fixes it.
      return "wait";
    case "model":
      if (c.model.downloading) return "wait";
      return c.model.problem ? "retry" : "download";
    default:
      return "next";
  }
}

/** Explain an unavailable dictation key before offering a large download. */
export function downloadsOnStart(c) {
  return !c.keyBlocked && !c.model.ready && !c.model.downloading && c.model.downloadBytes > 0;
}

/** The one main button: its words, and the size it costs where it costs one. */
export function primary(step, c) {
  switch (step) {
    case "welcome":
      if (c.keyBlocked) return { id: "wizard.continue" };
      return downloadsOnStart(c) ? { id: "wizard.downloadSize", size: c.model.downloadBytes } : { id: "wizard.getStarted" };
    case "setup":
      switch (setupAction(c)) {
        case "openMicrophoneSettings":
          return { id: "setup.openSettings" };
        case "checkMicrophone":
        case "retry":
          return { id: "voice.retry" };
        case "download":
          return { id: "wizard.downloadSize", size: c.model.downloadBytes };
        default:
          return { id: "wizard.continue" };
      }
    case "ready":
      return { id: "wizard.done" };
    default:
      return { id: "wizard.continue" };
  }
}

/**
 * Why the button is dead, or null when pressing it does something. A dead
 * button that does not say why leaves a person guessing, and a screen reader
 * user stuck.
 */
export function buttonReason(step, c) {
  if (busy(c)) return "wizard.busy";
  switch (step) {
    case "setup":
      if (setupAction(c) !== "wait") return null;
      switch (currentTask(c)) {
        case "key":
          return "setup.keyWaits";
        case "model":
          return "setup.modelWaits";
        default:
          return null;
      }
    case "try":
      return c.isReplay || c.trialSucceeded ? null : "wizard.sayFirst";
    default:
      return null;
  }
}

/** The line under the button: why it is dead, or what pressing it costs. */
export function footnote(step, c) {
  return buttonReason(step, c) ?? (step === "welcome" && downloadsOnStart(c) ? "wizard.downloadNote" : null);
}

/** May the person move past this step? */
export function canLeave(step, c) {
  if (busy(c)) return false;
  if (c.isReplay) return true;
  if (step === "setup") return currentTask(c) === null;
  if (step === "try") return c.trialSucceeded;
  return true;
}

/**
 * Can a progress block take the person straight to `to`? Back always, while
 * no take runs; forward only over steps that are open now. A replay is for
 * looking, so every step is open.
 */
export function canJump(from, to, c) {
  if (busy(c) || from === to) return false;
  if (index(to) < index(from)) return true;
  return STEPS.slice(index(from), index(to)).every((step) => canLeave(step, c));
}

/** Skip is for the try-out alone, until words land, and never on a replay. */
export function showsSkip(step, c) {
  return step === "try" && !c.isReplay && !c.trialSucceeded;
}

/**
 * Setup moves on by itself the moment its last task lands, so a person
 * coming back from Settings is not left looking for a button. Only when it
 * completes under their eyes, and never on a replay.
 */
export function leavesSetupByItself({ step, wasComplete, isComplete, isReplay }) {
  return step === "setup" && !wasComplete && isComplete && !isReplay;
}

/** Words in the try-out count when a real take put them there, not the keyboard. */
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
      return succeeded ? { sign: "done", label: "try.works" } : { sign: null, label: "try.label" };
  }
}

/**
 * What this computer does differently, said where it shows: on the try-out.
 * A key that cannot be noticed at all is setup's to explain.
 */
export function tryNotices(notices) {
  return notices.filter((notice) => notice !== "notice.noKey");
}

/**
 * What the first run shows being said and being typed.
 *
 * It may not promise more than the text pipeline does: hesitations and
 * spoken corrections go for English and Russian speech only, so those two
 * show a messy sentence landing clean. Every other language shows what holds
 * for all of them: punctuation and capitals arrive by themselves. The
 * interface language stands in for the language the person will speak.
 * Hebrew is not recognized here, so its plain example stays in English (the
 * tables keep it so) and nothing promises Hebrew speech.
 */
export function demo(language) {
  if (language === "en" || language === "ru") {
    return {
      cleansUp: true,
      spoken: language === "en" ? "said.demo.en" : "said.demo.ru",
      typed: language === "en" ? "typed.demo.en" : "typed.demo.ru",
      note: language === "en" ? "demo.cleanupNote.en" : "demo.cleanupNote.ru",
      suggestion: language === "en" ? "said.cleanup.en" : "said.cleanup.ru",
    };
  }
  return {
    cleansUp: false,
    spoken: "demo.spoken",
    typed: "try.sentencePhrase",
    note: "try.sentenceNote",
    suggestion: "try.sentencePhrase",
  };
}

/**
 * Everything else the app does on Windows and Linux, one picture, title and
 * sentence each, from what every person will use to what a few will. Only
 * what this app really does: no hands-free, no recordings, no editing by
 * voice, which are the Mac's. `values` names the labels a sentence quotes.
 */
export function tour(language) {
  const { cleansUp } = demo(language);
  const own = language === "ru" ? "ru" : "en";
  return [
    {
      id: "cleanup",
      icon: "snippets",
      title: cleansUp ? (own === "en" ? "tour.messy.en" : "tour.messy.ru") : "tour.punctuation",
      text: cleansUp ? (own === "en" ? "tour.messyText.en" : "tour.messyText.ru") : "tour.punctuationText",
    },
    { id: "waiting", icon: "paste", title: "welcome.waiting", text: "welcome.waitingText" },
    { id: "clipboard", icon: "copy", title: "guide.clipboard", text: "guide.clipboardText" },
    { id: "words", icon: "words", title: "guide.teach", text: "guide.teachText", values: { terms: "terms.title" } },
    { id: "developer", icon: "key", title: "guide.developer", text: "guide.developerText" },
    { id: "languages", icon: "device", title: "guide.languages", text: "guide.languagesText" },
    { id: "history", icon: "history", title: "guide.history", text: "guide.historyText", values: { history: "history.title" } },
  ];
}
