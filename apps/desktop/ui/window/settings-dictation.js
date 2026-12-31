// The rows of the first group of Settings: how a dictation starts, who is heard,
// and how the words are written. And the one row about recordings.

import { VOICE_LOCK_BYTES, app, attempt, getSecondEar, getVoiceLock, isVoiceLockComing, line, refresh, resetVoiceLock, setMicrophone, setPreference, setVoiceLock, whoIsHeard } from "./app.js";
import { ask, changeWord, choiceWord, morePill, pill, settingRow } from "./controls.js";
import { make } from "./dom.js";
import { mayPlay } from "./game-rules.mjs";
import { doorLabel } from "./game.js";
import { askPill, keyItems } from "./key-choice.js";
import { SIZES, STYLES, canChangeWhoIsHeard, hebrewChoices, keyNotice, voiceState } from "./settings-rules.mjs";
import { asked } from "./welcome-rules.mjs";
import { drawnRow, fact, hint, turnRow, wrong } from "./settings-rows.js";

function key() {
  return drawnRow(() => [app.hotkey?.id, keyNotice(app.notices)], () => {
    const title = app.say.label("settings.key");
    const notice = keyNotice(app.notices);
    if (asked(app.notices)) return settingRow({ id: "key", title, hint: app.say.say(notice), control: askPill() });
    // A session that cannot watch a key has none to choose.
    if (!app.hotkey) return settingRow({ id: "key", title, hint: app.say.say("notice.noKey") });
    const value = app.say.say(`key.${app.hotkey.id}`);
    return settingRow({ id: "key", title, hint: app.say.say(notice, { key: value }), control: changeWord({ value, name: title, does: "key", items: keyItems }) });
  });
}

function microphone() {
  return drawnRow(() => [app.microphones, app.microphone], () => {
    const title = app.say.label("settings.microphone");
    const { chosen, missing, inUse, list } = app.microphones;
    const standard = app.say.label("tray.systemDefault");
    // The one that hears, also when the system chose it.
    const word = changeWord({
      value: inUse ?? standard, name: title, does: "microphone", isName: Boolean(inUse),
      items: () => [
        { label: standard, hint: chosen === null || missing ? inUse : null, isChosen: chosen === null, act: () => setMicrophone(null) },
        ...list.map(({ id, name }) => ({ label: name, isName: true, isChosen: id === chosen, act: () => setMicrophone(id) })),
        // It is still the choice, and hears again when it is plugged in.
        missing && { label: missing, isName: true, isChosen: true, isDisabled: true },
      ].filter(Boolean),
    });
    if (app.microphone === "off") {
      const open = pill({ label: app.say.label("setup.openSettings"), does: "microphone-settings", act: () => attempt("open_microphone_settings") });
      return settingRow({ id: "microphone", title, hint: wrong(app.say.say("setup.micOffText")), control: open });
    }
    const isThere = app.microphone !== "missing";
    return settingRow({
      id: "microphone", title, control: isThere ? word : fact(app.say.label("take.noMicrophone")),
      hint: !isThere ? wrong(app.say.say("setup.micMissingText")) : missing ? wrong(app.say.say("settings.microphoneMissing")) : null,
    });
  });
}

// ---------- who is heard ----------

function hears(frame) {
  const teach = () => frame.go({ name: "voice" });
  return drawnRow(() => [whoIsHeard(), app.voiceLock.enabled, app.voiceLock.profileReady && app.voiceLock.modelReady, canChangeWhoIsHeard(app.phase)], () => {
    const title = app.say.label("settings.hears");
    const [me, everyone] = ["stage.onlyMe", "stage.everyone"].map((id) => app.say.label(id));
    // What is true now: while the voice is not known, nobody is left out.
    const isOnlyMe = whoIsHeard() === "only";
    return settingRow({
      id: "whoIsHeard", title,
      control: changeWord({
        value: isOnlyMe ? me : everyone, name: title, does: "whoIsHeard", isDisabled: !canChangeWhoIsHeard(app.phase),
        items: () => [
          // A voice that nobody has taught yet is taught first.
          { label: me, isChosen: isOnlyMe, does: "only-me", act: () => (isOnlyMe ? null : app.voiceLock.profileReady && app.voiceLock.modelReady ? setVoiceLock(true) : teach()) },
          { label: everyone, isChosen: !isOnlyMe, does: "everyone", act: () => app.voiceLock.enabled && setVoiceLock(false) },
          null,
          { label: app.say.say("settings.teachMyVoice"), does: "teach-my-voice", act: teach },
        ],
      }),
    });
  });
}

