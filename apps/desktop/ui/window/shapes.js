// The same dictation another way: as a list, as tasks, as an email. The
// dictation keeps its own words, and what was made of them stays for as long as
// the window lives.

import { app, attempt, tell } from "./app.js";
import { morePill, textTabs } from "./controls.js";
import { make, own } from "./dom.js";
import { shapedLines } from "../shape.mjs";
import { AS_SAID, SHAPES, shapesLeft, tabsOver } from "./said-rules.mjs";

/** By the id of the dictation: `{ shape, text, of }`, `of` being the words it was made of. */
const made = new Map();
/** The one that is being made: `{ id, shape }`. */
let making = null;

/** What `row` is shown as, or null as it was said. Words that were changed since have to be turned again. */
export const shapeOf = (row) => (made.get(row.id)?.of === row.text ? made.get(row.id) : null);
/** The words of `row` as its page shows them, which is what Copy copies. */
export const shownText = (row) => shapeOf(row)?.text ?? row.text;

export async function shape(row, name) {
  if (making) return;
  if (name === AS_SAID) made.delete(row.id);
  else {
    making = { id: row.id, shape: name };
    tell("shapes");
    await attempt("shape_ramble", { text: row.text, recipe: name }, (text) => {
      for (const id of made.keys()) if (!app.history.some((one) => one.id === id)) made.delete(id);
      made.set(row.id, { shape: name, text, of: row.text });
    });
    making = null;
  }
  tell("shapes");
}

/** What the tabs over `row` show: the one that was clicked, until its words are here. */
export const wantedOf = (row) => (making?.id === row.id ? making.shape : (shapeOf(row)?.shape ?? null));

const itemsFor = (row, names) => names.map((name) => ({ label: app.say.label(SHAPES[name]), does: `shape-${name}`, act: () => shape(row, name) }));
/** The ways to read a short dictation, for its menu. */
export const shapeItems = (row) => itemsFor(row, Object.keys(SHAPES));

/** The tabs over a dictation, or nothing over a short one. */
export function shapeTabs(row) {
  const { say } = app;
  const wanted = wantedOf(row);
  const tabs = tabsOver(row.text, wanted);
  if (!tabs.length) return null;
  const left = shapesLeft(wanted);
  return textTabs({
    name: say.say("said.ways"), does: "shape", choice: wanted ?? AS_SAID, choose: (name) => shape(row, name),
    options: tabs.map((id) => ({ id, label: say.label(id === AS_SAID ? "said.asSaid" : SHAPES[id]) })),
  }, left.length > 0 && morePill({ items: () => itemsFor(row, left), kind: "quiet", does: "more-shapes", title: say.label("shape.title") }));
}

/** A shaped text on the page: a box for a task, a dot for a point, a heavier line for a title. */
export function shapedWords(text) {
  const node = make("div", { className: "said shaped", dir: "auto", dataset: { does: "words" } });
  for (const { kind, words } of shapedLines(text)) {
    const isItem = kind === "task" || kind === "point";
    const last = node.lastElementChild;
    if (!isItem) node.append(make(kind === "title" ? "h2" : "p", {}, words));
    else {
      const list = last?.className === `is-${kind}` ? last : node.appendChild(make("ul", { className: `is-${kind}`, role: "list" }));
      list.append(make("li", {}, own(words, "span")));
    }
  }
  return node;
}
