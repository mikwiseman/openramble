// What the page of Settings decides: which rows a computer has, what a row says
// about a thing, and when a question comes first. Plain values and no page, as
// in SettingsRules.swift on the Mac.

/** What happened to a file. The page says it at its top until it is put away. */
const ABOUT_FILES = ["notice.filesClosed", "notice.settingsDamaged", "notice.historyDamaged", "notice.dictionaryDamaged", "notice.numbersDamaged", "notice.devicesDamaged"];
export const aboutFiles = (notices) => ABOUT_FILES.filter((notice) => notices.includes(notice));
/** What this computer cannot do, or does more slowly: it stays so, and stands in a row. */
export const limits = (notices) => notices.filter((notice) => !ABOUT_FILES.includes(notice));

/** Whether this computer has a setting. Most of them are everywhere. */
export function isHere(id, { platform, notices, model, preferences }) {
  switch (id) {
    // Its files are put there by hand. Without them the switch would do nothing.
    case "hebrew":
      return Boolean(model?.hebrewReady) || (preferences?.hebrew ?? "off") !== "off";
    case "checksWordsTwice":
      return Boolean(model?.secondEars?.length);
    case "cleansOtherVoices":
      return Boolean(model?.cleanerReady);
    case "secondEarRu":
    case "secondEarEn":
      return Boolean(model?.secondEars?.some((ear) => ear.language === (id === "secondEarRu" ? "ru" : "en")));
    case "quieterSound":
      return Boolean(platform.canTurnDownSound);
    case "pauseMusic":
      return Boolean(platform.canPauseMedia);
    // Only the windows of Windows 11 are see-through.
    case "solid":
      return platform.os === "windows" && Boolean(platform.win11);
    case "limits":
      return limits(notices).length > 0;
    // Where there is a tray, its menu has it.
    case "quit":
      return !platform.tray;
    default:
      return true;
  }
}

/** The group that is read: the last one whose head went under the tabs. The end of the page is the last group's, which can be shorter than the window. */
export function readGroup(tops, line, isAtEnd) {
  const begun = tops.findLastIndex((top) => top <= line);
  // A page that was not scrolled, or that fits whole, is at its beginning.
  if (begun < 0) return 0;
  return isAtEnd ? tops.length - 1 : begun;
}

// ---------- how a dictation starts ----------

export const KEYS = ["rightControl", "rightAlt", "rightShift", "leftControl"];
/** What stands under the key: how else it works, or why it does not. */
export const keyNotice = (notices) => ["notice.askKeys", "notice.askTyping", "notice.noKey", "notice.keyStopped", "notice.toggleOnly"].find((notice) => notices.includes(notice)) ?? "dictating.handsFree";
export const STYLES = ["auto", "prose", "casual", "code", "literal"];
export const SIZES = ["normal", "small", "tiny"];
export const HEBREW = ["off", "automatic", "always"];

/** Without the Hebrew model only Never and the current choice remain. Auto also needs its detector. */
export function hebrewChoices(model, choice = "off") {
  return HEBREW.filter(
    (id) => id === "off" || id === choice || (id === "automatic" ? Boolean(model?.hebrewReady && model?.hebrewHears) : Boolean(model?.hebrewReady)),
  );
}

/** Not in the middle of a dictation, which began with one of the two. */
export const canChangeWhoIsHeard = (phase) => !["starting", "listening", "writing"].includes(phase);

/** What there is to say about the own voice. `isModelWanted`: words can be written here, so only this small model is missing. */
export function voiceState(lock, { isComing, isModelWanted }) {
  if (isComing) return "coming";
  if (!lock.modelReady && (isModelWanted || lock.enabled || lock.hasProfile)) return "missing";
  if (lock.unreadable) return "unreadable";
  if (lock.profileReady) return "known";
  // It is on, and learns the voice from what is dictated.
  if (lock.enabled || lock.enrolledSeconds >= 1) return "learning";
  return "nothing";
}

// ---------- how long dictations stay ----------

const DAY = 86_400;
const AGES = { "30d": 30 * DAY, "7d": 7 * DAY, "24h": DAY };
export const KEEP = ["forever", "30d", "7d", "24h", "never"];

/**
 * Whether another time takes something away that is here now. Then it is asked
 * about first. A dictation that is held only until Ramble quits is not kept.
 */
export function asksBefore(choice, current, rows, now) {
  if (choice === current) return false;
  const kept = rows.filter((row) => !row.held);
  if (choice === "never") return kept.length > 0;
  return choice in AGES && kept.some(({ at }) => at < now - AGES[choice]);
}

// ---------- the speech model ----------

export function modelState(model, download) {
  if (download) return "coming";
  if (model.ready) return "ready";
  if (model.problem) return "problem";
  return model.previousReady ? "newer" : "missing";
}
/** What the button beside it says, where there is one. */
export const modelAction = (state) => ({ problem: "voice.retry", newer: "voice.downloadNew", missing: "voice.download" })[state] ?? null;

// ---------- my devices ----------

/** `482913` as `482 913`, the way both screens show it. */
export const spaced = (digits) => digits.replace(/(\d{3})(?=\d)/g, "$1 ");

/**
 * What the row shows: the devices that were added, those that are near while
 * one is added, or the six digits that are compared. A question about digits
 * stays until it is answered, on both devices.
 */
export function devicesPlan({ devices, adding, nearby, asking }) {
  if (asking) return { step: asking.waits ? "waiting" : "comparing", rows: [] };
  return adding ? { step: "looking", rows: nearby } : { step: "resting", rows: devices };
}
