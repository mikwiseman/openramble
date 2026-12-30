// What the window knows of the app, how it asks for more, and who hears when
// something changed. The pages read `app` and never keep copies of it.
//
// Whoever changes something says so with `tell("history")`. Everybody who
// listens with `on(then)` is called once, soon after, with the set of all that
// changed. Nothing is painted while the window is hidden: what changed
// meanwhile is told when it is shown again.

import { words } from "../l10n.mjs";
import { inTurn } from "./dom.js";
import { keepSame } from "./list-index.mjs";

export const invoke = window.__TAURI__.core.invoke;
export const listen = (event, then) => window.__TAURI__.event.listen(event, ({ payload }) => then(payload), { target: "main" });

/** So many seconds of the own voice Voice Lock wants to hear. */
export const LESSON = 12;
/** The size of the model of Voice Lock. */
export const VOICE_LOCK_BYTES = 7_243_904;

export const app = {
  /** Every word of the interface, in the language in use: ui/l10n.mjs. */
  say: null,
  /** The dictation key, `{ id, code }`, or null where this session has none. */
  hotkey: null,
  /** Ids of sentences: what this computer limits, and files that were damaged. */
  notices: [],
  model: { ready: false, previousReady: false, problem: false, detail: null, downloadBytes: 0, cleanerReady: false },
  secondDownload: null,
  /** The download of the speech model: null, or `{ received, total, isStalled }`. */
  download: null,
  voiceLock: { enabled: false, modelReady: false, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0, requiredSeconds: LESSON },
  isGettingVoiceLock: false,
  voiceLockProblem: null,
  /** `{ chosen, missing, inUse, list: [{ id, name }] }`. */
  microphones: { chosen: null, missing: null, inUse: null, list: [] },
  /** Can the app hear: ready, off (a switch of Windows) or missing. */
  microphone: "ready",
  preferences: { coverHistory: false, keepDictations: "forever", solidSurfaces: false, toneProfile: "auto", mediaAutoPause: false, cleansOtherVoices: false, windowSize: "normal" },
  platform: { os: "linux", win11: false, transparencyEnabled: false, canPauseMedia: false, canTurnDownSound: false, tray: true },
  startsAtLogin: false,
  version: "",
  folder: "",
  /** Everything that was said: see `HistoryRow` and `MeetingRow` on the app's own side. */
  history: [],
  recordings: [],
  /** The dictionary: `{ spoken, written }`. */
  terms: [],
  devices: { devices: [], adding: false, nearby: [], asking: null, problem: null },
  /** What was dictated, in numbers, or null until it was asked for. */
  numbers: null,
  /** Where a dictation with the key is: idle, starting, listening, writing ... */
  phase: "idle",
  /** What was understood so far of the dictation or recording that runs. */
  liveWords: "",
  /** So many things were deleted a moment ago and can still come back. */
  justDeleted: 0,
  /** What the window has to say above its Record button, `{ id, with }`, or null. */
  problem: null,
  isShown: true,
  isFocused: true,
};

const listeners = new Set();
let changed = new Set();
let isWaiting = false;

/** Calls `then(changed)` when something changed, until what it gives is called. */
export function on(then) {
  listeners.add(then);
  return () => listeners.delete(then);
}
export function tell(...what) {
  for (const one of what) changed.add(one);
  if (isWaiting || !app.isShown || !app.say) return;
  isWaiting = true;
  queueMicrotask(flush);
}
function flush() {
  isWaiting = false;
  if (!app.isShown || !changed.size) return;
  const now = changed;
  changed = new Set();
  for (const then of [...listeners]) {
    // One that fails must not leave the others with an old picture. It is said right after.
    try {
      then(now);
    } catch (problem) {
      queueMicrotask(() => {
        throw problem;
      });
    }
  }
}

/** A sentence the app's own side sent: its id, and what goes into it. */
export const line = (sent) => (sent ? app.say.say(sent.id, sent.with) : "");
/** A control could not do its work: said above the Record button until the next thing works, or is put away. */
export function complain(problem) {
  if (app.problem === problem) return;
  app.problem = problem ?? null;
  tell("problem");
}
/** Asks the app to do something, and says so when it cannot. Gives back whether it could. */
export async function attempt(command, values, then) {
  try {
    const answer = await invoke(command, values);
    complain(null);
    then?.(answer);
    return true;
  } catch (problem) {
    complain(problem);
    return false;
  }
}

// ---------- reading ----------

/** Reads something again: `keep(answer)` puts it into `app` and gives back what changed. */
const reader = (command, keep) =>
  inTurn(async () => {
    const answer = await invoke(command).catch(() => undefined);
    if (answer === undefined) return;
    const what = keep(answer);
    if (what) tell(what);
  });
const differs = (one, two) => JSON.stringify(one) !== JSON.stringify(two);
const kept = (name) => (answer) => {
  if (!differs(app[name], answer)) return null;
  app[name] = answer;
  return name;
};

