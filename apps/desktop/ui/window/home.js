// Home: what Ramble does in one large sentence, whose words are its settings,
// and the days below. While the person speaks the words come under the
// sentence, and the reeds and the red sun stand where the days were.

import { grow } from "../field.js";
import { app, invoke, isVoiceLockComing, listen, on, refresh, setMicrophone, setVoiceLock, tell, VOICE_LOCK_BYTES, whoIsHeard } from "./app.js";
import { changeWord } from "./controls.js";
import { make, part, show, write } from "./dom.js";
import { homeKey } from "./home-key.js";
import { aboutVoice, capital, dayOf, isKeyDown, isOpen, isTaking, liveTail, needsLesson, sentenceWords, underSentence } from "./home-rules.mjs";
import { isNewerPutAway, madeOf, needCard, secondOffer } from "./needs.js";
import { needs } from "./needs.mjs";
import { numbersFoot } from "./numbers-field.js";

// ---------- what outlives the page ----------

/** The window is on the screen. This page is made anew when it is closed, for the next time. */
let isSeen = true;
/** The control that led to the picture of the year. It has the keyboard again when the person comes back. */
let leftBy = null;
/** Words that did not land, as the floating block has them: `{ words, copied, keptNowhereElse }`. */
app.waiting = null;

/** The reeds and the sun of a dictation. There is one field, for a new one would never be let go of. */
const stage = make("canvas", { className: "home-stage", "aria-hidden": "true" });
let field = null;
let isGrown = false;
function grown(phase) {
  if (!isTaking(phase) && !isGrown) return;
  field ??= grow(stage, { size: "stage", seed: 7 });
  isGrown = isTaking(phase);
  // The sun is red for as long as the microphone is open, and not before.
  field.phase(isOpen(phase) ? "listening" : isGrown ? "writing" : "resting", isOpen(phase) && phase !== "starting");
}
function cleared() {
  if (isGrown) field.clear();
  isGrown = false;
}
listen("take-level", (level) => {
  if (isGrown && isOpen(app.phase)) field.level(level);
});

on(async (changed) => {
  if (changed.has("hidden")) isSeen = false;
  if (changed.has("shown")) isSeen = true;
  if (!changed.has("phase")) return;
  if (["noMicrophone", "microphonePermission"].includes(app.phase)) refresh.microphone();
  const block = app.phase === "waiting" ? await invoke("take_block").catch(() => null) : null;
  const next = block?.kind === "waiting" && app.phase === "waiting" ? block : null;
  if (next === app.waiting) return;
  app.waiting = next;
  tell("waiting");
});

// ---------- the page ----------

