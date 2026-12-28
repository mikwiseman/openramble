// The Record button: it starts a recording, and pauses and stops it in the same
// place. A click records, holding it down records until it is let go. Over it
// stands what the window has to say for a moment.

import { app, complain, line, on, tell } from "./app.js";
import { announce, ask, clock, openMenu, pill } from "./controls.js";
import { attribute, make, part, show, write } from "./dom.js";
import { hasRecordButton } from "./place.mjs";
import { recorder } from "./recorder.js";

/** The person was told once what a recording with the computer's sound means. */
const TOLD = "openramble.toldAboutBoth";
/** So long it stays over the button what became of a recording. */
const STAYS = 8000; // milliseconds

export function recordPill(frame) {
  const dot = make("i", { className: "dot", "aria-hidden": "true" });
  const word = make("span", { className: "record-word" });
  const keys = make("kbd", { id: "record-keys", "aria-hidden": "true" }, "Ctrl N");
  const press = make("button", { type: "button", id: "record", className: "record-press", dataset: { does: "record" } }, dot, word, keys);
  const more = make("div", { className: "record-more" });
  const buttons = part(more);
  const notes = make("div", { className: "record-notes" });
  const node = make("div", { className: "record" }, notes, make("div", { className: "record-pill" }, press, more));

  // A finger that is held on it must not lose it when the recording starts, so
  // it is one button from rest to the end.
  press.addEventListener("pointerdown", (event) => {
    if (!event.isPrimary || event.button !== 0 || !["idle", "paused"].includes(recorder.phase)) return;
    press.setPointerCapture(event.pointerId);
    recorder.press(event.timeStamp);
  });
  for (const name of ["pointerup", "pointercancel", "lostpointercapture"]) press.addEventListener(name, (event) => recorder.release(event.timeStamp, name !== "pointerup"));
  // A key and a screen reader press and let go at once.
  press.addEventListener("click", (event) => {
    if (event.detail || !["idle", "paused"].includes(recorder.phase)) return;
    recorder.press(event.timeStamp);
    recorder.release(event.timeStamp);
  });

  function menu(button) {
    openMenu(button, [
      { label: app.say.label("window.sound"), keys: "Ctrl N", does: "record-voice", act: () => recorder.start() },
      { label: app.say.label("window.bothSounds"), does: "record-both", act: startBoth },
    ], { name: app.say.label("window.whatToRecord"), above: true, end: true });
  }
  function startBoth() {
    let wasTold = true;
    try {
      wasTold = localStorage.getItem(TOLD) === "1";
    } catch {}
    if (wasTold) return recorder.start("both");
    ask(press, {
      above: true, title: app.say.label("window.bothTitle"), text: [app.say.say("window.bothText"), app.say.say("window.bothAsk"), app.say.say("window.bothHeadphones")], yes: app.say.label("history.continue"),
      act: () => {
        try {
          localStorage.setItem(TOLD, "1");
        } catch {}
        recorder.start("both");
      },
    });
  }

  let flagged = null;
  async function flag(button) {
    if (!(await recorder.flag())) return;
    announce(app.say.label("history.flagAdded"));
    button.classList.add("is-full");
    clearTimeout(flagged);
    flagged = setTimeout(() => button.classList.remove("is-full"), 700);
  }

  let tick = null;
  function paint() {
    const { phase } = recorder;
    const isRunning = ["live", "paused"].includes(phase);
    node.dataset.phase = phase;
    dot.classList.toggle("is-open", phase === "paused" || phase === "saving");
    show(keys, phase === "idle");
    attribute(press, "aria-describedby", phase === "idle" ? keys.id : null);
    press.classList.toggle("is-clock", isRunning);
    attribute(press, "aria-disabled", ["starting", "live", "saving"].includes(phase) ? "true" : null);
    const says = { idle: "window.record", starting: "window.starting", saving: "take.writing" }[phase];
    const time = () => write(word, clock(recorder.seconds()));
    clearInterval(tick);
    tick = null;
    if (says) write(word, app.say.label(says));
    else {
      time();
      if (phase === "live") tick = setInterval(time, 250);
    }
    const name = { idle: "meetings.start", live: "meetings.recording", paused: "window.resume" }[phase];
    attribute(press, "aria-label", isRunning ? app.say.label(name) : null);
    attribute(press, "title", name && phase !== "live" ? app.say.label(name) : null);
    const hadMore = more.contains(document.activeElement);
    buttons.draw([phase === "idle", isRunning, phase === "paused", app.say], () => {
      if (phase === "idle") {
        return pill({ icon: "il-chevron", kind: "quiet", title: app.say.label("window.whatToRecord"), does: "record-menu", "aria-haspopup": "menu", "aria-expanded": "false", act: menu });
      }
      if (!isRunning) return [];
      const isPaused = phase === "paused";
      return [
        pill({ icon: "il-flag", kind: "quiet", title: app.say.label("window.flag"), does: "flag", act: flag }),
        pill({ icon: isPaused ? "ic-play" : "ic-pause", kind: "quiet", title: app.say.label(isPaused ? "window.resume" : "window.pause"), does: "pause", act: () => (isPaused ? recorder.resume() : recorder.pause()) }),
        pill({ label: app.say.label("meetings.stop"), kind: "ink", title: app.say.label("window.stop"), does: "stop", act: () => recorder.stop() }),
      ];
    });
    if (hadMore && !more.contains(document.activeElement)) press.focus({ preventScroll: true });
  }

  /** The id of a sentence that is only true for a moment. */
  let passing = null;
  let passes = null;
  function say(id) {
    clearTimeout(passes);
    if (id) passes = setTimeout(() => say(null), STAYS);
    if (passing === id) return;
    passing = id;
    paintNotes();
  }

  // The problem is drawn apart: put in anew beside another note, it would be said anew.
  const wrong = part(make("div", { className: "record-told" }));
  const drawn = part(make("div", { className: "record-told" }));
  notes.append(wrong.host, drawn.host);
  function paintNotes() {
    const hadNotes = notes.contains(document.activeElement);
    // Setup and voice teaching report their own problems even with a recording paused.
    const speaks = hasRecordButton(frame.place.page);
    wrong.draw([app.problem, app.say, speaks], () =>
      app.problem && make("div", { className: "record-note is-problem" }, make("i", { className: "sg need", "aria-hidden": "true" }), make("span", { role: speaks ? "alert" : undefined }, line(app.problem)),
        pill({ icon: "il-close", kind: "quiet", title: app.say.label("stats.close"), does: "put-problem-away", act: () => complain(null) })));
    drawn.draw([passing, app.justDeleted, app.say], () => [
      passing && make("div", { className: "record-note" }, make("span", {}, app.say.say(passing))),
      app.justDeleted > 0 && make("div", { className: "record-note", title: "Ctrl+Z" },
        make("span", {}, app.justDeleted === 1 ? app.say.say("window.deleted") : app.say.count("window.deletedMany", app.justDeleted)),
        pill({ label: app.say.label("window.undo"), does: "undo", "aria-description": "Ctrl+Z", act: () => frame.undoDelete() })),
    ]);
    if (hadNotes && !notes.contains(document.activeElement)) (notes.querySelector("button") ?? press).focus({ preventScroll: true });
  }

  // The list ends above them. Their height is known once their words are laid out.
  new ResizeObserver(() => {
    const high = notes.querySelector(".record-note") ? notes.offsetHeight + 8 : 0;
    if (high === frame.notesHigh) return;
    frame.notesHigh = high;
    frame.host.style.setProperty("--notes", `${high}px`);
    tell("notes");
  }).observe(notes);

  on((changed) => {
    if (recorder.isRunning || changed.has("hidden")) say(null);
    if (["recorder", "words", "model"].some((one) => changed.has(one))) paint();
    if (["justDeleted", "problem", "words", "place"].some((one) => changed.has(one))) paintNotes();
    if (changed.has("hidden")) clearInterval(tick);
    if (changed.has("shown")) paint();
  });
  return {
    node, paint: () => (paint(), paintNotes()),
    /** Says the sentence `id` over the button for a while. */
    say,
  };
}