export const refresh = {
  history: reader("dictation_history", (rows) => {
    const next = keepSame(app.history, rows);
    if (next === app.history) return null;
    app.history = next;
    refresh.numbers();
    refresh.model();
    return "history";
  }),
  recordings: reader("list_meetings", (rows) => {
    const next = keepSame(app.recordings, rows);
    if (next === app.recordings) return null;
    app.recordings = next;
    return "recordings";
  }),
  numbers: reader("numbers", kept("numbers")),
  voiceLock: reader("voice_lock_status", kept("voiceLock")),
  microphones: reader("microphones", kept("microphones")),
  microphone: reader("microphone", kept("microphone")),
  notices: reader("session_notices", kept("notices")),
  terms: reader("dictionary", kept("terms")),
  devices: reader("devices", kept("devices")),
  preferences: reader("preferences", kept("preferences")),
  model: reader("model_report", kept("model")),
};

/** Everything that can have changed while nobody looked. */
export function refreshAll() {
  for (const name of ["history", "recordings", "voiceLock", "microphones", "microphone", "notices"]) refresh[name]();
}

// ---------- doing ----------

/** One setting of `preferences`, by the command that changes it. The switch goes back when it fails. */
export const setPreference = (command, values) =>
  attempt(command, values, (preferences) => {
    app.preferences = preferences;
    tell("preferences");
  }).then(async (worked) => {
    // The choice can stand although not everything could be done.
    if (!worked) await refresh.preferences();
    tell("preferences");
    return worked;
  });

export const setHotkey = (key) =>
  attempt("set_dictation_hotkey", { key }, (hotkey) => {
    app.hotkey = hotkey;
    tell("hotkey");
  });

/** A Wayland desktop asks the person, in windows of its own, what they have not allowed yet, or for other keys. */
export const askDesktop = (otherKeys = false) => attempt("ask_desktop", { otherKeys });

export const setMicrophone = (id) =>
  attempt("set_microphone", { id }, (microphones) => {
    app.microphones = microphones;
    tell("microphones");
    refresh.microphone();
  });

export async function setVoiceLock(enabled) {
  try {
    app.voiceLock = await invoke("set_voice_lock_enabled", { enabled });
    app.voiceLockProblem = null;
  } catch (problem) {
    app.voiceLockProblem = problem;
    await refresh.voiceLock();
  }
  tell("voiceLock");
}
export async function resetVoiceLock() {
  try {
    app.voiceLock = await invoke("reset_voice_lock");
    app.voiceLockProblem = null;
  } catch (problem) {
    app.voiceLockProblem = problem;
  }
  tell("voiceLock");
}
export async function getSecondEar(language) {
  if (app.secondDownload) return;
  app.secondDownload = { language, received: 0, total: 0 };
  tell("model");
  if (!(await attempt("install_second_model", { language }))) {
    app.secondDownload = null;
    tell("model");
  }
}
export async function getVoiceLock() {
  app.isGettingVoiceLock = true;
  app.voiceLockProblem = null;
  tell("voiceLock");
  try {
    await invoke("install_speaker_model");
  } catch (problem) {
    app.isGettingVoiceLock = false;
    app.voiceLockProblem = problem;
    tell("voiceLock");
  }
}
/** Voice Lock's own model is on its way: alone, or first in the speech model's download. */
export const isVoiceLockComing = () => !app.voiceLock.modelReady && (app.isGettingVoiceLock || app.download !== null);

/** Whose words are written: `only` the person's own, everybody's, or it still learns the voice. */
export function whoIsHeard() {
  const { enabled, modelReady, profileReady, unreadable } = app.voiceLock;
  if (!enabled || !modelReady || unreadable) return "everyone";
  return profileReady ? "only" : "learning";
}

export async function startDownload() {
  if (app.download) return;
  app.download = { received: 0, total: 0, isStalled: false };
  app.model = { ...app.model, problem: false, detail: null };
  tell("model", "voiceLock");
  heardAt = performance.now();
  stalled = setInterval(() => {
    const isStalled = performance.now() - heardAt > STALLED;
    if (!app.download || app.download.isStalled === isStalled) return;
    app.download = { ...app.download, isStalled };
    tell("model");
  }, 1000);
  try {
    await invoke("install_model");
  } catch (problem) {
    endDownload();
    app.model = { ...app.model, ready: false, problem: true, detail: problem };
    tell("model");
  }
}
/** No bytes for ten seconds: nothing is working, and the page says what it waits for. */
const STALLED = 10_000;
let heardAt = 0;
let stalled = null;
function endDownload() {
  clearInterval(stalled);
  app.download = null;
}
/** The download in one sentence. */
export function downloadNews() {
  if (!app.download) return "";
  const { received, total, isStalled } = app.download;
  const progress = total ? app.say.progress(received, total) : "";
  return isStalled && progress ? app.say.say("voice.stalledProgress", { progress }) : `${app.say.say("voice.downloading")} ${progress}`.trim();
}

/** Copies through the app, which marks dictated words as private for the clipboard. */
export const copy = (text) => attempt("copy_history_text", { text });
/** Copies waiting words from Home and consumes the matching waiting item on success. */
export async function copyWaiting(words) {
  let copied = false;
  if (!(await attempt("take_block_copy", { words }, (did) => (copied = Boolean(did))))) return false;
  return copied;
}

