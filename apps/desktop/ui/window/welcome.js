// The first run: what Ramble is in one sentence, the three things it needs, and
// a first dictation into a field of this page. The reeds at the foot grow with
// the download. It is alone in the window, so it says its own problems. What
// stands when is decided in welcome-rules.mjs.

import { app, attempt, complain, downloadNews, isVoiceLockComing, line, listen, on, refresh, setHotkey, startDownload } from "./app.js";
import { announce, changeWord, note, pill, progress } from "./controls.js";
import { attribute, direct, make, part, show, sign, write } from "./dom.js";
import { isPlainKey } from "./keys.mjs";
import { lesson } from "./lesson.js";
import { reedFoot } from "./reed-foot.js";
import { canVisitCafe } from "./voice-rules.mjs";
import { microphoneWord, theLesson } from "./voice.js";
import { begins, canDictate, canTry, DONE, exit, FORMER, growth, hasLanded, isBusy, isFirstRun, keyStep, microphoneStep, modelStep, otherNotices, trial, voiceStep } from "./welcome-rules.mjs";

// ---------- when it is there ----------

const isDone = () => {
  try {
    return localStorage.getItem(DONE) === "1";
  } catch {
    return false;
  }
};
function finish() {
  try {
    localStorage.setItem(DONE, "1");
    for (const key of FORMER) localStorage.removeItem(key);
  } catch {}
}
const now = () => ({
  isDone: isDone(),
  model: app.model,
  hotkey: app.hotkey,
  keyBlocked: app.notices.includes("notice.noKey"),
  dictations: app.history.length,
  recordings: app.recordings.length,
  // Counted also where nothing is kept.
  counted: app.numbers?.words ?? 0,
});

/** Asked once at the start. Whoever is past the first run stays past it: deleting everything later does not bring it back. */
export function beginsWithWelcome() {
  const is = now();
  if (begins(is)) return true;
  if (!is.isDone && is.dictations + is.recordings + is.counted > 0) finish();
  return false;
}

// ---------- one visit ----------

/** What outlives a change of the language, and nothing else: the page is made anew then. */
const fresh = () => ({ isTeaching: false, isInCafe: false, text: "", heardTake: false, landed: false });
let visit = fresh();
/** The window, while the first run is not over. */
let first = null;

on((changed) => {
  if (changed.has("hidden")) {
    // All three are there, and the window was closed: that is a way to finish as well.
    if (first && exit(conditions(false)) === "start") finish();
    visit = fresh();
  } else if (changed.has("shown") && first) {
    // Closed in the middle, and opened again: it goes on.
    if (isFirstRun(now())) first.go({ name: "welcome" });
    else first = null;
  }
});

const conditions = (isReplay) => ({ isReplay, microphone: app.microphone, hotkey: app.hotkey, notices: app.notices, model: app.model, download: app.download });

let shownField = null; // the field of the page that is open
listen("take-level", (level) => shownField?.level(level));

export function welcomePage(frame, page) {
  const isReplay = Boolean(page.isReplay);
  if (!isReplay) first = frame;
  const node = make("div", { className: "page-host" });
  let view = null;

  function draw() {
    view?.close();
    view = visit.isTeaching ? theLesson({ leave: () => teach(false), isOver: visit.isInCafe }) : steps({ isReplay, leave, teach: () => teach(true), visitCafe: () => teach(true, true) });
    node.replaceChildren(view.node);
  }
  function teach(isTeaching, isInCafe = false) {
    Object.assign(visit, { isTeaching, isInCafe });
    draw();
    if (isTeaching) view.land();
    else view.land("teach");
  }
  /** Out of it, to Home or back to Settings. */
  function leave(then = null) {
    complain(null);
    visit = fresh();
    if (!isReplay) {
      finish();
      first = null;
    }
    if (then) frame.go(then);
    else if (isReplay) frame.leave();
    else frame.go({ name: "home" });
  }

  // The keys of the window are off here, so these are its own.
  function key(event) {
    if (event.defaultPrevented || !isPlainKey(event) || document.querySelector(".menu")) return;
    if (event.key === "Escape") {
      if (visit.isTeaching) teach(false);
      else if (isReplay) leave();
      else return;
    } else if (event.key === "Enter" && !event.target.closest("button, input, textarea, a")) {
      const main = node.querySelector(".pill.is-ink:not(:disabled)");
      if (!main) return;
      main.click();
    } else return;
    event.preventDefault();
  }
  document.addEventListener("keydown", key);

  draw();
  return {
    node,
    paint: (changed) => view.paint(changed),
    land: () => view.land(),
    close() {
      document.removeEventListener("keydown", key);
      view.close();
      lesson.forget();
    },
  };
}

