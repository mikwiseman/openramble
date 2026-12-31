// The one card on Home: what is wrong or waits, in a sentence, and the button
// that helps. What it is about is decided in needs.mjs.

import { app, attempt, copyWaiting, getSecondEar, getVoiceLock, invoke, line, refresh, startDownload, tell, VOICE_LOCK_BYTES } from "./app.js";
import { copyPill, pill, progress } from "./controls.js";
import { attribute, make, own, write } from "./dom.js";
import { askPill } from "./key-choice.js";

/** What a "Not now" was about: a download of this size. */
const PUT_AWAY = "openramble.modelLater";
export function isNewerPutAway() {
  try {
    return localStorage.getItem(PUT_AWAY) === String(app.model.downloadBytes);
  } catch {
    return false;
  }
}
function putNewerAway() {
  try {
    localStorage.setItem(PUT_AWAY, String(app.model.downloadBytes));
  } catch {}
  tell("model");
}

// "Not now" lasts for that language. The button remains in Settings.
const later = new Set();
const secondKey = (language) => `openramble.secondLater-${language}`;
function putSecondAway(language) {
  later.add(language);
  try { localStorage.setItem(secondKey(language), "1"); } catch {}
  tell("model");
}
function isSecondPutAway(language) {
  try { if (localStorage.getItem(secondKey(language))) return true; } catch {}
  return later.has(language);
}
export function secondOffer() {
  if (app.secondDownload) return { kind: "secondEar", language: app.secondDownload.language, coming: true };
  if (!app.model.ready || app.preferences.checksWordsTwice === false) return null;
  const ear = app.model.secondEars?.find((one) => one.offered && one.downloadBytes && !isSecondPutAway(one.language));
  return ear ? { kind: "secondEar", language: ear.language, bytes: ear.downloadBytes } : null;
}

/** Everything the card of `need` is made of. The page makes it again when one of these is another. */
export const madeOf = (need) => [app.say, JSON.stringify(need), app.model.detail, app.model.downloadBytes, app.voiceLockProblem, app.waiting, app.preferences.coverHistory];

/**
 * The card for `need`: `{ node, paint }`. `paint` is for what changes many
 * times a second, how far a download is.
 */
export function needCard(frame, need) {
  const { say } = app;
  const node = make("section", { className: "home-need", "aria-label": say.label("sign.needsYou") });
  const label = (id) => say.label(id);
  let paint = () => {};

  const words = (text) => make("h2", { className: "need-words" }, text);
  const note = (text, isUrgent) => text && make("p", { className: `need-note${isUrgent ? " is-urgent" : ""}` }, text);
  const acts = (...pills) => make("div", { className: "need-acts" }, ...pills);
  const act = (id, then, more) => pill({ label: label(id), kind: "ink", does: "need", act: then, ...more });
  const quiet = (id, then, does = "not-now") => pill({ label: label(id), kind: "quiet", does, act: then });
  const show = (...parts) => node.append(...parts.filter(Boolean));

  function download() {
    const bar = progress(label("voice.progressLabel"));
    const far = make("span", { className: "need-far" });
    show(
      words(say.say("voice.downloading")),
      make("div", { className: "need-progress" }, bar, far),
      note(app.model.previousReady ? say.say("voice.previousReady") : ""),
      acts(quiet("cancel", () => attempt("cancel_install"), "need")),
    );
    paint = () => {
      if (!app.download) return;
      const { received, total, isStalled } = app.download;
      const part = total ? say.progress(received, total) : "";
      bar.fill(total ? received / total : 0, isStalled);
      attribute(bar, "aria-valuetext", part || null);
      write(far, !isStalled ? part : part ? say.say("voice.stalledProgress", { progress: part }) : say.label("voice.stalled"));
    };
  }
  const size = () => (app.model.downloadBytes ? say.say("voice.size", { size: say.size(app.model.downloadBytes) }) : "");

  const kinds = {
    microphone() {
      const isOff = need.state === "off";
      show(
        words(say.say(isOff ? "teach.micDenied" : "teach.micMissing")),
        note(say.say(isOff ? "setup.micOffText" : "setup.micMissingText")),
        acts(isOff ? act("setup.openSettings", () => attempt("open_microphone_settings")) : act("voice.retry", () => Promise.all([refresh.microphone(), refresh.microphones()]))),
      );
    },
    model() {
      if (need.state === "coming") return download();
      const isMissing = need.state === "missing";
      show(words(isMissing ? say.say("home.needsModel") : line(app.model.detail)), note(size()), acts(act("voice.download", startDownload)));
    },
    secondEar() {
      const { language, bytes } = need;
      show(words(say.say(language === "ru" ? "settings.secondEarRu" : "settings.secondEarEn")));
      if (need.coming) {
        const far = make("span", { className: "need-far" });
        show(far, acts(quiet("cancel", () => attempt("cancel_install"), "need")));
        paint = () => {
          if (!app.secondDownload) return;
          const { received, total } = app.secondDownload;
          write(far, total ? say.progress(received, total) : say.say("voice.downloading"));
        };
        return;
      }
      show(
        note(say.say("settings.secondEarOffer")),
        note(say.say("voice.size", { size: say.size(bytes) })),
        acts(act("voice.download", () => getSecondEar(language)), quiet("take.later", () => putSecondAway(language))),
      );
    },
    newerModel() {
      if (need.state === "coming") return download();
      const isMissing = need.state === "missing";
      show(
        words(isMissing ? say.say("home.newerModel") : line(app.model.detail)),
        note(isMissing ? say.say("voice.previousReady") : ""),
        note(size()),
        acts(act(isMissing ? "voice.downloadNew" : "voice.retry", startDownload), quiet("take.later", putNewerAway)),
      );
    },
    ask: () => show(words(say.say(need.notice)), acts(askPill())),
    keyStopped: () => show(words(say.say("notice.keyStopped")), acts(act("tray.quit", () => attempt("quit")))),
    voiceModel() {
      show(
        words(need.isComing ? say.say("voiceLock.gettingReady") : say.say("voiceLock.modelMissing", { size: say.size(VOICE_LOCK_BYTES) })),
        note(line(app.voiceLockProblem), true),
        !need.isComing && acts(act("voice.download", getVoiceLock)),
      );
    },
    voice: () => show(words(say.say("voiceLock.unreadable")), note(line(app.voiceLockProblem), true), acts(act("voiceLock.teach", () => frame.go({ name: "voice" })))),
    notPasted() {
      const { words: said, copied, keptNowhereElse } = app.waiting;
      const isCovered = app.preferences.coverHistory;
      const title = say.say("take.notPasted");
      show(
        isCovered ? words(title) : make("h2", { className: "need-note" }, title),
        !isCovered && own(said, "p", "need-words is-said"),
        // Nothing else has them then, so they cannot be put away.
        keptNowhereElse && note(say.say("take.notKept"), true),
        acts(copyPill({ label: label("take.copy"), copied: label("history.copied"), does: "need", act: () => copyWaiting(said) }), (copied || !keptNowhereElse) && quiet("take.later", () => attempt("take_block_later"))),
      );
    },
    file: () =>
      show(
        words(say.say(need.notice)),
        acts(quiet("stats.close", () => {
          invoke("put_notice_away", { notice: need.notice }).catch(() => {});
          app.notices = app.notices.filter((one) => one !== need.notice);
          tell("notices");
        }, "need")),
      ),
    noKey: () => show(make("ol", { className: "need-steps" }, [1, 2, 3, 4].map((step) => make("li", {}, say.say(`setup.keyStep${step}`))))),
  };
  kinds[need.kind]();
  paint();
  return { node, paint: () => paint() };
}
