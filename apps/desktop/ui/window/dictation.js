// One dictation: its words above, its voice below.

import { app, attempt, copy, invoke, on, refresh, setPreference, tell } from "./app.js";
import { copyPill, morePill, openMenu, peekPill, pill, scrollPage } from "./controls.js";
import { make, part, show, write } from "./dom.js";
import { unlessCovered } from "./covered.js";
import { footLine, pageWithFoot } from "./foot.js";
import { isPlainKey } from "./keys.mjs";
import { lengthOf } from "./list-index.mjs";
import { recorder } from "./recorder.js";
import { bare, canContinue, heardPart, isLong, lineOver, stateOf, wordFrom } from "./said-rules.mjs";
import { saidWords } from "./said-words.js";
import { shape, shapeItems, shapeOf, shapeTabs, shapedWords, shownText, wantedOf } from "./shapes.js";
import { forgetVoice, hasSound, sound } from "./sound.js";
import { wordPanel } from "./word-panel.js";

/** The dictations that are being recognized once more. */
const tryingAgain = new Set();
async function tryAgain(id) {
  if (tryingAgain.has(id)) return;
  tryingAgain.add(id);
  tell("tryingAgain");
  await attempt("retry_dictation", { id });
  await refresh.history();
  tryingAgain.delete(id);
  tell("tryingAgain");
}

/** The dictation that Continue was pressed for, as it was then. When it is longer, its voice is measured again. */
let continued = null;
on((changed) => {
  if (!continued || !changed.has("history")) return;
  const now = app.history.find(({ id }) => id === continued.id);
  if (now && now.text === continued.text && now.seconds === continued.seconds) return;
  forgetVoice(continued.id);
  continued = null;
});

/** What a change of these can change on this page. */
const MATTERS = ["history", "recorder", "phase", "shapes", "tryingAgain", "shown", "focus"];

export const dictationPage = (frame, page) => unlessCovered(theDictation)(frame, page);

