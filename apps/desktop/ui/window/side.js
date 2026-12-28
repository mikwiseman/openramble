// The left of the window: the search, the three places, and everything that was
// said. The list holds years of dictations, so only the rows on the screen
// exist. Every kind of row has a height of its own that never changes, and so
// the place of each is known without laying it out.

import { app, attempt, invoke, on, tell } from "./app.js";
import { announce, clock, closeMenu, openMenu, textTabs } from "./controls.js";
import { attribute, inTurn, make, own, part, show, sign, write } from "./dom.js";
import { ctrlLetter, isActionKey, isPlainKey } from "./keys.mjs";
import { SCOPES, begun, coveredShare, isJustMade, isRecording, isWordless, keepSame, lengthOf, lineOf, parts, passage } from "./list-index.mjs";
import * as place from "./place.mjs";
import { recorder } from "./recorder.js";
import { rowLine } from "./row-line.js";
import { matching, plain } from "./settings-list.mjs";
import { isCovered, sound } from "./sound.js";

/** In a page whose letters are 16 high. Larger text has higher rows: `measure`. */
const FEET = { heading: 34, row: 55, find: 36, live: 55, nothing: 60 };
const HEIGHTS = { ...FEET };
let letters = 16;
/** Whether the size of the text is another than last time. */
function measure() {
  const now = parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
  if (now === letters) return false;
  letters = now;
  for (const [kind, height] of Object.entries(FEET)) HEIGHTS[kind] = Math.round((height * now) / 16);
  return true;
}
/** Free at the end for the Record button. What stands over it needs more: `frame.notesHigh`. */
const END = 88;
/** So many rows more are ready above and below what is seen. */
const SPARE = 6;
/** Free above the first row where no day stands over it: over the recording that runs, and over a setting that was found. */
const FREE = 8;
/** A search shows no more settings and words than these: they stand above what was said, which is what a search is for. */
const FINDS = 5;
const PAUSE = 120; // milliseconds after the last letter
/** The keys that move the keyboard somewhere. Whoever uses one wants to see where it is. */
const MOVES = new Set(["Tab", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "PageDown", "PageUp", "Home", "End"]);
/** What the arrows stop at. */
const isStop = ({ kind }) => ["row", "find", "live"].includes(kind);
const nameOf = (item) => item.id ?? item.key;