export function homePage(frame) {
  const { say } = app;
  const hold = make("span", { className: "sentence-line" });
  const hears = make("span", { className: "sentence-line" });
  const lines = make("div", { className: "home-under" });
  const fresh = make("span");
  const quiet = make("span", { className: "is-quiet" });
  const words = make("p", { className: "home-said", dir: "auto", hidden: true }, make("span", {}, quiet, fresh));
  const cards = make("div", { className: "home-card" });
  const top = make("div", { className: "home-top" }, make("div", { className: "home-words" }, make("h1", { className: "sentence" }, hold, hears), lines, words, cards));
  const foot = numbersFoot(frame, () => isSeen, (does) => {
    leftBy = does;
    frame.go({ name: "year" });
  });
  let cameFrom = leftBy;
  leftBy = null;
  const node = make("div", { className: "page home" }, top, foot.node, stage);
  const parts = { hold: part(hold), hears: part(hears), lines: part(lines), cards: part(cards) };

  // ---------- the sentence ----------
  let cap = null;
  /** The words of a sentence with its controls among them. `controls[name](isFirst)` makes one. */
  const sentence = (id, controls) =>
    sentenceWords(say.say(id)).flatMap((word, at) => {
      const pieces = word.map((piece, index) => (piece.slot ? controls[piece.slot](at === 0 && index === 0) : piece.text));
      return [at > 0 && " ", word.some(({ slot }) => slot) ? make("span", { className: "sentence-word" }, ...pieces) : pieces.join("")];
    });

  function theKey(isFirst) {
    cap?.close();
    const name = say.say(`key.${app.hotkey.id}`);
    cap = homeKey(isFirst ? capital(name, say.locale) : name);
    return cap.node;
  }
  /** Which microphone hears. The system's own choice follows whatever the system uses. */
  function theMicrophone() {
    const { inUse } = app.microphones;
    const name = say.label("settings.microphone");
    return changeWord({
      value: inUse ?? name, name, isName: inUse !== null, does: "microphone",
      items() {
        refresh.microphones();
        const { chosen, missing, list } = app.microphones;
        return [
          { label: say.label("tray.systemDefault"), hint: chosen === null || missing ? inUse : null, isChosen: chosen === null, does: "microphone-default", act: () => chosen !== null && setMicrophone(null) },
          missing && { label: missing, isName: true, isChosen: true, isDisabled: true },
          ...list.map(({ id, name }) => ({ label: name, isName: true, isChosen: id === chosen, does: `microphone-${id}`, act: () => id !== chosen && setMicrophone(id) })),
        ].filter(Boolean);
      },
    });
  }
  /** Whose words are written. */
  function whoIsMeant(isFirst) {
    const isOnly = whoIsHeard() === "only";
    const value = say.label(isOnly ? "home.onlyYou" : "home.everyone");
    const toLesson = () => frame.go({ name: "voice" });
    return changeWord({
      value: isFirst ? capital(value, say.locale) : value, name: say.label("settings.hears"), does: "who",
      items() {
        const about = aboutVoice(app.voiceLock, isVoiceLockComing(), VOICE_LOCK_BYTES);
        const hint = about && say.say(about.id, about.bytes ? { size: say.size(about.bytes) } : about.values);
        return [
          { label: say.label("stage.onlyMe"), hint, isChosen: isOnly, does: "who-only", act: () => (isOnly ? null : needsLesson(app.voiceLock) ? toLesson() : setVoiceLock(true)) },
          // While Ramble learns a voice it hears everyone, and this ends the learning.
          { label: say.label("stage.everyone"), isChosen: !isOnly, does: "who-everyone", act: () => app.voiceLock.enabled && setVoiceLock(false) },
          null,
          { label: say.say("settings.teachMyVoice"), does: "who-teach", act: toLesson },
        ];
      },
    });
  }
  function paintSentence() {
    show(hold, Boolean(app.hotkey));
    parts.hold.draw([app.hotkey?.id], () => (app.hotkey ? sentence("home.hold", { key: theKey }) : []));
    parts.hears.draw([app.microphones, whoIsHeard()], () => sentence("home.hears", { microphone: theMicrophone, who: whoIsMeant }));
  }

  // ---------- the real key: while this window has the keyboard, the drawn one goes down with it at once ----------
  let isHeld = false;
  const isHandsFree = () => app.phase === "handsFree";
  function onKey(event) {
    if (event.code !== app.hotkey?.code || event.repeat) return;
    isHeld = event.type === "keydown";
    paintTake();
  }
  const onBlur = () => {
    isHeld = false;
    paintTake();
  };
  addEventListener("keydown", onKey, true);
  addEventListener("keyup", onKey, true);
  addEventListener("blur", onBlur);

  // ---------- under the sentence ----------
  const firstControl = () => top.querySelector('[data-does="key"], [data-does="microphone"]') ?? frame.host.querySelector("#sheet");
  function paintTake() {
    const taking = isTaking(app.phase);
    cap?.setDown(isKeyDown({ phase: app.phase, isHeld, isHandsFree: isHandsFree() || app.notices.includes("notice.toggleOnly") }));

    const said = taking && !app.preferences.coverHistory ? liveTail(app.liveWords) : liveTail("");
    const hasWords = Boolean(said.fresh);
    // What was said leaves the page with the dictation.
    write(quiet, said.quiet);
    write(fresh, said.fresh);
    show(words, hasWords);
    show(lines, !hasWords);
    node.classList.toggle("is-taking", taking);
    if (taking && (foot.node.contains(document.activeElement) || cards.contains(document.activeElement))) firstControl()?.focus({ preventScroll: true });
    foot.node.inert = taking;
    show(cards, !taking);

    const { voiceLock } = app;
    const under = underSentence({
      phase: app.phase, isHandsFree: isHandsFree(), hasKey: Boolean(app.hotkey), key: app.hotkey && say.say(`key.${app.hotkey.id}`), notices: app.notices,
      isMicrophoneGone: Boolean(app.microphones.missing), learned: whoIsHeard() === "learning" ? Math.floor(voiceLock.enrolledSeconds || 0) : null,
    });
    const problem = app.voiceLockProblem;
    if (problem && !taking && !["voiceModel", "voice"].includes(need?.kind)) under.push({ id: problem.id, values: problem.with, isProblem: true });
    parts.lines.draw([JSON.stringify(under)], () =>
      under.map(({ id, values, isProblem }) =>
        make("p", { className: isProblem ? "is-problem" : "", role: isProblem ? "status" : undefined }, isProblem && make("i", { className: "sg need", "aria-hidden": "true" }), make("span", {}, say.say(id, values)))));
    // The colours of a canvas are known once it stands on the page.
    if (isSeen && node.isConnected) grown(app.phase);
  }

  // ---------- what needs the person ----------
  let need = null;
  let card = null;
  function paintNeed() {
    need = needs({
      microphone: app.microphone, model: app.model, isDownloading: app.download !== null, notices: app.notices, hasKey: Boolean(app.hotkey),
      voiceLock: app.voiceLock, isVoiceLockComing: isVoiceLockComing(), waiting: app.waiting, isNewerPutAway: isNewerPutAway(),
    })[0] ?? secondOffer();
    const hadFocus = cards.contains(document.activeElement);
    node.classList.toggle("has-need", need !== null);
    parts.cards.draw(need ? madeOf(need) : [], () => {
      card = need && needCard(frame, need);
      return card?.node;
    });
    if (hadFocus && !cards.contains(document.activeElement)) {
      (cards.querySelector("button:not(:disabled)") ?? firstControl())?.focus({ preventScroll: true });
    }
    card?.paint();
  }

  /** The days are of today: it may have become another day since they were counted. */
  const isOutOfDate = () => app.numbers && app.numbers.today !== dayOf(new Date());

  paintNeed();
  paintSentence();
  paintTake();
  foot.paint();
  // The page is put on the sheet as soon as it is made.
  queueMicrotask(() => {
    if (!isSeen || !node.isConnected) return;
    grown(app.phase);
    foot.begin();
  });

  return {
    node,
    paint(changed) {
      const has = (...names) => names.some((name) => changed.has(name));
      if (has("shown", "focus") && isOutOfDate()) refresh.numbers();
      // Back from the switch of the system, or something was plugged in.
      if (has("focus", "microphones") && app.isFocused && app.microphone !== "ready") refresh.microphone();
      if (has("microphone", "model", "notices", "hotkey", "voiceLock", "waiting", "preferences")) paintNeed();
      if (has("hotkey", "microphones", "voiceLock")) paintSentence();
      if (has("phase", "liveWords", "hotkey", "notices", "microphones", "voiceLock", "preferences", "shown")) paintTake();
      if (has("numbers", "shown")) foot.paint();
    },
    land() {
      (node.querySelector(`[data-does="${cameFrom}"]`) ?? frame.host.querySelector("#sheet")).focus({ preventScroll: true });
      cameFrom = null;
    },
    close() {
      removeEventListener("keydown", onKey, true);
      removeEventListener("keyup", onKey, true);
      removeEventListener("blur", onBlur);
      cap?.close();
      foot.close();
      cleared();
    },
  };
}
