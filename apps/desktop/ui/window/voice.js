// Teaches Ramble one voice: a line to read, and at the foot the voice as wind.
// The microphone is open only between Start and Stop, and closes when the page
// is left in any way: see lesson.js. The first run has the same lesson in it.
//
// Once the voice is known the page shows what that is good for: the lines that
// were just read, as Ramble writes them in a café with a stranger beside the
// person, and what it would have written without the voice. See cafe.rs.

import { app, attempt, complain, getVoiceLock, invoke, isVoiceLockComing, line, refresh, setMicrophone, setVoiceLock, VOICE_LOCK_BYTES } from "./app.js";
import { announce, changeWord, note, pill } from "./controls.js";
import { make, own, part, show, sign, write } from "./dom.js";
import { mayPlay } from "./game-rules.mjs";
import { doorLabel } from "./game.js";
import { CAFE, lesson } from "./lesson.js";
import { recorder } from "./recorder.js";
import { reedFoot } from "./reed-foot.js";
import { sound } from "./sound.js";
import { canVisitCafe, countWords, fresh, isListening, isSaid, LEADS, leadOf, LINES, parted, stageOf, withoutVoice, wordsRead } from "./voice-rules.mjs";
import { canDictate } from "./welcome-rules.mjs";

export function voicePage(frame) {
  const page = theLesson({
    leave: () => frame.leave(),
    toGame: () => {
      if (!app.voiceLock.enabled) setVoiceLock(true);
      frame.go({ name: "game" });
    },
  });
  return {
    ...page,
    close() {
      page.close();
      lesson.forget();
    },
  };
}

/** A key that is held presses a button once: Start would become Stop and Start again. */
export function pressOnce(node) {
  node.addEventListener("keydown", (event) => {
    if (event.repeat && ["Enter", " "].includes(event.key) && event.target.closest("button")) event.preventDefault();
  });
  return node;
}

/** Which microphone hears, as an underlined word. "System default" follows whatever the computer uses. */
export function microphoneWord() {
  const { inUse, chosen, list } = app.microphones;
  const name = app.say.label("settings.microphone");
  return changeWord({
    value: inUse ?? name, name, does: "microphone", isName: Boolean(inUse),
    items: () => [
      { label: app.say.label("tray.systemDefault"), isChosen: chosen === null, act: () => setMicrophone(null) },
      ...list.map(({ id, name: label }) => ({ label, isName: true, isChosen: id === chosen, act: () => setMicrophone(id) })),
    ],
  });
}

/** A sentence that changes in its place: there is room for the longest of `ids`, so nothing under it moves. */
function steady(node, ids) {
  const room = ids.map((id) => make("span", { className: "steady-room", "aria-hidden": "true", dataset: { words: app.say.say(id) } }));
  return make("div", { className: "steady" }, node, room);
}

/**
 * The lesson, on a page of its own or in the first run. `leave()` goes back
 * from it. `isOver`: it was read already, and only the café is still to come.
 */