// ---------- the list of what it needs ----------

/** One thing: what it is for, where it stands, and its button or its check mark. */
function step(name, title) {
  const words = make("h2", { className: "step-name" }, app.say.say(title));
  const hint = make("div", { className: "step-hint" });
  const control = make("div", { className: "step-control" });
  const more = make("div", { className: "step-more" });
  const node = make("li", { className: "step", dataset: { step: name } }, make("div", { className: "step-words" }, words, hint), control, more);
  return { node, hint, control: part(control), hints: part(hint), more: part(more) };
}
const tick = () => make("span", { className: "step-done", role: "img", "aria-label": app.say.label("sign.done") }, sign("il-check"));
const small = (id) => make("p", {}, app.say.say(id));

function steps({ isReplay, leave, teach, visitCafe }) {
  const { say } = app;
  const foot = reedFoot();
  const press = (label, does, act, more) => pill({ label, kind: "ink", does, act, ...more });

  const microphone = step("microphone", "welcome.hear");
  const key = step("key", "welcome.type");
  const model = step("model", "welcome.know");
  const tried = step("try", "welcome.try");
  const voice = step("voice", "welcome.voice");
  const field = make("textarea", { className: "well step-field", rows: 2, "aria-label": say.label("try.field"), placeholder: say.say("quote", { text: say.say("try.sentencePhrase") }), value: visit.text, spellcheck: false, dataset: { does: "practice" } });
  direct(field);
  tried.node.append(field);
  const bar = progress(say.label("voice.progressLabel"));

  const language = changeWord({
    value: say.languages.find(({ code }) => code === say.language)?.name ?? say.language, name: say.label("language.title"), does: "language", isName: true,
    items: () => say.languages.map(({ code, name }) => ({ label: name, lang: code, isName: true, isChosen: code === say.language, act: () => attempt("set_language", { code }) })),
  });
  const notes = part(make("div", { className: "welcome-notes" }));
  const wayOut = part(make("div", { className: "way-out" }));
  const node = make("div", { className: "page welcome" },
    make("div", { className: "scroller" },
      make("div", { className: "welcome-language" }, sign("il-globe"), language),
      make("div", { className: "welcome-words" },
        make("h1", {}, say.say("welcome.gesture")),
        make("p", { className: "welcome-lead" }, say.say("welcome.lead")),
        make("ul", { className: "steps-list" }, [microphone, key, model, tried, voice].map((one) => one.node)),
        notes.host, wayOut.host)),
    foot.node);

  /** Asked again: a press shows that it was heard, also when nothing changed. */
  async function askAgain(button) {
    const hadKeyboard = document.activeElement === button;
    button.disabled = true;
    await Promise.all([refresh.microphone(), refresh.microphones()]);
    if (button.isConnected) {
      button.disabled = false;
      announce(microphone.hint.textContent);
    }
    if (hadKeyboard && document.activeElement === document.body) land();
  }

  function paintMicrophone() {
    const { hint, isDone, act } = microphoneStep(app.microphone);
    const hadKeyboard = microphone.node.contains(document.activeElement);
    microphone.hints.draw([hint, app.microphones], () => (hint ? say.say(hint) : microphoneWord()));
    const drawn = microphone.control.draw([act, app.platform.os], () => {
      if (isDone) return tick();
      if (act === "settings" && app.platform.os === "windows") return press(say.label("setup.openSettings"), "open-settings", () => attempt("open_microphone_settings"));
      const retry = say.label("voice.retry");
      return press(retry, "ask-microphone", askAgain, { "aria-label": `${retry}: ${say.label("settings.microphone")}` });
    });
    if (drawn && hadKeyboard && !microphone.node.contains(document.activeElement)) {
      (microphone.node.querySelector("button:not(:disabled)") ?? node.querySelector(".pill.is-ink:not(:disabled), .way-out button:not(:disabled)"))?.focus({ preventScroll: true });
    }
  }

  const KEYS = ["rightControl", "rightAlt", "rightShift", "leftControl"];
  const keyWord = () => changeWord({
    value: say.say(`key.${app.hotkey.id}`), name: say.label("dictating.key"), does: "key",
    items: () => KEYS.map((id) => ({ label: say.say(`key.${id}`), isChosen: id === app.hotkey.id, act: () => setHotkey(id) })),
  });
  function paintKey() {
    const { hint, isDone, steps, notes: limits } = keyStep(app);
    key.hints.draw([hint, app.hotkey?.id], () => {
      const sentence = make("span");
      if (hint === "try.how") say.into(sentence, hint, { key: keyWord() });
      else write(sentence, say.say(hint));
      return sentence;
    });
    key.control.draw([isDone], () => (isDone ? tick() : []));
    key.more.draw([steps.length, limits.join()], () => [steps.length > 0 && make("ol", {}, steps.map((id) => make("li", {}, say.say(id)))), limits.map(small)]);
  }

  function paintModel() {
    const { hint, isDone, act, share, notes: limits } = modelStep({ ...app, language: say.language });
    const hadKeyboard = model.node.contains(document.activeElement);
    if (share !== null) {
      bar.fill(share, app.download.isStalled);
      const news = downloadNews();
      bar.title = news;
      attribute(bar, "aria-valuetext", news || null);
    }
    const sentence = typeof hint === "object" ? line(hint) : say.say(hint, share === null ? {} : { share: say.number(share, { style: "percent" }), progress: say.progress(app.download.received, app.download.total) });
    write(model.hint, sentence);
    const drawn = model.control.draw([act, isDone, act === "get" && app.model.downloadBytes], () => {
      if (isDone) return tick();
      const title = say.label("voice.title");
      if (act === "cancel") {
        const stopLabel = say.label("cancel");
        return [bar, pill({ label: stopLabel, "aria-label": `${stopLabel}: ${title}`, kind: "quiet", does: "cancel-download", act: () => attempt("cancel_install") })];
      }
      const size = say.size(app.model.downloadBytes);
      const actionLabel = act === "again" || !size ? say.label(act === "again" ? "voice.retry" : "voice.download") : say.say("welcome.download", { size });
      return press(actionLabel, "download", () => startDownload(), { "aria-label": act === "again" ? `${actionLabel}: ${title}` : undefined });
    });
    // What it says is new, and so is the button under the keyboard.
    if (drawn && hadKeyboard && !model.node.contains(document.activeElement)) (model.node.querySelector("button") ?? node.querySelector(".way-out button"))?.focus({ preventScroll: true });
    model.more.draw([limits.join()], () => limits.map(small));
  }

  let couldTry = null;
  function paintTry() {
    const can = canTry(app);
    show(tried.node, can);
    const { sign: mark, hint } = trial({ phase: app.phase, landed: visit.landed });
    const keyName = app.hotkey ? say.say(`key.${app.hotkey.id}`) : "";
    tried.hints.draw([mark, hint, keyName], () => [mark && make("i", { className: mark === "live" ? "live-dot" : `sg ${mark}`, "aria-hidden": "true" }), make("span", {}, say.say(hint, { key: keyName }))]);
    tried.control.draw([visit.landed, visit.text !== ""], () => {
      const clearLabel = say.label("try.clear");
      return [
        visit.text !== "" && pill({ label: clearLabel, "aria-label": `${clearLabel}: ${say.label("try.field")}`, kind: "quiet", does: "clear", act: clear }),
        visit.landed && tick(),
      ];
    });
    // It opened just now: the first dictation has somewhere to land.
    if (can && couldTry === false && !node.contains(document.activeElement?.closest("button, input, textarea"))) field.focus({ preventScroll: true });
    couldTry = can;
  }
  /**
   * It is one line high until more than that was said. Empty it is not
   * measured: before the window has a width its example would count, one letter
   * under the other, and hold Start out of sight.
   */
  function fit() {
    field.style.height = "";
    if (field.value && field.scrollHeight > field.clientHeight) field.style.height = `${Math.min(field.scrollHeight, 4 * field.clientHeight)}px`;
  }
  function type() {
    visit.text = field.value;
    direct(field);
    fit();
    if (!visit.landed && hasLanded(visit)) {
      visit.landed = true;
      paintTry();
      announce(tried.hint.textContent);
    } else paintTry();
  }
  function clear() {
    field.value = "";
    type();
    field.focus();
  }
  field.addEventListener("input", type);

  function paintVoice() {
    const { isShown, isDone, isWaiting } = voiceStep({ ...app, isComing: isVoiceLockComing() });
    const hadKeyboard = voice.node.contains(document.activeElement);
    show(voice.node, isShown);
    write(voice.hint, say.say(isDone ? "teach.known" : isWaiting ? "teach.modelComing" : "welcome.voiceNote"));
    // Taught while the speech model was still on its way: now it can be tried.
    const canVisit = isDone && canVisitCafe({ stage: "taught", wasRead: lesson.wasRead, canWrite: canDictate(app.model), language: say.language });
    const drawn = voice.control.draw([isDone, isWaiting, canVisit], () => {
      if (isDone) return [canVisit && pill({ label: say.label("cafe.offer"), does: "visit-cafe", act: visitCafe }), tick()];
      const teachLabel = say.label("voiceLock.teach");
      return pill({ label: teachLabel, "aria-label": `${teachLabel}: ${say.say("welcome.voice")}`, does: "teach", isDisabled: isWaiting, act: teach });
    });
    if (drawn && hadKeyboard && !voice.node.contains(document.activeElement)) {
      (voice.node.querySelector("button:not(:disabled)") ?? node.querySelector(".way-out button:not(:disabled)"))?.focus({ preventScroll: true });
    }
  }

  function paintWayOut() {
    const way = exit(conditions(isReplay));
    wayOut.draw([way, isBusy(app.phase)], () => [
      press(say.label(way === "done" ? "wizard.done" : "teach.start"), "leave", () => leave(), { isLarge: true, isDisabled: way === "notYet" || isBusy(app.phase) }),
      way === "notYet" && pill({ label: say.label("teach.skip"), kind: "quiet", isLarge: true, does: "not-now", act: () => leave() }),
      way !== "notYet" && pill({ label: say.label("try.seeAll"), kind: "quiet", isLarge: true, does: "see-all", isDisabled: isBusy(app.phase), act: () => leave({ name: "guide" }) }),
    ]);
  }

  let lastProblem = null;
  function paint(changed) {
    if (changed) foot.paint(changed);
    // The person comes back from fixing it, or plugged one in.
    if (app.microphone !== "ready" && ((changed?.has("focus") && app.isFocused) || changed?.has("microphones"))) refresh.microphone();
    if (changed?.has("phase")) {
      const isOpen = ["listening", "handsFree"].includes(app.phase);
      if (isOpen && canTry(app)) {
        visit.heardTake = true;
        // Its words go where the keyboard is.
        if (document.activeElement !== field) field.focus();
      }
      foot.listen(isOpen);
    }
    paintMicrophone();
    paintKey();
    paintModel();
    paintTry();
    paintVoice();
    paintWayOut();
    notes.draw([app.problem, otherNotices(app.notices).join()], () => [app.problem && note(line(app.problem)), otherNotices(app.notices).map((id) => note(say.say(id)))]);
    if (app.problem && app.problem !== lastProblem) announce(line(app.problem));
    lastProblem = app.problem ?? null;
    foot.grown(growth(app));
  }

  /** The keyboard goes to what is to be done next, or to the control that `does` names. */
  function land(does = null) {
    const next = does ? node.querySelector(`[data-does="${does}"]`) : null;
    (next ?? node.querySelector(".pill.is-ink:not(:disabled)") ?? node.querySelector(".way-out button:not(:disabled)"))?.focus({ preventScroll: true });
  }
  paint();
  queueMicrotask(fit); // once it stands on the page
  shownField = foot;
  return {
    node,
    paint,
    land,
    close() {
      shownField = null;
      foot.close();
    },
  };
}