function voice(frame) {
  const state = () => voiceState(app.voiceLock, { isComing: isVoiceLockComing(), isModelWanted: app.model.ready || app.model.previousReady });
  const learned = () => Math.floor(Math.min(app.voiceLock.requiredSeconds, app.voiceLock.enrolledSeconds || 0));
  const canPlay = () => mayPlay({ voiceLock: app.voiceLock, model: app.model, language: app.say.language });
  return drawnRow(() => [state(), app.voiceLock.hasProfile, learned(), line(app.voiceLockProblem), app.download === null, canPlay()], () => {
    const title = app.say.label("settings.voice");
    const now = state();
    const problem = line(app.voiceLockProblem);
    const teach = () => frame.go({ name: "voice" });
    const forget = (control) => ({
      label: app.say.say("settings.forgetVoice"), does: "forget-voice", isDanger: true,
      act: () => ask(control(), {
        title: app.say.say("settings.forgetVoiceTitle"), text: app.say.say("settings.forgetVoiceText"), yes: app.say.label("settings.forgetVoiceYes"), isDanger: true, act: resetVoiceLock,
      }),
    });
    const teachLabel = app.say.label("voiceLock.teach");
    const teachPill = () => pill({ label: teachLabel, "aria-label": `${teachLabel}: ${title}`, does: "voice", act: teach });
    // Whatever was learned can be deleted, also while it is not enough or cannot be read.
    let more = null;
    if (app.voiceLock.hasProfile && now !== "known") more = morePill({ kind: "quiet", does: "voice-more", title: `${app.say.say("window.more")}: ${title}`, items: () => [forget(() => more)] });

    switch (now) {
      case "coming": {
        const stopLabel = app.say.label("cancel");
        return settingRow({
          id: "voice", title, hint: app.say.say("settings.voiceComing"),
          // The speech model's download has a button of its own.
          control: [make("span", { className: "dots3", "aria-hidden": "true" }), !app.download && pill({ label: stopLabel, "aria-label": `${stopLabel}: ${title}`, does: "voice", act: () => attempt("cancel_install") }), more],
        });
      }
      case "missing": {
        const getLabel = app.say.label(problem ? "voice.retry" : "voice.download");
        return settingRow({
          id: "voice", title, hint: hint(problem || app.say.say("settings.voiceNeedsModel"), app.say.say("voice.size", { size: app.say.size(VOICE_LOCK_BYTES) })),
          control: [pill({ label: getLabel, "aria-label": `${getLabel}: ${title}`, does: "voice", act: getVoiceLock }), more],
        });
      }
      case "known": {
        const playable = canPlay();
        if (playable) doorLabel(app.say.language);
        const word = changeWord({
          value: app.say.say("settings.voiceKnown"), name: title, does: "voice",
          items: () => {
            const door = playable ? doorLabel(app.say.language) : null;
            return [
              { label: app.say.say("settings.teachAgain"), does: "teach-again", act: teach },
              ...(door ? [{ label: door, does: "play-game", act: () => frame.go({ name: "game" }) }] : []),
              null,
              forget(() => word),
            ];
          },
        });
        return settingRow({ id: "voice", title, hint: hint(problem, app.say.say("settings.keptHere")), control: word });
      }
      case "unreadable":
        return settingRow({ id: "voice", title, hint: hint(problem, app.say.say("voiceLock.unreadable")), control: [teachPill(), more] });
      case "learning":
        return settingRow({ id: "voice", title, hint: hint(problem, app.say.say("voiceLock.learning", { learned: String(learned()) })), control: [teachPill(), more] });
      default:
        return settingRow({ id: "voice", title, hint: hint(problem, app.voiceLock.hasProfile && app.say.say("settings.keptHere")), control: [teachPill(), more] });
    }
  });
}

// ---------- how it is written, how it looks, and what plays meanwhile ----------

function style() {
  return drawnRow(() => [app.preferences.toneProfile], () => {
    const title = app.say.label("tone.title");
    return settingRow({
      id: "style", title, hint: app.say.say("tone.note"),
      control: choiceWord({
        name: title, does: "style", options: STYLES.map((id) => ({ id, label: app.say.label(`tone.${id}`) })), choice: app.preferences.toneProfile,
        choose: (profile) => setPreference("set_tone_profile", { profile }),
      }),
    });
  });
}

