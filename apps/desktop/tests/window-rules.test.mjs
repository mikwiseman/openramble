// The window's decisions, without a page: where it is, what the list shows,
// which settings a search finds.
//
//   node --test apps/desktop/tests/window-rules.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import * as index from "../ui/window/list-index.mjs";
import * as place from "../ui/window/place.mjs";
import { GROUPS, SETTINGS, matching } from "../ui/window/settings-list.mjs";

const home = { name: "home" };
const said = (...ids) => ({ name: "said", ids });

test("a page that does one thing goes back to where it was opened", () => {
  let at = place.go(place.start, { name: "settings" });
  at = place.go(at, { name: "guide" });
  at = place.go(at, { name: "voice" });
  assert.deepEqual(place.leave(at).page, { name: "settings" });
  assert.equal(place.leave(place.go(place.start, { name: "dictionary" })).page.name, "dictionary");
});

test("nothing moves where nothing changes", () => {
  const at = place.go(place.start, said("a", "b"));
  assert.equal(place.go(at, said("b", "a")), at);
  assert.equal(place.forget(at, ["c"]), at);
  assert.equal(place.leave(at), at);
});

test("what is gone leaves the sheet, and its neighbour takes its place", () => {
  const at = place.go(place.start, said("b"));
  const next = place.neighbour(["a", "b", "c"], ["b"]);
  assert.equal(next, "c");
  assert.deepEqual(place.forget(at, ["b"], next).page, said("c"));
  assert.deepEqual(place.forget(at, ["b"]).page, home);
  assert.deepEqual(place.forget(place.go(place.start, said("a", "b")), ["b"], "c").page, said("a"));
  assert.equal(place.neighbour(["a", "b", "c"], ["c"]), "b");
  assert.equal(place.neighbour(["a", "b", "c"], ["a", "c"]), "b");
  assert.equal(place.neighbour(["a"], ["a"]), null);
  // The page one comes back to is not one that is gone.
  const inside = place.go(place.go(place.start, said("b")), { name: "voice" });
  assert.deepEqual(place.leave(place.forget(inside, ["b"])).page, home);
});

test("the list lies over the page in a narrow window, and is put away there first", () => {
  assert.deepEqual(place.shape(1080, null, home), { isNarrow: false, showsList: true, isListBeside: true });
  assert.deepEqual(place.shape(700, null, home), { isNarrow: true, showsList: false, isListBeside: false });
  assert.deepEqual(place.shape(700, false, home), { isNarrow: true, showsList: true, isListBeside: false });
  assert.equal(place.shape(1080, true, home).showsList, false);
  assert.equal(place.shape(1080, null, { name: "welcome" }).showsList, false);
});

test("a recording opens by itself only where what was said is looked at", () => {
  assert.equal(place.yieldsToAnEnd({ name: "settings" }), false);
  assert.equal(place.yieldsToAnEnd(said("a")), true);
  assert.equal(place.yieldsToAStart({ name: "voice" }), false);
  assert.equal(place.yieldsToAStart({ name: "settings" }), true);
});

const noon = new Date(2026, 11, 23, 12).getTime() / 1000;
const dictation = (id, at, text = `Text of ${id}`) => ({ id, at, text, seconds: 4 });
const recording = (id, startedAtUnix) => ({ id, startedAtUnix, duration: 60, title: null, preview: `Text of ${id}` });
const world = {
  history: [dictation("a", noon), dictation("b", noon - 60), dictation("c", noon - 86_400)],
  recordings: [recording("r", noon - 30), recording("s", noon - 90_000)],
};

test("dictations and recordings stand in one list, by days, the newest first", () => {
  const all = index.parts(world);
  assert.deepEqual(all.map(({ items }) => items.map(({ row }) => row.id)), [["a", "r", "b"], ["c", "s"]]);
  assert.deepEqual(index.orderOf(index.parts({ ...world, scope: "recordings" })), ["r", "s"]);
  assert.deepEqual(index.orderOf(index.parts({ ...world, scope: "dictations" })), ["a", "b", "c"]);
  // A dictation that was tried again stands where its time puts it.
  assert.deepEqual(index.orderOf(index.parts({ history: [...world.history].reverse(), recordings: [] })), ["a", "b", "c"]);
});

test("a search keeps the days and puts what is similar after them, the closest first", () => {
  const found = { exact: [{ id: "c" }, { id: "a" }, { id: "gone" }], related: [{ id: "s" }, { id: "b" }] };
  const all = index.parts({ ...world, found });
  assert.deepEqual(all.map(({ kind, items }) => [kind, items.map(({ row }) => row.id)]), [["day", ["a"]], ["day", ["c"]], ["similar", ["s", "b"]]]);
  assert.deepEqual(index.parts({ ...world, found: { exact: [], related: [] } }), []);
});

test("a row that says the same stays the same row", () => {
  const next = JSON.parse(JSON.stringify(world.history));
  assert.equal(index.keepSame(world.history, next), world.history);
  next[1].text = "Another text";
  const kept = index.keepSame(world.history, next);
  assert.equal(kept[0], world.history[0]);
  assert.notEqual(kept[1], world.history[1]);
  assert.equal(index.keepSame(world.history, world.history.slice(1)).length, 2);
});

test("a long passage begins just before what was looked for", () => {
  const snippet = "At first there was a long talk about nothing, and then the printed contract came.";
  const from = snippet.indexOf("contract");
  const { text, marks } = index.passage({ snippet, matches: [[from, from + 8]] });
  assert.match(text, /^…\S.{0,20}contract came\.$/);
  assert.deepEqual(marks.map(([a, b]) => text.slice(a, b)), ["contract"]);
  assert.deepEqual(index.passage({ snippet: "One\n two", matches: [] }), { text: "One two", marks: [] });
});

test("a setting is found by its name and by the one it had before", () => {
  const words = { "settings.keep": "Keep my dictations", "privacy.keepDictations": "Keep dictations", "history.title": "History", "settings.language": "Sprache für Ramble" };
  const label = (id) => words[id] ?? "";
  assert.deepEqual(matching("history", label, (id) => id !== "everything").map(({ id }) => id), ["keep"]);
  assert.deepEqual(matching("FUR", label).map(({ id }) => id), ["language"]);
  assert.deepEqual(matching("  ", label), []);
  const groups = GROUPS.map(({ id }) => id);
  assert.ok(SETTINGS.every(({ group }) => groups.includes(group)));
  assert.equal(new Set(SETTINGS.map(({ id }) => id)).size, SETTINGS.length);
});