export function theLesson({ leave, isOver = false, toGame = null }) {
  // One microphone, one job: a recording that runs waits.
  if (recorder.kind === "voice") recorder.stopHearing();
  // Known already, and only the model has to come: there is nothing to read then.
  let isKnown = isOver || (app.voiceLock.hasProfile && !app.voiceLock.unreadable && !app.voiceLock.modelReady);
  let cafe = null; // what Ramble writes there: { withVoice, without, seconds }
  let isAsked = false;

  const foot = reedFoot();
  const lead = make("h1", { className: "lesson-lead" });
  const read = make("span");
  const rest = make("span", { className: "is-unread" });
  const text = make("p", { className: "lesson-line", dir: "auto" }, read, rest);
  const counter = make("span", { className: "lesson-count" });
  const line1 = steady(text, LINES);
  const inCafe = part(make("div", { className: "cafe" }));
  const model = part(make("div", { className: "lesson-model" }));
  const buttons = part(make("div", { className: "lesson-buttons" }));
  const problem = part(make("div"));
  const privacy = make("p", { className: "lesson-privacy" });
  const node = pressOnce(make("div", { className: "page lesson" },
    make("div", { className: "scroller" }, make("div", { className: "column" }, steady(lead, LEADS), line1, inCafe.host, model.host, buttons.host, problem.host, privacy)),
    foot.node));

  const start = () => lesson.start();
  function again() {
    isKnown = false;
    leaveCafe();
    start();
  }
  function leaveCafe() {
    cafe = null;
    isAsked = false;
    lesson.forget();
  }
  /** Asked once, and only an answer changes the page: without one it stays as it is. */
  async function visitCafe() {
    isAsked = true;
    const words = await invoke("lesson_in_a_cafe").catch(() => null);
    if (!words || isClosed || !isAsked) return;
    cafe = words;
    paint();
    announce(`${lead.textContent} ${words.withVoice}`);
  }
  const play = pill({ icon: "ic-play", label: app.say.label("page.play"), does: "play-cafe", act: () => sound.toggle({ id: CAFE, seconds: cafe.seconds }) });
  let wasPlaying = false;
  const quiet = sound.on(() => {
    const isPlaying = sound.id === CAFE && sound.isPlaying;
    if (isPlaying === wasPlaying) return;
    wasPlaying = isPlaying;
    play.replaceChildren(sign(isPlaying ? "ic-pause" : "ic-play"), make("span", {}, app.say.label(isPlaying ? "page.pause" : "page.play")));
  });
  function done() {
    // Taught, so from now on only this voice is written.
    if (!app.voiceLock.enabled) setVoiceLock(true);
    leave();
  }
  const isDenied = () => lesson.now.problem?.id === "teach.micDenied";

  const notNow = () => pill({ label: app.say.label("teach.skip"), kind: "quiet", does: "leave", act: leave });
  const press = (id, does, act, more) => pill({ label: app.say.label(id), kind: "ink", does, act, ...more });
  function buttonsFor(stage, door) {
    switch (stage) {
      case "listening":
        return [press("meetings.stop", "stop", () => lesson.stop()), notNow(), counter];
      case "taught":
        return [
          press("wizard.done", "done", done),
          door && pill({ label: door, kind: "soft", does: "play-game", act: toGame }),
          cafe && play,
          pill({ label: app.say.label("teach.again"), kind: cafe ? "quiet" : "soft", does: "again", act: again }),
        ];
      case "needsModel":
        return [press(app.voiceLockProblem ? "voice.retry" : "voice.download", "get-model", () => getVoiceLock()), notNow()];
      case "getting":
        // Inside the download of the speech model it cannot be stopped alone.
        return [app.isGettingVoiceLock && pill({ label: app.say.label("cancel"), does: "cancel-model", act: () => attempt("cancel_install") }), notNow()];
      default:
        if (stage === "stopped" && isDenied() && app.platform.os === "windows") return [press("setup.openSettings", "open-settings", () => attempt("open_microphone_settings")), notNow()];
        return [press("teach.start", "start", start, { "aria-disabled": stage === "starting" ? "true" : undefined }), notNow(), microphoneWord()];
    }
  }
  function modelNews(stage) {
    if (stage === "getting") return make("strong", {}, app.say.say("teach.modelComing"));
    if (stage !== "needsModel") return [];
    const problem = app.voiceLockProblem;
    return [
      make("strong", {}, app.say.say(problem ? "teach.modelFailed" : "teach.modelNeeded")),
      make("span", {}, problem ? line(problem) : app.say.say("voice.size", { size: app.say.size(VOICE_LOCK_BYTES) })),
    ];
  }

  let isClosed = false;
  let shown = null; // the stage that is on the page
  function paint(changed) {
    if (changed) foot.paint(changed);
    const { modelReady } = app.voiceLock;
    // Allowed in the settings of the system: Start is there again.
    if (changed?.has("microphone") && app.microphone === "ready" && lesson.now.phase === "stopped" && isDenied()) return lesson.stop();
    if (changed?.has("focus") && app.isFocused && isDenied()) refresh.microphone();
    const stage = stageOf(lesson.now, { modelReady, isComing: isVoiceLockComing(), isKnown });
    // The model has come for a voice that is known.
    if (stage === "taught" && isKnown && shown !== "taught" && !app.voiceLock.enabled) setVoiceLock(true);

    if (!isAsked && canVisitCafe({ stage, wasRead: lesson.wasRead, canWrite: canDictate(app.model), language: app.say.language })) visitCafe();
    write(lead, line(leadOf(stage, lesson.now, cafe)));
    lead.classList.toggle("is-advice", stage === "stopped" || Boolean(lesson.now.advice));
    readOn(stage);
    const hadKeyboard = node.contains(document.activeElement);
    model.draw([app.say, stage, app.voiceLockProblem], () => modelNews(stage));
    show(line1, !cafe);
    inCafe.draw([app.say, cafe], () => {
      const other = cafe && withoutVoice(cafe);
      return cafe && [own(cafe.withVoice, "p", "cafe-with"), other && make("p", { className: "cafe-over" }, app.say.say(other.id)), other?.text && own(other.text, "p", "cafe-without")];
    });
    const canPlay = Boolean(toGame) && stage === "taught" && mayPlay({ voiceLock: app.voiceLock, model: app.model, language: app.say.language });
    const door = canPlay ? doorLabel(app.say.language, () => !isClosed && paint()) : null;
    buttons.draw([app.say, stage, app.voiceLockProblem, app.isGettingVoiceLock, app.microphones, app.platform, cafe, door], () => buttonsFor(stage, door));
    problem.draw([app.problem], () => (app.problem ? note(line(app.problem)) : []));
    write(privacy, app.say.say(cafe ? "cafe.made" : "teach.privacy"));
    show(privacy, cafe !== null || ["ready", "starting"].includes(stage));
    if (stage === shown) return;
    const before = shown;
    shown = stage;
    node.dataset.stage = stage;
    foot.listen(isListening(stage));
    // Its button is gone: the next one has the keyboard.
    if (hadKeyboard && !node.contains(document.activeElement)) land();
    if (before && isSaid(stage)) announce(lead.textContent);
  }
  /** What comes many times a second: the line that is read, and how much was heard. */
  function readOn(stage) {
    const whole = app.say.say(LINES[lesson.now.line]);
    const [was, left] = isListening(stage) ? parted(whole, wordsRead(lesson.now, countWords(whole))) : [whole, ""];
    write(read, was);
    write(rest, left);
    write(counter, app.say.say("teach.counter", { n: String(Math.floor(lesson.now.enrolled)) }));
  }
  let heard = lesson.now;
  lesson.heard = (level) => {
    const { phase, advice, problem } = lesson.now;
    const isSame = phase === heard.phase && advice === heard.advice && problem === heard.problem;
    heard = lesson.now;
    if (phase === "listening") foot.level(level);
    if (isSame) readOn(shown);
    else paint();
  };
  function land() {
    (buttons.host.querySelector(".pill.is-ink") ?? buttons.host.querySelector("button"))?.focus({ preventScroll: true });
  }

  lesson.now = heard = fresh(app.voiceLock);
  paint();
  return {
    node,
    paint,
    land,
    close() {
      isClosed = true;
      quiet();
      if (sound.id === CAFE) sound.letGo();
      lesson.heard = () => {};
      lesson.stop();
      foot.close();
      // It was said here, and has no place over the next page.
      if (app.problem) complain(null);
    },
  };
}