export function theDictation(frame, page) {
  const { say } = app;
  const [id] = page.ids;
  let row = frame.rowOf(id);
  /** What another voice said is covered until it is asked for. */
  let isUncovered = false;
  let isPeeked = false; // it is seen while its button is held
  let words = null; // the words that can be clicked, where they are on the page

  const line = make("h1", { className: "said-when" });
  const tabs = part(make("div", { className: "said-tabs" }));
  const said = part(make("div"));
  const box = make("div", { className: "said-box" }, said.host);
  const until = make("p", { className: "said-until", hidden: true }, say.say("history.held"));
  const actions = part(make("div", { className: "said-acts" }));
  let foot = footLine(frame, row, { flags: [] });
  const node = pageWithFoot(scrollPage("dictation", line, tabs.host, box, until, actions.host), foot.node);

  // ---------- one word is put right ----------
  let panel = null; // and its word, `at` counted from the first
  function fix(at) {
    if (panel?.isChanged()) return panel.land(); // what is typed is not lost to a click
    closePanel();
    const heard = bare(words.wordAt(at));
    if (!heard) return;
    const hear = hasSound(row) ? () => sound.play(row, null, words.shareOf(at)) : null;
    panel = wordPanel({
      heard,
      hear,
      isOrdinary: (word) => invoke("is_ordinary_word", { word }),
      close: () => leavePanel(at),
      step(by) {
        const next = wordFrom(row.text, words.words, at + by, by);
        if (next >= 0) fix(next);
      },
      async save(written, always) {
        const worked = await attempt("fix_word", { id, index: at, written, always });
        if (worked) closePanel();
        await refresh.history();
        if (always) refresh.terms();
        // The page has drawn the new words by now.
        if (worked) words?.land(at);
      },
    });
    Object.assign(panel, { at, heard });
    words.open(at);
    box.append(panel.node);
    const place = words.placeOf(at);
    panel.node.style.top = `${place.top + place.height + 6}px`;
    const width = panel.node.offsetWidth;
    const start = say.direction === "rtl" ? place.left + place.width - width : place.left;
    panel.node.style.left = `${Math.max(0, Math.min(start, box.clientWidth - width))}px`;
    panel.node.scrollIntoView({ block: "nearest" });
    panel.land();
    document.addEventListener("pointerdown", outside, true);
    // Whoever listens hears the word that is asked about.
    if (sound.id === id && sound.isPlaying) hear?.();
  }
  function closePanel() {
    if (!panel) return;
    panel.node.remove();
    panel = null;
    words?.open(-1);
    document.removeEventListener("pointerdown", outside, true);
  }
  function leavePanel(at) {
    closePanel();
    words?.land(at);
  }
  const outside = (event) => {
    if (!panel.node.contains(event.target) && !panel.isChanged()) closePanel();
  };

  // ---------- drawing ----------
  let expires = null;
  let flags = null;

  function paint(changed) {
    if (changed && !MATTERS.some((one) => changed.has(one))) return;
    const now = frame.rowOf(id);
    if (!now) return; // it was deleted, and the window opens another page
    if (hasSound(now) !== hasSound(row)) {
      foot.close();
      const next = footLine(frame, now, { flags: flagsOf(now) });
      foot.node.replaceWith(next.node);
      foot = next;
    }
    row = now;
    foot.paint(row);
    const state = stateOf(row, { shape: shapeOf(row), isTryingAgain: tryingAgain.has(id), isUncovered });
    write(line, lineOver(say, row));
    tabs.draw([row, wantedOf(row), state], () => (["words", "shaped"].includes(state) ? shapeTabs(row) : null));
    show(tabs.host, tabs.host.hasChildNodes());
    paintWords(isPeeked && state === "anotherVoice" ? "theirWords" : state);
    show(until, Boolean(row.held));
    paintActions(state);
    if (flags !== row.flags) {
      flags = row.flags;
      foot.setFlags(flagsOf(row));
    }
    follow();
  }
  const flagsOf = ({ flags, voiceLockSuppressed }) => (voiceLockSuppressed ? [] : (flags ?? []).map((flag) => ({ id: flag.id, at: flag.offset_ms / 1000, label: flag.label })));

  function paintWords(state) {
    const shaped = shapeOf(row);
    said.draw([row.text, state, shaped], () => {
      words?.close();
      words = state === "words" ? saidWords(row.text, { choose: fix }) : state === "theirWords" ? saidWords(row.text) : null;
      // The panel stays while its word still stands there.
      if (panel && (state !== "words" || !words.words[panel.at] || bare(words.wordAt(panel.at)) !== panel.heard)) {
        const hadPanel = panel.node.contains(document.activeElement);
        closePanel();
        if (hadPanel) queueMicrotask(() => land());
      }
      if (panel) queueMicrotask(() => panel && words?.open(panel.at));
      if (words) return words.node;
      if (state === "shaped") return shapedWords(shaped.text);
      const says = { wordless: "history.wordless", locked: "history.anotherVoice", writing: "take.writing", anotherVoice: "history.anotherVoice" }[state];
      return make("p", { className: "said is-large is-quiet", role: "status" }, say.label(says));
    });
  }

  function paintActions(state) {
    clearTimeout(expires);
    const now = Date.now() / 1000;
    const goesOn = canContinue(row, now);
    const isFree = !recorder.isRunning && app.phase === "idle";
    if (goesOn) expires = setTimeout(paint, Math.min(row.continueUntil - now, 3600) * 1000 + 50);
    const hadActions = actions.host.contains(document.activeElement);
    actions.draw([row, state, goesOn, isFree], () => {
      const hasWords = ["words", "shaped", "theirWords"].includes(state);
      return [
        hasWords && copyPill({ label: say.label("history.copy"), copied: say.label("history.copied"), act: () => copy(shownText(row)) }),
        state === "anotherVoice" && peekPill({ label: say.label("history.showText"), kind: "ink", does: "show-text", peek, act: () => uncover(true) }),
        ["wordless", "locked", "writing"].includes(state) && hasSound(row) && pill({
          label: say.label(row.voiceLockSuppressed ? "history.transcribeAnyway" : "voice.retry"),
          kind: "ink", does: "again", isDisabled: state === "writing", act: () => tryAgain(id),
        }),
        goesOn && pill({ label: say.label("history.continue"), title: say.say("said.continueHint"), does: "continue", isDisabled: !isFree, act: goOn }),
        morePill({ items: () => more(state) }),
      ];
    });
    if (hadActions && (!actions.host.contains(document.activeElement) || document.activeElement?.disabled)) {
      (actions.host.querySelector(".pill:not(:disabled)") ?? box.querySelector('[data-does="words"]') ?? frame.host.querySelector("#sheet"))?.focus({ preventScroll: true });
    }
  }
  function more(state) {
    const button = actions.host.querySelector("[data-does=more]");
    const isShort = state === "words" && !isLong(row.text);
    return [
      isShort && { label: say.label("shape.title"), does: "shape", act: () => openMenu(button, shapeItems(row), { name: say.label("shape.title") }) },
      ["words", "shaped"].includes(state) && { label: say.label("history.coverText"), does: "cover", act: () => setPreference("set_cover_history", { enabled: true }) },
      state === "theirWords" && { label: say.label("history.coverText"), does: "cover", act: () => uncover(false) },
      null,
      { label: say.label("history.delete"), keys: "Del", does: "delete", isDanger: true, act: () => frame.deleteSaid([id]) },
    ].filter((one) => one !== false);
  }
  function peek(is) {
    isPeeked = is;
    if (node.isConnected) paint();
  }
  function uncover(is) {
    isUncovered = is;
    paint();
    land();
  }
  function goOn() {
    continued = row;
    recorder.start("voice", { continuing: row });
  }

  // ---------- the voice ----------
  function follow() {
    const length = lengthOf(row);
    words?.hear(heardPart(sound.heard(id), length, sound.id === id && sound.isPlaying));
  }
  const quiet = sound.on(follow);

  /** Space plays, wherever on the page the keyboard is and does not press something itself. */
  const plays = (event) => {
    if (event.key !== " " || event.defaultPrevented || !isPlainKey(event)) return;
    const isHere = node.contains(event.target) || event.target.contains(node);
    if (!isHere || event.target.closest("button, input, [role=slider]")) return;
    event.preventDefault();
    if (!event.repeat) frame.playSaid(id);
  };
  document.addEventListener("keydown", plays);
  // Words that were marked are copied as private too, as the button does it.

  const land = () => (words && !row.voiceLockSuppressed ? words.land() : actions.host.querySelector(".pill:not(:disabled)")?.focus({ preventScroll: true }));
  paint();
  return {
    node,
    paint,
    land,
    close() {
      closePanel();
      clearTimeout(expires);
      document.removeEventListener("keydown", plays);
      quiet();
      words?.close();
      foot.close();
    },
  };
}
