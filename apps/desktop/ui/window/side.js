// The left of the window: the search, the three places, and everything that was
// said. The list holds years of dictations, so only the rows on the screen
// exist. Every kind of row has a height of its own that never changes, and so
// the place of each is known without laying it out.

import { app, attempt, invoke, on, tell } from "./app.js";
import { clock, closeMenu, openMenu, textTabs } from "./controls.js";
import { inTurn, make, own, part, show, sign, write } from "./dom.js";
import { SCOPES, begun, coveredShare, isRecording, isWordless, keepSame, lengthOf, lineOf, parts, passage } from "./list-index.mjs";
import * as place from "./place.mjs";
import { recorder } from "./recorder.js";
import { rowLine } from "./row-line.js";
import { matching, plain } from "./settings-list.mjs";
import { sound } from "./sound.js";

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
/** Free at the end for the Record button. */
const END = 88;
/** So many rows more are ready above and below what is seen. */
const SPARE = 6;
/** A search shows no more settings and words than these: they stand above what was said, which is what a search is for. */
const FINDS = 5;
const PAUSE = 120; // milliseconds after the last letter

export function side(frame) {
  // ---------- the search ----------
  const field = make("input", { type: "text", id: "search", autocomplete: "off", spellcheck: false });
  const keys = make("kbd", { "aria-hidden": "true" }, "Ctrl F");
  const clear = make("button", { type: "button", className: "clear", dataset: { does: "clear-search" } }, sign("il-close"));
  const search = make("label", { className: "search" }, sign("il-search"), field, keys, clear);

  const search_ = { query: "", found: null, scope: "all" };
  let waiting = null;
  const look = inTurn(async () => {
    const query = search_.query.trim();
    if (!query) return;
    const answer = await invoke("search_everything", { query }).catch(() => ({ exact: [], related: [] }));
    if (query !== search_.query.trim()) return;
    search_.found = { exact: keepSame(search_.found?.exact ?? [], answer.exact), related: keepSame(search_.found?.related ?? [], answer.related) };
    sort();
    answered?.();
    answered = null;
  });
  /** Return was pressed before the answer was here. */
  let answered = null;

  function type(query) {
    // A search begins in everything: under Recordings it would say that a dictation is not there.
    if (!search_.query.trim() && query.trim()) search_.scope = "all";
    search_.query = query;
    if (field.value !== query) field.value = query;
    show(keys, !query);
    show(clear, Boolean(query));
    clearTimeout(waiting);
    if (query.trim()) waiting = setTimeout(look, PAUSE);
    else search_.found = null;
    paintScopes();
    sort();
  }
  field.addEventListener("input", () => type(field.value));
  clear.addEventListener("click", () => {
    type("");
    field.focus();
  });
  field.addEventListener("keydown", (event) => {
    if (event.key === "ArrowDown") list.focus();
    else if (event.key === "Enter") openFirst();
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
  /** The things that were said, in their order, and where each is among `items`. */
  let order = [];
  let whereIs = new Map();
  let from = []; // what the items were made of
  /** The rows that exist, by their key. */
  const standing = new Map();
  /** The row the arrows go on from, and the one a choice of several began with. */
  let active = null;
  let anchor = null;
  /** The recording that is being named. */
  let naming = null;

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
    return [...settings, ...words].slice(0, FINDS);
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
    if (isWaiting && items.length) {
      items = [...finds(), ...items.filter(({ kind }) => !["find", "live"].includes(kind))];
    } else {
      items = finds();
      if (!isSearching && (recorder.isRunning || recorder.left)) items.push({ kind: "live", key: "live" });
      for (const { kind, day, items: said } of all) {
        items.push({ kind: "heading", key: `${kind}-${day}`, title: kind === "similar" ? app.say.label("history.similar") : app.say.dayHeading(day) });
        for (const { row, hit } of said) items.push({ kind: "row", key: `${kind === "similar" ? "s-" : ""}${row.id}`, id: row.id, row, hit, isSimilar: kind === "similar" });
      }
      if (!all.length) items.push({ kind: "nothing", key: "nothing", title: app.say.label(isSearching ? "history.nothingFound" : search_.scope === "recordings" ? "window.noRecordings" : "history.emptyTitle") });
    }
    let top = 0;
    whereIs = new Map();
    items.forEach((item, at) => {
      item.top = top;
      top += HEIGHTS[item.kind];
      if (item.kind === "row" && !whereIs.has(item.id)) whereIs.set(item.id, at);
    });
    const were = order;
    order = [...whereIs.keys()];
    // Who looks at several of them wants to know which of them are still in sight.
    if (were.length !== order.length || were.some((id, index) => id !== order[index])) tell("order");
    rows.style.height = `${top + END}px`;
    const stays = before.isIt && before.at > 0 && before.items.find((item) => item.kind === "row" && item.top >= before.at && whereIs.has(item.id));
    if (stays) list.scrollTop = before.at + items[whereIs.get(stays.id)].top - stays.top;
    paintRows();
  }

  /** Makes the rows that came onto the screen, and lets go of those that left it. */
  function paintRows() {
    if (!list.clientHeight) return;
    const first = list.scrollTop;
    const last = first + list.clientHeight;
    let low = 0;
    for (let high = items.length; low < high;) {
      const middle = (low + high) >> 1;
      if (items[middle].top + HEIGHTS[items[middle].kind] <= first) low = middle + 1;
      else high = middle;
    }
    const seen = new Set();
    const chosen = new Set(place.chosen(frame.place.page));
    const isWide = chosen.size > 0;
    for (let at = Math.max(0, low - SPARE); at < items.length && items[at].top < last + SPARE * HEIGHTS.row; at += 1) {
      const item = items[at];
      seen.add(item.key);
      const made = madeOf(item);
      let row = standing.get(item.key);
      if (!row || made.length !== row.made.length || made.some((one, index) => one !== row.made[index])) {
        row?.close();
        const next = { ...draw(item), made, top: null };
        if (row) row.node.replaceWith(next.node);
        else rows.append(next.node);
        standing.set(item.key, (row = next));
      }
      if (row.top !== item.top) row.node.style.transform = `translateY(${(row.top = item.top)}px)`;
      if (item.kind === "row") {
        const isChosen = isWide && chosen.has(item.id);
        if (row.isChosen !== isChosen) row.node.setAttribute("aria-selected", String((row.isChosen = isChosen)));
        row.node.classList.toggle("is-active", item.id === active);
      } else if (item.kind === "live") row.node.setAttribute("aria-selected", String(frame.place.page.name === "live"));
    }
    for (const [key, row] of standing) {
      // The field for a name is not taken away while somebody writes in it.
      if (seen.has(key) || (naming && key === naming)) continue;
      row.close();
      row.node.remove();
      standing.delete(key);
    }
    const now = active && standing.get(items[whereIs.get(active)]?.key);
    if (now) list.setAttribute("aria-activedescendant", now.node.id);
    else list.removeAttribute("aria-activedescendant");
  }

  /** Everything the picture of a row is made of. */
  function madeOf(item) {
    if (item.kind === "row") return [item.row, item.hit, item.isSimilar, app.say, app.preferences.coverHistory, naming === item.key];
    if (item.kind === "live") return [app.say, recorder.phase];
    return [item.title, item.place];
  }

  function draw(item) {
    const close = () => {};
    if (item.kind === "heading") return { node: make("div", { className: "heading", role: "presentation" }, item.title), close };
    if (item.kind === "nothing") return { node: make("p", { className: "nothing" }, item.title), close };
    if (item.kind === "find") {
      const node = make("button", { type: "button", className: "find", tabIndex: -1 }, make("span", { title: item.title }, item.isOwn ? own(item.title) : item.title), make("small", {}, item.place));
      node.addEventListener("click", item.go);
      return { node, close };
    }
    if (item.kind === "live") {
      const isOver = !recorder.isRunning;
      const words = isOver ? "window.lastRecording" : { paused: "take.paused", saving: "take.writing" }[recorder.phase] ?? "meetings.recording";
      const node = make("div", { className: "row", role: "option", id: "row-live" }, make("div", { className: "row-head" }, make("i", { className: `dot is-small${recorder.phase === "live" ? "" : " is-open"}` }), app.say.label(words)), make("div", { className: "row-foot" }, make("span", { className: "row-time" }, app.say.time(recorder.startedAt))));
      node.addEventListener("click", () => (frame.go({ name: "live" }), frame.putListAway()));
      return { node, close };
    }
    return drawSaid(item);
  }

  function drawSaid({ row, hit, isSimilar, key }) {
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
    else if (covered && !(isIt && row.title) && text) head.append(make("i", { className: "cover", "aria-hidden": "true" }));
    else if (text) head.append(own(lineOf(text)));
    else head.append(quiet(app.say.label("meetings.recording")));
    const cover = head.querySelector(".cover");
    if (cover) cover.style.width = `${coveredShare(text)}%`;

    const foundAt = isIt && hit?.startMs != null ? clock(hit.startMs / 1000) : null;
    const line = rowLine(row, { isBeside: foundAt !== null });
    const length = lengthOf(row);
    const foot = make("div", { className: `row-foot${news ? " is-told" : ""}` },
      make("span", { className: "row-time" }, isSimilar ? app.say.day(new Date(begun(row) * 1000)) : app.say.time(begun(row))), line.node,
      make("span", { className: "row-place", ...(news && { title: news }) }, news || (length ? clock(Math.round(length)) : "")));
    const node = make("div", { className: "row", role: "option", id: `row-${key}`, dataset: { id: row.id }, title: app.say.when(begun(row)) }, head, foot);
    if (foundAt) foot.firstChild.after(make("span", { className: "row-at" }, foundAt));
    return { node, close: line.close };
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
      if (!event.isComposing && ["Enter", "Escape"].includes(event.key)) {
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
    const day = items[whereIs.get(id) - 1]?.kind === "heading" ? HEIGHTS.heading : 0;
    const room = list.clientHeight - END;
    if (item.top - day < list.scrollTop) list.scrollTop = item.top - day;
    else if (item.top + HEIGHTS.row > list.scrollTop + room) list.scrollTop = item.top + HEIGHTS.row - room;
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
  const rangeTo = (id) => {
    const [a, b] = [order.indexOf(anchor ?? id), order.indexOf(id)].sort((one, two) => one - two);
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
    const chosen = place.chosen(frame.place.page);
    const ids = chosen.includes(id) ? chosen : [id];
    active = id;
    paintRows();
    openMenu(list, [
      ids.length === 1 && !isRecording(row) && !isWordless(row) && { label: app.say.label("history.copy"), keys: "Ctrl C", act: () => frame.copySaid(ids) },
      ids.length === 1 && isRecording(row) && { label: app.say.label("window.rename"), keys: "F2", act: () => rename(id) },
      { label: app.say.label("history.delete"), keys: "Del", isDanger: true, act: () => frame.deleteSaid(ids) },
    ].filter(Boolean), { name: app.say.label("window.more"), at: { x: event.clientX, y: event.clientY } });
  });
  list.addEventListener("keydown", (event) => {
    if (event.target !== list) return;
    const now = active && whereIs.has(active) ? order.indexOf(active) : -1;
    const page = Math.max(1, Math.floor((list.clientHeight - END) / HEIGHTS.row) - 1);
    const to = { ArrowDown: now + 1, ArrowUp: now - 1, PageDown: now + page, PageUp: now - page, Home: 0, End: order.length - 1 }[event.key];
    const chosen = place.chosen(frame.place.page).filter((id) => whereIs.has(id));
    if (to !== undefined && !event.altKey) {
      if (event.key === "ArrowUp" && now <= 0) field.focus();
      else if (order.length) {
        active = order[Math.max(0, Math.min(order.length - 1, to))];
        if (event.shiftKey) choose(rangeTo(active), { isAdding: true });
        else {
          anchor = active;
          choose([active], { isAdding: true });
        }
        reveal(active);
      }
    } else if (event.key === " " && chosen.length === 1) event.repeat || frame.playSaid(chosen[0]);
    else if (event.key === "Enter" && chosen.length) frame.land();
    else if (event.key === "F2" && chosen.length === 1) rename(chosen[0]);
    else if (["Delete", "Backspace"].includes(event.key) && chosen.length) event.repeat || frame.deleteSaid(chosen);
    else if (event.ctrlKey && event.code === "KeyA" && order.length) choose(order, { isAdding: true });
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

  const fold = make("button", { type: "button", className: "pill is-quiet is-round fold", dataset: { does: "fold" } }, sign("il-side"));
  fold.addEventListener("click", () => frame.toggleList());
  const node = make("aside", { className: "side" },
    make("div", { className: "side-top" }, search, fold),
    make("nav", { className: "places" }, places.map(({ button }) => button)),
    scopes.host, list, make("div", { className: "list-end", "aria-hidden": "true" }));

  let said = null;
  function paint() {
    if (said !== app.say) {
      said = app.say;
      node.setAttribute("aria-label", app.say.label("window.list"));
      list.setAttribute("aria-label", app.say.label("window.everything"));
      field.placeholder = app.say.label("history.search");
      field.setAttribute("aria-label", field.placeholder);
      search.title = `${field.placeholder} (Ctrl+F)`;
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
    if (changed.has("hidden")) {
      closeMenu();
      type("");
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
    clearSearch: () => type(""),
  };
}