/** Dictations and recordings alike. They can come back for ten seconds. */
export const deleteSaid = (ids) => attempt("delete_said", { ids });
/** Brings back what was deleted last. Gives back its ids. */
export async function undoDelete() {
  let back = [];
  await attempt("undo_delete", {}, (ids) => (back = ids));
  await Promise.all([refresh.history(), refresh.recordings()]);
  return back;
}

/** Sends the change and not the list: another device may have brought a word since it was drawn. */
export const changeTerms = (command, word) => attempt(command, word).then((worked) => refresh.terms().then(() => worked));

// ---------- what the app says by itself ----------

listen("language", (page) => {
  app.say = words(page);
  tell("words");
});
listen("take-phase", (phase) => {
  const wasWaiting = app.phase === "waiting";
  app.phase = phase;
  if (phase === "idle" || phase === "writing") app.liveWords = phase === "idle" ? "" : app.liveWords;
  if (wasWaiting && phase !== "waiting" && app.isShown) refresh.history();
  tell("phase");
});
listen("live-words", ({ words }) => {
  app.liveWords = words;
  tell("liveWords");
});
listen("history-changed", () => (app.isShown ? refresh.history() : null));
listen("meetings-changed", () => (app.isShown ? refresh.recordings() : null));
listen("just-deleted", (count) => {
  app.justDeleted = count;
  tell("justDeleted");
});
listen("hotkey-changed", (hotkey) => {
  app.hotkey = hotkey;
  tell("hotkey");
});
listen("microphones-changed", (microphones) => {
  app.microphones = microphones;
  tell("microphones");
});
listen("devices-changed", () => {
  refresh.devices();
  refresh.terms();
  refresh.numbers();
});
listen("notices-changed", () => refresh.notices());
listen("voice-lock-problem", (problem) => {
  app.voiceLockProblem = problem;
  tell("voiceLock");
});
listen("voice-lock-changed", (status) => {
  app.isGettingVoiceLock = false;
  if (status) app.voiceLock = status;
  else refresh.voiceLock();
  tell("voiceLock");
});
listen("hebrew-paused", () => refresh.model());
listen("model-progress", ({ received, total }) => {
  heardAt = performance.now();
  if (!app.download) return;
  app.download = { received, total, isStalled: false };
  tell("model");
});
listen("second-ear-progress", ({ received, total }) => {
  if (!app.secondDownload) return;
  app.secondDownload = { ...app.secondDownload, received, total };
  tell("model");
});
listen("second-ear-finished", async (problem) => {
  if (problem) complain(problem);
  await refresh.model();
  app.secondDownload = null;
  tell("model");
});
listen("model-finished", async (problem) => {
  endDownload();
  await refresh.model();
  if (problem) app.model = { ...app.model, problem: true, detail: problem };
  tell("model", "voiceLock");
});
listen("window-focus", (isFocused) => {
  app.isFocused = Boolean(isFocused);
  tell("focus");
});

// Closing the window hides it, and this page lives on.
listen("window-hidden", () => {
  tell("hidden"); // the last thing that is told
  flush();
  app.isShown = false;
});
listen("window-shown", () => {
  app.isShown = true;
  refreshAll();
  // At sign-in the panel may come up after the app.
  invoke("platform_surface").then((platform) => {
    app.platform = platform;
    tell("platform");
  }, () => {});
  tell("shown");
});

/** So long the first picture waits for the sound system, in ms. It can take seconds, and a broken one may never answer. */
const SOUND_WAIT = 400;

/** Asks for all that the first picture needs. Until then there is no word on the page. */
export async function begin() {
  const or = (value) => () => value;
  // What comes later than that is painted when it comes.
  const sound = Promise.all([refresh.voiceLock(), refresh.microphones(), refresh.microphone()]);
  const [page, hotkey, startsAtLogin, notices, model, preferences, history, recordings, platform, folder, version, numbers] = await Promise.all([
    invoke("l10n"),
    invoke("dictation_hotkey"),
    invoke("start_at_login").catch((problem) => {
      app.loginProblem = problem;
      return false;
    }),
    invoke("session_notices"),
    invoke("model_report"),
    invoke("preferences").catch(or(app.preferences)),
    invoke("dictation_history").catch(or([])),
    invoke("list_meetings").catch(or([])),
    invoke("platform_surface").catch(or(app.platform)),
    invoke("meetings_folder").catch(or("")),
    invoke("app_version").catch(or("")),
    invoke("numbers").catch(or(null)),
    Promise.race([sound, new Promise((ok) => setTimeout(ok, SOUND_WAIT))]),
  ]);
  Object.assign(app, {
    say: words(page), hotkey, startsAtLogin, notices: notices ?? [], model, preferences,
    history: keepSame([], history), recordings: keepSame([], recordings), platform, folder, version, numbers,
  });
  changed = new Set();
  refresh.terms();
  refresh.devices();
}
