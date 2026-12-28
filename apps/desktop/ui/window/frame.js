// The one window: everything that was said on the left, and on the sheet the
// page that was chosen. Record is always in the same place.
//
// A page is made when it is opened and let go of when it is left. Its file gives
// a function `(frame, page) => ({ node, paint, close, land })`:
//
//   node            the element that fills the sheet
//   paint(changed)  something in `app` changed: `changed` is the set of names
//                   that were told (see app.js). Draw only what is about them.
//   close()         it is left: end its clocks, its sounds and its listeners
//   land()          the keyboard comes to it. Without it the sheet has it
//
// When the language changes the page is made anew, so a page may take its words
// once. What must outlive that it keeps outside of the function.

import { app, copy, deleteSaid, on, tell, undoDelete } from "./app.js";
import { announce, closeMenu } from "./controls.js";
import { make, reduced } from "./dom.js";
import { ctrlLetter, isActionKey, isAltGraph, isPlainKey, isWebViewKey } from "./keys.mjs";
import { isRecording } from "./list-index.mjs";
import * as place from "./place.mjs";
import { recorder } from "./recorder.js";
import { recordPill } from "./record-pill.js";
import { canCopy, stillChosen } from "./said-rules.mjs";
import { shownText } from "./shapes.js";
import { side } from "./side.js";
import { hasSound, isCovered, sound } from "./sound.js";

/** What the page of a dictation says itself: it has no words, or another voice spoke. */
const SAID_THERE = ["history.wordless", "take.voiceLocked"];