export function side(frame) {
  // ---------- the search ----------
  const field = make("input", { type: "text", role: "searchbox", id: "search", autocomplete: "off", spellcheck: false, "aria-describedby": "search-keys" });
  const keys = make("kbd", { id: "search-keys", "aria-hidden": "true" }, "Ctrl F");
  const clear = make("button", { type: "button", className: "clear", dataset: { does: "clear-search" } }, sign("il-close"));
  const search = make("label", { className: "search" }, sign("il-search"), field, keys, clear);

  const search_ = { query: "", found: null, scope: "all" };
  let waiting = null;
  let composing = false;
  let wasNothing = false; // said for these letters already: the list is read again whenever something was said
  const look = inTurn(async () => {
    const query = search_.query.trim();
    if (composing || !query) return;
    const answer = await invoke("search_everything", { query }).catch(() => ({ exact: [], related: [] }));
    if (composing || query !== search_.query.trim()) return;
    search_.found = { exact: keepSame(search_.found?.exact ?? [], answer.exact), related: keepSame(search_.found?.related ?? [], answer.related) };
    sort();
    const isNothing = items.length === 1 && items[0].kind === "nothing";
    if (isNothing && !wasNothing) announce(items[0].title);
    wasNothing = isNothing;
    answered?.();
    answered = null;
  });
  /** Return was pressed before the answer was here. */
  let answered = null;

  function type(query) {
    // A search begins in everything: under Recordings it would say that a dictation is not there.
    if (!search_.query.trim() && query.trim()) search_.scope = "all";
    if (query !== search_.query) {
      wasNothing = false;
      answered = null;
    }
    search_.query = query;
    if (field.value !== query) {
      field.value = query;
      composing = false; // the word that was being composed is gone
    }
    show(keys, !query);
    attribute(field, "aria-describedby", query ? null : keys.id);
    show(clear, Boolean(query));
    clearTimeout(waiting);
    if (query.trim()) waiting = setTimeout(look, PAUSE);
    else {
      search_.found = null;
      answered = null;
    }
    paintScopes();
    sort();
  }
  // Wait for the whole word, including when the final input precedes compositionend.
  field.addEventListener("compositionstart", () => (composing = true));
  field.addEventListener("compositionend", () => {
    composing = false;
    type(field.value);
  });
  field.addEventListener("input", (event) => {
    if (event.isComposing) composing = true;
    type(field.value);
  });
  clear.addEventListener("click", () => {
    composing = false;
    answered = null;
    type("");
    field.focus();
  });
  field.addEventListener("keydown", (event) => {
    if (!isPlainKey(event)) return;
    if (event.key === "ArrowDown") {
      // The first row is marked and not opened yet: Enter opens it.
      active = stops[0] ?? null;
      list.focus();
    } else if (event.key === "Enter") openFirst();
    // The first Escape empties the field, the second one leaves it.
    else if (event.key === "Escape" && search_.query) type("");
    else if (event.key === "Escape") list.focus();
    else return;
    event.preventDefault();
    event.stopPropagation();
  });
  function openFirst() {
    if (!search_.query.trim()) return;
    const first = () => {
      const one = items.find(({ kind }) => kind === "find" || kind === "row");
      if (!one) return;
      if (one.kind === "find") one.go();
      else choose([one.id]);
    };
    if (search_.found) first();
    else {
      answered = first;
      clearTimeout(waiting);
      look();
    }
  }

  // ---------- the places ----------
  const places = ["home", "dictionary", "settings"].map((name) => {
    const button = make("button", { type: "button", className: "place", dataset: { does: `place-${name}` } }, sign({ home: "il-home", dictionary: "il-words", settings: "il-settings" }[name]), make("span"));
    button.addEventListener("click", () => {
      frame.go({ name });
      frame.putListAway();
    });
    return { name, button };
  });
  const names = { home: "window.home", dictionary: "terms.title", settings: "settings" };
  const scopes = part(make("div", { className: "scopes" }));
  function paintScopes() {
    const words = { all: "window.all", dictations: "window.dictations", recordings: "meetings.title" };
    scopes.draw([app.say, search_.scope], () =>
      textTabs({
        name: app.say.say("window.show"), isSmall: true, does: "scope", choice: search_.scope, options: SCOPES.map((id) => ({ id, label: app.say.label(words[id]) })),
        choose: (scope) => {
          search_.scope = scope;
          paintScopes();
          sort();
          list.scrollTop = 0;
        },
      }));
  }

  // ---------- the list ----------
  const rows = make("div", { className: "rows" });
  const list = make("div", { className: "list", role: "listbox", id: "list", tabIndex: 0, "aria-multiselectable": "true" }, rows);
  /** From the first to the last: `{ kind, key, top, ... }`. */
  let items = [];
  let tall = 0; // all of them together
  /** What the arrows stop at, by its name, and where each is among `items`. */
  let stops = [];
  let whereIs = new Map();
  /** Of these the things that were said. */
  let order = [];
  let from = []; // what the items were made of
  /** The rows that exist, by their key. */
  const standing = new Map();
  /** The row the arrows go on from, and the one a choice of several began with. */
  let active = null;
  let anchor = null;
  /** The recording that is being named. */
  let naming = null;
  /** Since when somebody could see a dictation arrive, in seconds since 1970. */
  let seenSince = Date.now() / 1000;

  // The ring of the keyboard is for whoever moves by keys. A browser also shows
  // it where a page gives the keyboard back, after a click and after a menu.
  let isByKeys = false;
  function byKeys(is) {
    if (isByKeys !== is) list.classList.toggle("is-by-keys", (isByKeys = is));
  }
  addEventListener("pointerdown", () => byKeys(false), true);
  addEventListener("keydown", (event) => MOVES.has(event.key) && byKeys(true), true);
  list.addEventListener("focus", () => {
    if (!isByKeys) return;
    if (!whereIs.has(active)) active = stops[0] ?? null;
    reveal(active);
  });

  function finds() {
    const query = search_.query;
    if (!query.trim()) return [];
    const wanted = plain(query.trim());
    const settings = matching(query, app.say.label, frame.hasSetting).map((setting) => ({
      kind: "find", key: `setting-${setting.id}`, title: app.say.label(setting.name), place: app.say.label("settings"),
      go: () => (frame.openSettings(setting.id), frame.putListAway()),
    }));
    const words = app.terms.filter(({ spoken, written }) => [spoken, written].some((one) => plain(one).includes(wanted))).map(({ spoken, written }) => ({
      kind: "find", key: `word-${spoken}`, title: written, place: app.say.label("terms.title"), isOwn: true,
      go: () => (frame.go({ name: "dictionary", word: spoken }), frame.putListAway()),
    }));
    const found = [...settings, ...words].slice(0, FINDS);
    return found.length ? [{ kind: "heading", key: "finds", title: app.say.label("window.finds") }, ...found] : [];
  }

  /** Works out the list, if something it is made of is another. */
  function sort() {
    const day = new Date().toDateString(); // at midnight Today becomes Yesterday
    const made = [app.say, app.history, app.recordings, app.terms, search_.scope, search_.found, search_.query, day, recorder.isRunning, recorder.left, app.platform];
    if (made.length === from.length && made.every((one, at) => one === from[at])) return paintRows();
    // Something new at the top does not move what somebody reads further down.
    const before = { items, at: list.scrollTop, isIt: from.length && [4, 6].every((at) => from[at] === made[at]) };
    from = made;
    const isSearching = Boolean(search_.query.trim());
    const all = parts({ history: app.history, recordings: app.recordings, scope: search_.scope, found: isSearching ? search_.found : null });
    const isWaiting = isSearching && !search_.found; // its answer is on its way: what stood there stays
    const note = (id) => ({ kind: "nothing", key: "nothing", title: app.say.label(id) });
    if (isWaiting && items.length) {
      // Drop deleted rows and empty headings even while search results are still pending.
      const live = new Map([
        ...(search_.scope === "recordings" ? [] : app.history),
        ...(search_.scope === "dictations" ? [] : app.recordings),
      ].map((row) => [row.id, row]));
      const kept = [];
      let heading = null;
      for (const item of items) {
        if (item.kind === "heading" && item.key !== "finds") heading = item;
        else if (item.kind === "row" && live.has(item.id)) {
          if (heading) kept.push(heading);
          heading = null;
          const row = live.get(item.id);
          kept.push(row === item.row ? item : { ...item, row });
        }
      }
      items = [...finds(), ...kept];
      if (!items.length) items.push(note("history.nothingFound"));
    } else {
      items = finds();
      if (!isSearching && (recorder.isRunning || recorder.left)) items.push({ kind: "live", key: "live" });
      for (const { kind, day, items: said } of all) {
        items.push({ kind: "heading", key: `${kind}-${day}`, title: kind === "similar" ? app.say.label("history.similar") : app.say.dayHeading(day) });
        for (const { row, hit } of said) items.push({ kind: "row", key: `${kind === "similar" ? "s-" : ""}${row.id}`, id: row.id, row, hit, isSimilar: kind === "similar" });
      }
      // A setting that was found is something, and so is the recording that runs.
      if (!items.length) items.push(note(isSearching ? "history.nothingFound" : search_.scope === "recordings" ? "window.noRecordings" : "history.emptyTitle"));
    }
    tall = isStop(items[0]) ? FREE : 0;
    whereIs = new Map();
    items.forEach((item, at) => {
      item.top = tall;
      tall += HEIGHTS[item.kind];
      if (!isStop(item) || whereIs.has(nameOf(item))) return;
      whereIs.set(nameOf(item), at);
      item.nth = whereIs.size;
    });
    stops = [...whereIs.keys()];
    const were = order;
    order = stops.filter((name) => items[whereIs.get(name)].kind === "row");
    // The answer to a search took away the row that the keyboard was on.
    if (isSearching && active && !whereIs.has(active) && document.activeElement === list) active = stops[0] ?? null;
    // Who looks at several of them wants to know which of them are still in sight.
    if (were.length !== order.length || were.some((id, index) => id !== order[index])) tell("order");
    rows.style.height = `${tall + end()}px`;
    const stays = before.isIt && before.at > 0 && before.items.find((item) => item.kind === "row" && item.top >= before.at && whereIs.has(item.id));
    if (stays) list.scrollTop = before.at + items[whereIs.get(stays.id)].top - stays.top;
    paintRows();
  }

  let notesHigh = 0;
  const end = () => END + notesHigh;
  /** Something stands over the Record button, or left it. What was in sight does not go under it. */
  function layEnd() {
    const seen = list.scrollTop + list.clientHeight;
    const wasAtEnd = list.scrollTop > 0 && seen >= list.scrollHeight - 1;
    const item = items[whereIs.get(active)];
    const wasSeen = item && item.top >= list.scrollTop && item.top + HEIGHTS[item.kind] <= seen - end();
    notesHigh = frame.notesHigh;
    rows.style.height = `${tall + end()}px`;
    if (wasAtEnd) list.scrollTop = list.scrollHeight;
    else if (wasSeen) reveal(active);
  }

  /** Makes the rows that came onto the screen, and lets go of those that left it. */
  function paintRows() {
    if (!list.clientHeight) return;
    const top = list.scrollTop;
    list.classList.toggle("is-scrolled", top > 0);
    let first = 0;
    for (let high = items.length; first < high;) {
      const middle = (first + high) >> 1;
      if (items[middle].top + HEIGHTS[items[middle].kind] <= top) first = middle + 1;
      else high = middle;
    }
    first = Math.max(0, first - SPARE);
    let last = first;
    const bottom = top + list.clientHeight + SPARE * HEIGHTS.row;
    while (last < items.length && items[last].top < bottom) last += 1;
    const shown = items.slice(first, last);
    const seen = new Set(shown.map(({ key }) => key));
    for (const [key, row] of standing) {
      // The field for a name is not taken away while somebody writes in it.
      if (seen.has(key) || (naming && key === naming)) continue;
      row.close();
      row.node.remove();
      standing.delete(key);
    }

    const chosen = new Set(place.chosen(frame.place.page));
    const isLive = frame.place.page.name === "live";
    // They stand in the page in their order, because a screen reader reads them so.
    let next = rows.firstChild;
    for (const item of shown) {
      const made = madeOf(item);
      let row = standing.get(item.key);
      const isWrittenIn = row?.isNamed && naming === item.key; // its words can change meanwhile, and the field stays
      if (!row || (!isWrittenIn && (made.length !== row.made.length || made.some((one, index) => one !== row.made[index])))) {
        const drawn = { ...draw(item, row), made, isNamed: naming === item.key };
        if (row) {
          if (row.line !== drawn.line) row.close();
          if (next === row.node) next = drawn.node;
          row.node.replaceWith(drawn.node);
        }
        standing.set(item.key, (row = drawn));
      }
      if (row.node === next) next = next.nextSibling;
      // Moved, a field would lose the keyboard.
      else if (!isWrittenIn) rows.insertBefore(row.node, next);
      if (row.top !== item.top) row.node.style.transform = `translateY(${(row.top = item.top)}px)`;
      if (!isStop(item)) continue;
      const isChosen = item.kind === "row" ? chosen.has(item.id) : item.kind === "live" && isLive;
      if (row.isChosen !== isChosen) row.node.setAttribute("aria-selected", String((row.isChosen = isChosen)));
      if (row.nth !== item.nth) row.node.setAttribute("aria-posinset", (row.nth = item.nth));
      if (row.of !== stops.length) row.node.setAttribute("aria-setsize", (row.of = stops.length));
      row.node.classList.toggle("is-active", nameOf(item) === active);
    }
    const now = active && standing.get(items[whereIs.get(active)]?.key);
    if (now) list.setAttribute("aria-activedescendant", now.node.id);
    else list.removeAttribute("aria-activedescendant");
  }

  /** Everything the picture of a row is made of. */
  function madeOf(item) {
    if (item.kind === "row") return [item.row, item.hit, item.isSimilar, app.say, app.preferences.coverHistory, naming === item.key];
    if (item.kind === "live") return [app.say, recorder.phase, recorder.startedAt];
    return [item.title, item.place];
  }

  let count = 0; // a word can hold anything, and an id cannot
  /** `before` is the row that stands there now, if there is one. */
  function draw(item, before) {
    const close = () => {};
    if (item.kind === "heading") return { node: make("div", { className: "heading", role: "presentation" }, item.title), close };
    if (item.kind === "nothing") return { node: make("p", { className: "nothing" }, item.title), close };
    if (item.kind === "find") {
      const node = make("div", { className: "find", role: "option", id: `find-${(count += 1)}` }, make("span", { title: item.title }, item.isOwn ? own(item.title) : item.title), make("small", {}, item.place));
      node.addEventListener("click", () => open(item));
      return { node, close };
    }
    if (item.kind === "live") {
      const isOver = !recorder.isRunning;
      const words = isOver ? "window.lastRecording" : { paused: "take.paused", saving: "take.writing" }[recorder.phase] ?? "meetings.recording";
      const node = make("div", { className: "row", role: "option", id: "row-live" }, make("div", { className: "row-head" }, make("i", { className: `dot is-small${recorder.phase === "live" ? "" : " is-open"}`, "aria-hidden": "true" }), app.say.label(words)), make("div", { className: "row-foot" }, make("span", { className: "row-time" }, app.say.time(recorder.startedAt))));
      node.addEventListener("click", () => open(item));
      return { node, close };
    }
    return drawSaid(item, before);
  }

  function drawSaid({ row, hit, isSimilar, key }, before) {
    const covered = app.preferences.coverHistory || row.voiceLockSuppressed;
    const isIt = isRecording(row);
    const text = isIt ? row.title || row.preview : row.text;
    const head = make("div", { className: "row-head" });
    const state = isIt && { live: "meetings.transcribing", waitingForModel: "meetings.waitingForModel", failed: "meetings.failed", partial: "meetings.partial" }[row.transcriptionState];
    const news = state && app.say.label(state);
    if (naming === key) head.append(nameField(row));
    else if (row.voiceLockSuppressed) head.append(quiet(app.say.label("history.anotherVoice")));
    else if (!isIt && isWordless(row)) head.append(quiet(app.say.label("history.wordless")));
    else if (hit && !app.preferences.coverHistory) head.append(...marked(passage(hit)));
    else if (covered && !(isIt && row.title) && text) head.append(make("i", { className: "cover", "aria-hidden": "true" }), make("span", { className: "is-only-heard" }, app.say.say("said.covered")));
    else if (text) head.append(own(lineOf(text)));
    // It has no words yet, or nobody spoke. It does not run any more.
    else head.append(quiet(app.say.when(begun(row))));
    const cover = head.querySelector(".cover");
    if (cover) cover.style.width = `${coveredShare(text)}%`;

    const foundAt = isIt && hit?.startMs != null ? clock(hit.startMs / 1000) : null;
    // A sentence about what went wrong has the room of the line.
    // The voice is the same when only the words are covered or named anew: its line stays, and does not go out and come back.
    const isBeside = foundAt !== null;
    const isKept = !news && before?.line && before.said === row && before.isBeside === isBeside;
    const line = news ? null : isKept ? before.line : rowLine(row, { isBeside, grows: isJustMade(row, { since: seenSince, now: Date.now() / 1000 }) });
    const length = lengthOf(row);
    const foot = make("div", { className: `row-foot${news ? " is-told" : ""}` },
      make("span", { className: "row-time" }, isSimilar ? app.say.day(new Date(begun(row) * 1000)) : app.say.time(begun(row))), line?.node,
      make("span", { className: "row-place", ...(news && { title: news }) }, news || (length ? clock(Math.round(length)) : "")));
    const node = make("div", { className: "row", role: "option", id: `row-${key}`, dataset: { id: row.id }, title: app.say.when(begun(row)) }, head, foot);
    if (foundAt) foot.firstChild.after(make("span", { className: "row-at" }, foundAt));
    return { node, line, said: row, isBeside, close: () => line?.close() };
  }
  const quiet = (text) => make("span", { className: "is-quiet" }, text);
  function marked({ text, marks }) {
    const line = own("");
    let cursor = 0;
    for (const [a, b] of marks) {
      line.append(text.slice(cursor, a), make("mark", {}, text.slice(a, b)));
      cursor = b;
    }
    line.append(text.slice(cursor));
    return [line];
  }

  // ---------- a name ----------
  function nameField(row) {
    const input = make("input", { type: "text", className: "row-name", value: row.title ?? "", placeholder: app.say.when(begun(row)), "aria-label": app.say.label("window.recordingName"), dir: "auto" });
    let isDone = false;
    const finish = (isKept) => {
      if (isDone) return;
      isDone = true;
      naming = null;
      const title = input.value.trim() || null;
      if (isKept && title !== (row.title || null)) attempt("rename_meeting", { id: row.id, title });
      paintRows();
    };
    input.addEventListener("keydown", (event) => {
      if (isActionKey(event) && ["Enter", "Escape"].includes(event.key)) {
        event.preventDefault();
        // First, because a field that loses the keyboard keeps the name.
        finish(event.key === "Enter");
        list.focus();
      }
      event.stopPropagation();
    });
    // A click anywhere else keeps the name.
    input.addEventListener("blur", () => finish(true));
    queueMicrotask(() => {
      input.focus({ preventScroll: true });
      input.select();
    });
    return input;
  }
  /** Writes the name of a recording in its row. */
  function rename(id) {
    const at = whereIs.get(id);
    if (at === undefined || !isRecording(items[at].row)) return false;
    reveal(id);
    naming = items[at].key;
    paintRows();
    return true;
  }

  // ---------- choosing ----------
  /** Brings a row onto the screen. */
  function reveal(id) {
    const item = items[whereIs.get(id)];
    if (!item) return;
    const at = whereIs.get(id);
    // The day over it comes into sight with it.
    const day = at === 0 ? item.top : items[at - 1].kind === "heading" ? HEIGHTS.heading : 0;
    const room = list.clientHeight - end();
    const foot = item.top + HEIGHTS[item.kind];
    if (item.top - day < list.scrollTop) list.scrollTop = item.top - day;
    else if (foot > list.scrollTop + room) list.scrollTop = foot - room;
    paintRows();
  }
  function choose(ids, { isAdding = false } = {}) {
    frame.go({ name: "said", ids });
    const [id] = ids;
    const hit = ids.length === 1 && items[whereIs.get(id)]?.hit;
    // A recording that was found by its words opens at them, ready to play.
    if (hit && hit.startMs != null) sound.seek(items[whereIs.get(id)].row, hit.startMs / 1000);
    if (!isAdding) frame.putListAway();
  }
  /** Opens what is not a dictation or a recording: a setting, a word, or what runs. */
  function open(item) {
    if (item.kind === "find") return item.go();
    frame.go({ name: "live" });
    frame.putListAway();
  }
  /** The arrows come to `name`. */
  function step(name, isAdding) {
    active = name;
    const { kind } = items[whereIs.get(name)];
    if (kind === "row" && isAdding) choose(rangeTo(name), { isAdding: true });
    else if (kind === "row") choose([(anchor = name)], { isAdding: true });
    else if (kind === "live") frame.go({ name: "live" });
    // A setting has a page of its own, which opens when it is asked for and not in passing.
    reveal(name);
  }
  const rangeTo = (id) => {
    const [a, b] = [order.indexOf(order.includes(anchor) ? anchor : id), order.indexOf(id)].sort((one, two) => one - two);
    return order.slice(Math.max(0, a), b + 1);
  };
  const idAt = (target) => target.closest(".row[data-id]")?.dataset.id;

  list.addEventListener("click", (event) => {
    const id = idAt(event.target);
    if (!id || event.target.closest("input")) return;
    active = id;
    if (event.shiftKey) return choose(rangeTo(id), { isAdding: true });
    anchor = id;
    if (event.ctrlKey) {
      const now = place.chosen(frame.place.page);
      const next = now.includes(id) ? now.filter((one) => one !== id) : [...now, id];
      return next.length ? choose(next, { isAdding: true }) : frame.go({ name: "home" });
    }
    choose([id]);
  });
  list.addEventListener("dblclick", (event) => {
    const id = idAt(event.target);
    if (id && !event.target.closest("input")) rename(id);
  });
  list.addEventListener("contextmenu", (event) => {
    const id = idAt(event.target);
    if (!id || event.target.closest("input")) return;
    event.preventDefault();
    event.stopPropagation();
    const row = items[whereIs.get(id)].row;
    const chosen = frame.chosen;
    const ids = chosen.includes(id) ? chosen : [id];
    active = id;
    paintRows();
    openMenu(list, [
      ids.length === 1 && !isRecording(row) && !isWordless(row) && { label: app.say.label("history.copy"), keys: "Ctrl C", isDisabled: isCovered() || row.voiceLockSuppressed, act: () => frame.copySaid(ids) },
      ids.length === 1 && isRecording(row) && { label: app.say.label("window.rename"), keys: "F2", act: () => rename(id) },
      { label: app.say.label("history.delete"), keys: "Del", isDanger: true, act: () => frame.deleteSaid(ids) },
    ].filter(Boolean), { name: app.say.label("window.more"), at: { x: event.clientX, y: event.clientY } });
  });
  list.addEventListener("keydown", (event) => {
    if (event.target !== list || !isActionKey(event)) return;
    const now = stops.indexOf(active);
    const here = items[whereIs.get(active)];
    const page = Math.max(1, Math.floor((list.clientHeight - end()) / HEIGHTS.row) - 1);
    const to = { ArrowDown: now + 1, ArrowUp: now - 1, PageDown: now + page, PageUp: now - page, Home: 0, End: stops.length - 1 }[event.key];
    const chosen = place.chosen(frame.place.page).filter((id) => whereIs.has(id));
    // The ring stands on something that is not open: what is open is not meant then.
    const isBeside = isByKeys && here && !chosen.includes(here.id);
    const isPlain = !event.ctrlKey;
    if (to !== undefined) {
      if (event.key === "ArrowUp" && now <= 0) field.focus();
      else if (stops.length) step(stops[Math.max(0, Math.min(stops.length - 1, to))], event.shiftKey);
    } else if (isPlain && ["Enter", " "].includes(event.key) && isBeside) {
      if (here.kind === "row") choose([(anchor = here.id)]);
      else {
        open(here);
        frame.land();
      }
    } else if (isPlain && event.key === "Enter" && chosen.length) frame.land();
    else if (ctrlLetter(event) === "a" && order.length) choose(order, { isAdding: true });
    else if (isBeside) return;
    else if (isPlain && event.key === " " && chosen.length === 1) event.repeat || frame.playSaid(chosen[0]);
    else if (isPlain && event.key === "F2" && chosen.length === 1) rename(chosen[0]);
    else if (isPlain && ["Delete", "Backspace"].includes(event.key) && chosen.length) event.repeat || frame.deleteSaid(chosen);
    else return;
    event.preventDefault();
    event.stopPropagation();
  });
  let isAsked = false;
  list.addEventListener("scroll", () => {
    if (isAsked) return;
    isAsked = true;
    requestAnimationFrame(() => {
      isAsked = false;
      paintRows();
    });
  }, { passive: true });
  new ResizeObserver(() => {
    if (measure()) from = [];
    sort();
  }).observe(list);

  const fold = make("button", { type: "button", className: "pill is-quiet is-round fold", "aria-controls": "side", "aria-expanded": "true", dataset: { does: "fold" } }, sign("il-side"));
  fold.addEventListener("click", () => frame.toggleList());
  const node = make("aside", { className: "side", id: "side" },
    make("div", { className: "side-top" }, search, fold),
    make("nav", { className: "places", "aria-label": "Ramble" }, places.map(({ button }) => button)),
    scopes.host, list, make("div", { className: "list-end", "aria-hidden": "true" }));

  let said = null;
  function paint() {
    if (said !== app.say) {
      said = app.say;
      node.setAttribute("aria-label", app.say.label("window.list"));
      list.setAttribute("aria-label", app.say.label("window.everything"));
      field.placeholder = app.say.label("history.search");
      field.setAttribute("aria-label", field.placeholder);
      search.title = field.placeholder;
      clear.title = app.say.label("window.clearSearch");
      clear.setAttribute("aria-label", clear.title);
      fold.title = app.say.label("window.fold");
      fold.setAttribute("aria-label", fold.title);
      for (const { name, button } of places) write(button.lastChild, app.say.label(names[name]));
    }
    for (const { name, button } of places) {
      if (frame.place.page.name === name) button.setAttribute("aria-current", "page");
      else button.removeAttribute("aria-current");
    }
    paintScopes();
    sort();
  }
  type("");

  let openId = null;
  on((changed) => {
    if (changed.has("shown")) seenSince = Date.now() / 1000;
    if (changed.has("notes")) layEnd();
    if (changed.has("hidden")) {
      composing = false;
      answered = null;
      closeMenu();
      type("");
      byKeys(false);
      active = anchor = null;
      list.scrollTop = 0;
      return;
    }
    // Another take in the library is looked through as well.
    if ((changed.has("history") || changed.has("recordings")) && search_.query.trim()) look();
    if (changed.has("place") || changed.has("words")) {
      const id = place.open(frame.place.page);
      if (id !== openId) {
        openId = id;
        if (id) {
          active = anchor = id;
          paint();
          return reveal(id);
        }
      }
    }
    if (["words", "place", "history", "recordings", "terms", "preferences", "recorder", "platform", "shown"].some((one) => changed.has(one))) paint();
  });
  // At midnight Today becomes Yesterday, for whoever leaves the window open.
  addEventListener("focus", () => app.say && sort());

  return {
    node,
    paint,
    rename,
    /** The list as the tabs and the search leave it. */
    get order() {
      return order;
    },
    focusList: () => list.focus({ preventScroll: true }),
    focusSearch() {
      field.focus();
      field.select();
    },
    clearSearch() {
      composing = false;
      answered = null;
      type("");
    },
  };
}