// The window shows itself for a moment in the size that was chosen.
function hebrew() {
  return drawnRow(() => [app.preferences.hebrew, app.model.hebrewPaused, app.model.hebrewReady, app.model.hebrewHears], () => {
    const title = app.say.label("settings.hebrew");
    const choice = app.preferences.hebrew ?? "off";
    const paused = choice === "automatic" && app.model.hebrewPaused;
    const labels = { off: "privacy.keep.never", automatic: "tone.auto", always: "settings.hebrewAlways" };
    return settingRow({
      id: "hebrew", title, hint: app.say.say(paused ? "settings.hebrewPaused" : "language.hebrew"),
      control: choiceWord({
        name: title, does: "hebrew", choice,
        options: hebrewChoices(app.model, choice).map((id) => ({ id, label: app.say.label(labels[id]) })),
        choose: (mode) => setPreference("set_hebrew", { mode }).then(refresh.model),
      }),
    });
  });
}

function windowSize() {
  return drawnRow(() => [app.preferences.windowSize], () => {
    const title = app.say.label("settings.windowSize");
    const size = app.preferences.windowSize;
    return settingRow({
      id: "windowSize", title, hint: size !== "normal" && app.say.say("settings.windowSizeNote"),
      control: choiceWord({
        name: title, does: "windowSize", options: SIZES.map((id) => ({ id, label: app.say.label(`windowSize.${id}`) })), choice: size,
        choose: (chosen) => setPreference("set_window_size", { size: chosen }),
      }),
    });
  });
}

const checksWordsTwice = () =>
  turnRow({
    id: "checksWordsTwice", title: "settings.checksWordsTwice", says: () => app.say.say("settings.checksWordsTwiceNote"),
    isOn: () => app.preferences.checksWordsTwice !== false,
    turn: (enabled) => setPreference("set_checks_words_twice", { enabled }).then(refresh.model),
  });

const cleansOtherVoices = () =>
  turnRow({
    id: "cleansOtherVoices", title: "settings.cleansOtherVoices", says: () => app.say.say("settings.cleansOtherVoicesNote"),
    isOn: () => Boolean(app.preferences.cleansOtherVoices),
    turn: (enabled) => setPreference("set_cleans_other_voices", { enabled }).then(refresh.model),
  });

function secondEar(id, language, name) {
  const model = () => app.model.secondEars.find((ear) => ear.language === language);
  return drawnRow(() => [model(), app.secondDownload], () => {
    const { ready, damaged, downloadBytes } = model();
    const title = app.say.label(name);
    const coming = app.secondDownload;
    if (coming?.language === language) {
      return settingRow({
        id, title, hint: coming.total ? app.say.progress(coming.received, coming.total) : app.say.say("voice.downloading"),
        control: pill({ label: app.say.label("cancel"), does: id, act: () => attempt("cancel_install") }),
      });
    }
    if (ready) return settingRow({ id, title, control: fact(app.say.label("tray.statusReady")) });
    return settingRow({
      id, title,
      hint: hint(damaged && wrong(app.say.say("settings.secondEarDamaged")), downloadBytes && app.say.say("voice.size", { size: app.say.size(downloadBytes) })),
      control: downloadBytes && !coming ? pill({ label: app.say.label(damaged ? "voice.retry" : "voice.download"), does: id, act: () => getSecondEar(language) }) : null,
    });
  });
}
const secondEarRu = () => secondEar("secondEarRu", "ru", "settings.secondEarRu");
const secondEarEn = () => secondEar("secondEarEn", "en", "settings.secondEarEn");

const quieterSound = () =>
  turnRow({
    id: "quieterSound", title: "settings.quieterSound", says: () => app.say.say("settings.quieterSoundNote"),
    isOn: () => app.preferences.quieterSound !== false, turn: (enabled) => setPreference("set_quieter_sound", { enabled }),
  });

const pauseMusic = () =>
  turnRow({
    id: "pauseMusic", title: "settings.pauseMusic", says: () => app.say.say("dictating.mediaAutoPauseNote"),
    isOn: () => Boolean(app.preferences.mediaAutoPause), turn: (enabled) => setPreference("set_media_auto_pause", { enabled }),
  });

// ---------- recordings ----------

function folder() {
  return drawnRow(() => [app.folder], () =>
    settingRow({
      id: "folder", title: app.say.label("settings.folder"),
      // A path reads from the left in every language.
      hint: app.folder && make("bdi", { className: "path", dir: "ltr" }, app.folder),
      control: pill({ label: app.say.label("meetings.openFolder"), does: "folder", act: () => attempt("open_meetings_folder") }),
    }));
}

export const dictationRows = { key, microphone, whoIsHeard: hears, voice, style, hebrew, windowSize, quieterSound, checksWordsTwice, cleansOtherVoices, secondEarRu, secondEarEn, pauseMusic, folder };
