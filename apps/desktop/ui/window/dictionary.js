// The dictionary: what you say and what Ramble writes for it. A line on top
// adds a word, and the list under it has all of them. What stands in the list
// and what is said about the two fields is decided in dictionary-rules.mjs.

import { app, attempt, changeTerms, tell } from "./app.js";
import { announce, morePill, note, openMenu, pageTitle, pill, scrollPage, well } from "./controls.js";
import { direct, make, own, part, show, sign, write } from "./dom.js";
import { advice, canAdd, entryOf, glimpse, hint, matching, missing, rowsOf, SEARCHED_ABOVE, writtenNow } from "./dictionary-rules.mjs";
import { ctrlLetter, isActionKey, isPlainKey } from "./keys.mjs";
import { longList } from "./long-list.js";

/** What was begun in the two fields. It waits there until it was added, wherever the window goes. */
const draft = { said: "", written: "" };
/** What happened to the list since the page was opened: what is looked for, what was added and what was removed. */
const fresh = () => ({ query: "", added: [], returned: [], removal: null });
let visit = fresh();
/** The page was left only to be made anew in another language. */
let isRemade = false;

export function dictionaryPage(frame, page) {
  const { say } = app;
  if (!isRemade) visit = fresh();
  isRemade = false;
  let rows = [];
  let known = new Map();
  let isAsked = false; // Add was pressed: only then a missing field is worth a sentence
  let isChanging = false; // a word is on its way to the app or from it
  let isLeft = false;

  // ---------- the line that adds a word ----------
  const said = well({ name: say.label("guide.said"), value: draft.said, does: "said", "aria-describedby": "word-hint" });
  const written = well({ name: say.label("terms.writes"), value: draft.written, does: "written", "aria-describedby": "word-hint" });
  const advised = make("p", { className: "word-hint", id: "word-hint" });
  const arrow = () => make("span", { className: "word-arrow", "aria-hidden": "true" }, sign("il-arrow"));
  const form = make("div", { className: "word-columns word-form", role: "group", "aria-label": say.label("terms.addWord") },
    said, arrow(), written, pill({ label: say.label("terms.add"), kind: "ink", isLarge: true, does: "add", act: add }), advised);

  function advise() {
    const { id, with: values } = hint(advice(draft, known), isAsked) ?? {};
    write(advised, id ? say.say(id, values) : "");
  }
  function type() {
    draft.said = said.value;
    draft.written = written.value;
    isAsked = false;
    direct(said);
    direct(written);
    advise();
  }
  /** Puts both fields to something else: a word to be changed, or nothing. */
  function fillIn(spoken, text) {
    said.value = spoken;
    written.value = text;
    type();
  }
  form.addEventListener("input", type);
  form.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || !isActionKey(event) || event.target.localName !== "input") return;
    event.preventDefault();
    add();
  });

  async function add() {
    const now = advice(draft, known);
    if (!canAdd(now)) {
      isAsked = true;
      advise();
      announce(advised.textContent);
      if (now.kind !== "isThere") (now.kind === "needsWritten" ? written : said).focus();
      return;
    }
    const entry = entryOf(draft);
    if (!(await change("add_word", [entry])).length) return; // what was written stays, and the window says why
    visit.added = [entry.written, ...visit.added.filter((id) => id !== entry.written)];
    visit.removal = null;
    visit.query = ""; // the row that was just made is in sight
    const isStill = entryOf(draft).spoken === entry.spoken && entryOf(draft).written === entry.written;
    if (isLeft) {
      if (isStill) draft.said = draft.written = "";
      return tell("terms");
    }
    if (isStill) fillIn("", "");
    find.value = "";
    paint();
    said.focus({ preventScroll: true }); // ready for the next one
  }

  // ---------- taking a word away, and back ----------
  /** One thing at a time, one word after another until one fails. Gives back what was done. */
  async function change(command, entries) {
    const done = [];
    if (isChanging) return done;
    isChanging = true;
    for (const entry of entries) {
      if (!(await changeTerms(command, command === "add_word" ? entry : { spoken: entry.spoken }))) break;
      done.push(entry);
    }
    isChanging = false;
    return done;
  }
  async function remove(row, spoken = null) {
    const at = list.node.contains(document.activeElement) || document.activeElement === document.body;
    const place = rows.findIndex(({ id }) => id === row.id);
    const entries = await change("remove_word", spoken === null ? row.entries : row.entries.filter((entry) => entry.spoken === spoken));
    if (!entries.length) return;
    visit.removal = { id: row.id, place, entries };
    if (isLeft) return tell("terms");
    paint();
    announce(removed.textContent);
    // The keyboard goes on with what stands in its place now.
    if (at) (list.at(Math.min(Math.max(place, 0), rows.length - 1))?.querySelector(".word-away") ?? said).focus({ preventScroll: true });
  }
  async function undo() {
    const { removal } = visit;
    if (!removal || isChanging) return;
    const entries = missing(removal.entries, app.terms);
    // The way back stays until it has worked.
    if ((await change("add_word", entries)).length < entries.length) return;
    visit.removal = null;
    if (removal.place >= 0) visit.returned = [...visit.returned.filter(({ id }) => id !== removal.id), removal];
    if (isLeft) return tell("terms");
    paint();
    const at = rows.findIndex(({ id }) => id === removal.id);
    const row = at < 0 ? null : list.at(at);
    (row?.querySelector(".word-away") ?? said).focus({ preventScroll: true });
    row?.scrollIntoView({ block: "nearest" });
  }
  const removed = make("span", { className: "word-removed" });
  const wayBack = make("div", { className: "word-back" }, removed, pill({ label: say.label("window.undo"), does: "undo", act: undo }));

  // ---------- the list ----------
  const find = well({ name: say.label("terms.find"), value: visit.query, does: "find", type: "search" });
  const look = () => {
    visit.query = find.value;
    paint();
    node.scrollTop = Math.min(node.scrollTop, find.offsetTop - 24);
  };
  find.addEventListener("input", look);
  find.addEventListener("keydown", (event) => {
    if (!isPlainKey(event) || event.key !== "Escape" || !find.value) return;
    find.value = "";
    look();
  });

  /** What can be done with a word: it goes, or one of the ways it is said. */
  const waysOut = (row) =>
    row.parts.length
      ? [
          ...row.parts.map(({ spoken }) => ({ label: say.say("terms.removeVariant", { word: glimpse(spoken) }), does: "remove-variant", act: () => remove(row, spoken) })),
          null,
          { label: say.say("terms.removeWord", { word: glimpse(row.written) }), does: "remove-word", act: () => remove(row) },
        ]
      : [{ label: say.label("terms.remove"), does: "remove-word", act: () => remove(row) }];
  /** The word goes up into the two fields, where Add writes it over. */
  function fix({ spoken, written: text }) {
    fillIn(spoken, text);
    // It is there already, of course: that is no news before something was typed.
    write(advised, "");
    node.scrollTop = 0;
    written.focus();
    written.select();
  }
  function drawRow(row, at, count) {
    const isSeveral = row.entries.length > 1;
    const word = make("button", { type: "button", className: "word-written", title: say.say("terms.fixWord"), "aria-haspopup": isSeveral ? "menu" : undefined, "aria-expanded": isSeveral ? "false" : undefined, dataset: { does: `fix-${row.id}` } }, own(row.written));
    word.addEventListener("click", () =>
      isSeveral ? openMenu(word, row.entries.map((entry) => ({ label: glimpse(entry.spoken), isName: true, act: () => fix(entry) })), { name: say.label("guide.said") }) : fix(row.entries[0]));
    const away = pill({
      icon: "il-close", title: say.label("terms.remove"), kind: "quiet", does: `remove-${row.id}`,
      "aria-label": say.say("terms.removeWord", { word: glimpse(row.written) }), "aria-haspopup": row.parts.length ? "menu" : undefined, "aria-expanded": row.parts.length ? "false" : undefined,
      act: () => (row.parts.length ? openMenu(away, waysOut(row), { name: row.written, end: true }) : remove(row)),
    });
    away.classList.add("word-away");
    const line = make("div", { className: "word-columns word-row", role: "listitem", "aria-setsize": count, "aria-posinset": at + 1 }, make("span", { className: "word-said" }, own(row.said.join(", "))), arrow(), word, away);
    line.addEventListener("contextmenu", (event) => {
      if (!getSelection().isCollapsed) return;
      event.preventDefault();
      openMenu(away, waysOut(row), { name: row.written, at: { x: event.clientX, y: event.clientY } });
    });
    return line;
  }
  /** What an example or a spoken command shows, in the columns of the list. */
  const plainRow = (what, does) => make("div", { className: "word-columns word-row", role: "listitem" }, make("span", { className: "word-said" }, own(what)), arrow(), make("span", { className: "word-does" }, does));

  const empty = make("div", { className: "words-empty" }, make("p", {}, say.say("terms.note")),
    make("div", { role: "list", className: "is-example" }, plainRow(say.say("terms.heardExample"), say.say("terms.writtenExample"))));
  const nothing = make("p", { className: "words-nothing", role: "status" });

  // ---------- the page ----------
  const spokenIn = say.language === "ru" ? "ru" : "en"; // the two languages that have commands
  const commands = make("section", { className: "spoken-commands", "aria-labelledby": "spoken-commands" },
    make("h2", { id: "spoken-commands" }, say.label("commands.title")),
    make("p", {}, say.say("guide.rulesLanguages")),
    make("div", { role: "list" }, ["scratch", "newLine"].map((name) => plainRow(say.say(`commands.${name}.${spokenIn}`), say.say(`commands.${name}Does`)))));
  const notices = part(make("div", { className: "word-notices" }));
  const node = scrollPage("dictionary",
    make("div", { className: "words-head" }, pageTitle(say.label("terms.title")), morePill({
      kind: "quiet",
      items: () => [
        { label: say.label("settings.devices"), hint: say.say("settings.devicesNote"), does: "devices", act: () => frame.openSettings("devices") },
        { label: say.label("settings.howItWorks"), does: "how-it-works", act: () => frame.go({ name: "guide" }) },
      ],
    })),
    notices.host, form, find, empty, nothing);
  const list = longList({ scroller: node, name: say.label("terms.title"), draw: drawRow });
  node.firstChild.append(list.node, commands, wayBack);

  function paintNotices() {
    const isDamaged = app.notices.includes("notice.dictionaryDamaged");
    show(notices.host, isDamaged);
    notices.draw([isDamaged], () => isDamaged && note(say.say("notice.dictionaryDamaged"), {
      control: pill({
        icon: "il-close", title: say.label("stats.close"), kind: "quiet", does: "put-away",
        act() {
          app.notices = app.notices.filter((one) => one !== "notice.dictionaryDamaged");
          attempt("put_notice_away", { notice: "notice.dictionaryDamaged" });
          said.focus({ preventScroll: true });
          tell("notices");
        },
      }),
    }));
  }

  let drawn = [];
  function paintList() {
    const from = [app.terms, visit.added, visit.returned, visit.query];
    if (drawn.length && from.every((one, at) => one === drawn[at])) return;
    drawn = from;
    known = writtenNow(app.terms);
    const all = rowsOf(app.terms, { fresh: visit.added, returned: visit.returned });
    rows = matching(all, visit.query);
    show(find, all.length > SEARCHED_ABOVE);
    show(empty, !all.length);
    write(nothing, all.length && !rows.length ? say.label("history.nothingFound") : "");
    show(list.node, rows.length);
    list.show(rows);
    advise();
  }
  function paint() {
    paintNotices();
    paintList();
    const { removal } = visit;
    show(wayBack, removal);
    write(removed, removal ? say.say("terms.removed", { word: glimpse(removal.entries[0].spoken) }) : "");
  }

  /** Ctrl+Z brings a word back, where nothing is being written. The note over the Record button has an Undo of its own. */
  function key(event) {
    if (!visit.removal || event.defaultPrevented || event.repeat || ctrlLetter(event) !== "z") return;
    if (event.target.closest?.("input, textarea, [contenteditable], .menu, .record-note")) return;
    event.preventDefault();
    event.stopPropagation(); // what was deleted from the list before it waits its turn
    undo();
  }
  // The keyboard may be on the sheet or in the list: a press beside the words takes it there.
  addEventListener("keydown", key, true);

  direct(said);
  direct(written);
  paint();
  // A search went to one word: it is in sight, and lit for a moment.
  const isLookedFor = page.word ? rows.findIndex(({ entries }) => entries.some(({ spoken }) => spoken === page.word)) : -1;
  if (isLookedFor >= 0)
    queueMicrotask(() => {
      const row = list.at(isLookedFor);
      row.scrollIntoView({ block: "center" });
      row.classList.add("is-found");
    });

  return {
    node,
    paint(changed) {
      if (["terms", "notices"].some((one) => changed.has(one))) paint();
    },
    land() {
      said.focus({ preventScroll: true });
    },
    close() {
      isLeft = true;
      isRemade = say !== app.say;
      removeEventListener("keydown", key, true);
      list.close();
    },
  };
}