export function theWindow(pages) {
  const sheet = make("main", { className: "sheet", id: "sheet", tabIndex: -1 });
  const veil = make("div", { className: "veil", "aria-hidden": "true" });
  const spoken = make("div", { id: "spoken", className: "is-only-heard", role: "status", "aria-live": "polite", "aria-atomic": "true" });
  const host = make("div", { className: "window" });

  // Every row by its id, made again when the library is another.
  let known = { history: null, recordings: null, rows: new Map() };
  function library() {
    const { history, recordings } = app;
    if (known.history !== history || known.recordings !== recordings) known = { history, recordings, rows: new Map([...recordings, ...history].map((row) => [row.id, row])) };
    return known.rows;
  }

  let isListHidden = null; // what the person chose with the button; the width decides until then
  let shown = null; // the page on the sheet
  let said = null; // the language it was made in

  const frame = {
    host,
    place: place.start,
    get shape() {
      return place.shape(innerWidth, isListHidden, frame.place.page);
    },
    /** The setting that Settings shows first and lights for a moment, or null. The page takes it. */
    pointedSetting: null,
    /** So much room the notes over the Record button take, in pixels. Told as "notes". */
    notesHigh: 0,
    /** Whether this computer has a setting: the page of Settings answers it. */
    hasSetting: () => true,

    go(page) {
      move(place.go(frame.place, page));
    },
    /** Back from a page that is there to do one thing. */
    leave() {
      move(place.leave(frame.place));
    },
    openSettings(setting = null) {
      frame.pointedSetting = setting;
      if (frame.place.page.name === "settings") tell("pointedSetting");
      frame.go({ name: "settings" });
    },
    /** What was said: one dictation or recording, or several. */
    openSaid: (...ids) => frame.go({ name: "said", ids }),
    openSearch() {
      if (place.isAlone(frame.place.page)) return;
      isListHidden = false;
      lay({ keepFocus: false });
      list.focusSearch();
    },
    toggleList() {
      isListHidden = frame.shape.showsList;
      lay({ keepFocus: false });
      if (frame.shape.showsList) list.focusList();
      else opener.focus();
    },
    /** A list that lies over the page goes when a page was asked for. Beside it, it stays. */
    putListAway() {
      if (!frame.shape.isNarrow || isListHidden !== false) return;
      isListHidden = null;
      lay({ keepFocus: false });
      frame.land();
    },
    /** The keyboard goes to the page. */
    land() {
      if (shown?.land) shown.land();
      else sheet.focus({ preventScroll: true });
    },
    rowOf: (id) => library().get(id) ?? null,
    /** What the list shows now, from the first row to the last: a search and the tabs leave some out. */
    get order() {
      return list.order;
    },
    /** A single page stays open through filtering. A selection acts only on the rows still shown. */
    get chosen() {
      const ids = place.chosen(frame.place.page);
      return ids.length > 1 ? stillChosen(ids, frame.rowOf, frame.order) : ids;
    },
    playSaid(id) {
      const row = frame.rowOf(id);
      if (row && !isCovered() && hasSound(row)) sound.toggle(row);
    },
    /** Copies the words of dictations as their pages show them, one under another, the oldest first. */
    async copySaid(ids) {
      if (isCovered()) return false;
      const texts = ids.map(frame.rowOf).filter((row) => row && canCopy(row)).sort((one, two) => one.at - two.at).map(shownText);
      if (!texts.length || !(await copy(texts.join("\n\n")))) return false;
      announce(app.say.label("history.copied"));
      return true;
    },
    /** Deletes what was said. What stood next to it in the list takes its place on the sheet. */
    async deleteSaid(ids) {
      const next = place.neighbour(list.order, ids);
      if (sound.id && ids.includes(sound.id)) sound.letGo();
      if (!(await deleteSaid(ids))) return;
      const isGone = new Set(ids);
      app.history = app.history.filter(({ id }) => !isGone.has(id));
      app.recordings = app.recordings.filter(({ id }) => !isGone.has(id));
      tell("history", "recordings");
      move(place.forget(frame.place, ids, next));
      announce(ids.length === 1 ? app.say.say("window.deleted") : app.say.count("window.deletedMany", ids.length));
    },
    /** What came back is chosen and open, as it was before. */
    async undoDelete() {
      const back = await undoDelete();
      if (back.length) frame.openSaid(...back);
    },
    rename: (id) => {
      isListHidden = false;
      lay({ keepFocus: false });
      list.clearSearch();
      return list.rename(id);
    },
  };

  const list = side(frame);
  const record = recordPill(frame);
  const opener = make("button", { type: "button", className: "pill is-quiet is-round opener", "aria-controls": "side", "aria-expanded": "false", dataset: { does: "open-list" } }, make("span", { className: "ic il-side", "aria-hidden": "true" }));
  opener.addEventListener("click", () => frame.toggleList());
  veil.addEventListener("click", () => frame.toggleList());
  // The button of the list stands before the page for the keyboard too.
  host.append(veil, list.node, opener, sheet, record.node, spoken);

  function move(next) {
    if (next === frame.place) return;
    const from = frame.place.page;
    frame.place = next;
    if (from !== next.page) {
      closeMenu();
      const id = place.open(next.page);
      if (sound.id && sound.id !== id) sound.letGo();
      open();
      lay();
    }
    tell("place");
  }

  function open() {
    const hadKeyboard = sheet.contains(document.activeElement);
    shown?.close?.();
    const { page } = frame.place;
    said = app.say;
    const id = place.open(page);
    // One recording and one dictation have pages of their own; several are a choice.
    const name = page.name !== "said" ? page.name : id === null ? "chosen" : isCovered() ? "covered" : isRecording(frame.rowOf(id) ?? {}) ? "recording" : "dictation";
    shown = pages[name](frame, page);
    sheet.replaceChildren(shown.node);
    sheet.dataset.page = name;
    if (hadKeyboard) frame.land();
  }

  function lay({ keepFocus = true } = {}) {
    const { isNarrow, showsList } = frame.shape;
    const { page } = frame.place;
    const hadFocus = keepFocus && host.contains(document.activeElement);
    host.classList.toggle("is-narrow", isNarrow);
    host.classList.toggle("has-list", showsList);
    host.classList.toggle("is-alone", place.isAlone(page));
    list.node.inert = !showsList;
    opener.hidden = showsList || place.isAlone(page);
    layRecord();
    sheet.inert = isNarrow && showsList;
    const active = document.activeElement;
    const isLost = hadFocus && (active === document.body || !active?.isConnected || (list.node.inert && list.node.contains(active)) || (sheet.inert && sheet.contains(active)) || (record.node.hidden && record.node.contains(active)) || (opener.hidden && active === opener));
    if (isLost) {
      if (!sheet.inert) frame.land();
      else if (!list.node.inert) list.focusList();
      else if (!opener.hidden) opener.focus({ preventScroll: true });
    }
  }
  /** A recording that runs can be stopped from everywhere. */
  function layRecord() {
    record.node.hidden = !place.hasRecordButton(frame.place.page) && !recorder.isRunning;
  }
  let wasNarrow = null;
  addEventListener("resize", () => {
    const { isNarrow } = place.shape(innerWidth, null, frame.place.page);
    if (isNarrow !== wasNarrow) isListHidden = null;
    wasNarrow = isNarrow;
    lay();
  });

  // ---------- what happens in the app and concerns the page ----------
  recorder.began = () => {
    if (place.yieldsToAStart(frame.place.page)) frame.go({ name: "live" });
  };
  recorder.ended = (id) => {
    const { page } = frame.place;
    // It was kept and has a row of its own. Only words that stand nowhere else need another one.
    const became = id && recorder.kind === "voice" && !recorder.left?.words ? recorder.left?.note : null;
    if (became) recorder.left = null;
    if (id && place.yieldsToAnEnd(page)) frame.openSaid(id);
    // Thrown away, or it left something to say that stands nowhere else.
    else if (!recorder.left && page.name === "live") frame.go({ name: "home" });
    else if (recorder.left && place.yieldsToAnEnd(page)) frame.go({ name: "live" });
    const isSaidThere = SAID_THERE.includes(became) && sheet.dataset.page === "dictation" && place.open(frame.place.page) === id;
    if (!became || isSaidThere) return;
    record.say(became);
    announce(app.say.say(became));
  };
  on((changed) => {
    if (changed.has("hidden")) {
      // It opens on Home the next time, with nothing looked for.
      isListHidden = null;
      sound.letGo();
      frame.place = place.start;
      open();
      lay();
      return;
    }
    if (changed.has("shown")) {
      sheet.scrollTop = 0;
      if (recorder.isRunning) frame.go({ name: "live" });
    }
    if (changed.has("history") || changed.has("recordings")) {
      // Something was deleted elsewhere, or its time to be kept is over.
      const gone = [...place.chosen(frame.place.page), ...place.chosen(frame.place.before)].filter((id) => !frame.rowOf(id));
      if (gone.length) move(place.forget(frame.place, gone));
    }
    if (changed.has("recorder")) layRecord();
    if (changed.has("words")) {
      document.documentElement.lang = app.say.language;
      document.documentElement.dir = app.say.direction;
      opener.title = app.say.label("window.fold");
      opener.setAttribute("aria-label", opener.title);
    }
    if (said !== app.say) return remake();
    shown.paint?.(changed);
  });
  /** The same page in another language, where it was. */
  function remake() {
    const scrolled = sheet.querySelector(".page")?.scrollTop ?? 0;
    const does = sheet.contains(document.activeElement) ? document.activeElement.dataset.does : null;
    open();
    const page = sheet.querySelector(".page");
    if (page) page.scrollTop = scrolled;
    if (does) sheet.querySelector(`[data-does="${CSS.escape(does)}"]`)?.focus({ preventScroll: true });
  }

  // ---------- the keys ----------
  const isWriting = (target) => target.closest?.("input:not([type=checkbox]), textarea, [contenteditable]");
  const chords = {
    n: () => (recorder.isRunning ? frame.go({ name: "live" }) : recorder.start()),
    f: () => frame.openSearch(),
    k: () => frame.openSearch(),
  };
  async function copyMarked() {
    const marked = String(getSelection() ?? "");
    if (!marked) return;
    if (await copy(marked)) announce(app.say.label("history.copied"));
  }
  document.addEventListener("contextmenu", (event) => {
    // Its menu too, except where there is something to copy or to paste.
    if (getSelection().isCollapsed && !isWriting(event.target)) event.preventDefault();
  });
  // Marked words are private as much as those of a button: the clipboard is told so.
  document.addEventListener("copy", (event) => {
    if (!String(getSelection() ?? "") || isWriting(event.target)) return;
    event.preventDefault();
    copyMarked();
  });
  document.addEventListener("keydown", (event) => {
    // Native button activation also applies to menus and confirmations outside the sheet.
    // Alt alone is not AltGr: with Space it opens the menu of the window.
    const isSystems = event.altKey && !event.ctrlKey && !isAltGraph(event);
    if (["Enter", " "].includes(event.key) && !isSystems && event.target.closest("button") && (event.repeat || !isActionKey(event))) return event.preventDefault();
    if (isWebViewKey(event, "window")) return event.preventDefault();
    if (!app.say || place.isAlone(frame.place.page) || event.defaultPrevented) return;
    const letter = ctrlLetter(event, "window");
    // The correction dialog lives on its page. Floating menus and questions live outside it.
    if (document.querySelector(".menu")) {
      if (chords[letter]) event.preventDefault();
      return;
    }
    if (chords[letter]) {
      event.preventDefault(); // the web view would open its own search
      if (!event.repeat) chords[letter]();
    } else if (event.isComposing || isWriting(event.target)) return;
    // A field that is being written in has an Undo of its own.
    else if (letter === "z" && app.justDeleted) {
      event.preventDefault();
      if (!event.repeat) frame.undoDelete();
    } else if (letter === "c") {
      if (String(getSelection() ?? "")) {
        event.preventDefault();
        if (!event.repeat) copyMarked();
      } else if (getSelection().isCollapsed && !isCovered()) {
        const ids = frame.chosen;
        if (!ids.length) return;
        event.preventDefault();
        if (!event.repeat) frame.copySaid(ids);
      }
    } else if (event.key === "Escape" && isPlainKey(event)) {
      if (frame.shape.showsList && frame.shape.isNarrow) frame.toggleList();
      else frame.leave();
    }
  });

  document.documentElement.lang = app.say.language;
  document.documentElement.dir = app.say.direction;
  opener.title = app.say.label("window.fold");
  opener.setAttribute("aria-label", opener.title);
  wasNarrow = frame.shape.isNarrow;
  list.paint();
  record.paint();
  host.classList.toggle("is-still", reduced.matches);
  open();
  lay();
  return { frame, focus: () => list.focusList() };
}
