// The rules of the dictionary's page, as in DictionaryList.swift on the Mac.
// Plain values and no page. An entry is `{ spoken, written }`: what is said, and
// what Ramble writes for it. The app keeps them in the order they were taught.

import { plain } from "./settings-list.mjs";

/** The app takes two phrases that differ only in capitals for one. */
export const keyOf = (phrase) => phrase.trim().toLowerCase();

/** The start of a text, for a sentence that names it. */
export function glimpse(text, length = 48) {
  const line = text.trim().split(/\s+/).join(" ");
  const all = [...line];
  return all.length <= length ? line : `${all.slice(0, length).join("").trim()}…`;
}

// ---------- the line that adds a word ----------

/** A word can be listened for. A whole sentence needs something to be said for it. */
const LONGEST_WORD = 60;

/** What is added: a word that has only a spelling is said as it is written. */
export const entryOf = ({ said, written }) => ({ spoken: said.trim() || written.trim(), written: written.trim() });

/** What the dictionary writes for a phrase now, by its key. */
export const writtenNow = (terms) => new Map(terms.map(({ spoken, written }) => [keyOf(spoken), written]));

/**
 * What is to be said about the two fields:
 *
 *   empty, needsWritten, needsSaid   something is missing
 *   isThere                          the dictionary has exactly this
 *   changes                          what is said writes something else now, `from`
 *   listens                          only a spelling: Ramble listens for the word
 *   ready
 */
export function advice(draft, now) {
  const { spoken, written } = entryOf(draft);
  const isSaid = draft.said.trim() !== "";
  if (!written) return { kind: isSaid ? "needsWritten" : "empty" };
  if (!isSaid && written.length > LONGEST_WORD) return { kind: "needsSaid" };
  const from = now.get(keyOf(spoken));
  if (from !== undefined) return from === written ? { kind: "isThere" } : { kind: "changes", from };
  return { kind: isSaid ? "ready" : "listens" };
}
export const canAdd = ({ kind }) => ["listens", "changes", "ready"].includes(kind);

/** The sentence beside the fields, or nothing. What is missing is said only once Add was pressed. */
export function hint({ kind, from }, isAsked) {
  switch (kind) {
    case "empty":
      return isAsked ? { id: "terms.fillBoth" } : null;
    case "needsWritten":
      return isAsked ? { id: "terms.fillWritten" } : null;
    case "needsSaid":
      return isAsked ? { id: "terms.fillSaid" } : null;
    case "listens":
      return { id: "terms.listens" };
    case "isThere":
      return { id: "terms.isThere" };
    case "changes":
      return { id: "terms.changes", with: { word: glimpse(from) } };
    default:
      return null;
  }
}

// ---------- the list ----------

/** A list that is seen at a glance needs no search. */
export const SEARCHED_ABOVE = 20;

/**
 * The dictionary as it is shown: each word once with all that is said for it,
 * the newest first. A row is `{ id, written, entries, said, parts }`: `said` is
 * what is said for it in the order it was taught, and `parts` are the entries
 * that can be taken away one by one, where there are several.
 *
 * `fresh` are the rows added on this visit, the last one first: a word that was
 * there already stands at the top too when it was just changed. `returned` are
 * rows that came back after they were removed, `{ id, place }`: each stands
 * where it stood.
 */
export function rowsOf(terms, { fresh = [], returned = [] } = {}) {
  const groups = new Map();
  for (const entry of [...terms].reverse()) {
    const group = groups.get(entry.written);
    if (group) group.unshift(entry);
    else groups.set(entry.written, [entry]);
  }
  let rows = [...groups].map(([written, entries]) => {
    const variants = entries.filter(({ spoken }) => keyOf(spoken) !== keyOf(written));
    return {
      id: written,
      written,
      entries,
      said: variants.length ? variants.map(({ spoken }) => spoken) : [written],
      parts: entries.length > 1 ? variants : [],
    };
  });
  const first = fresh.map((id) => rows.find((row) => row.id === id)).filter(Boolean);
  if (first.length) rows = [...first, ...rows.filter((row) => !first.includes(row))];
  for (const { id, place } of returned) {
    const at = rows.findIndex((row) => row.id === id);
    if (at < 0 || fresh.includes(id)) continue;
    const [row] = rows.splice(at, 1);
    rows.splice(Math.min(place, rows.length), 0, row);
  }
  return rows;
}

/** All letters of a row as they are looked for. Worked out once: a search asks again with every key. */
const letters = new WeakMap();
function lettersOf(row) {
  if (!letters.has(row)) letters.set(row, plain(`${row.written}\n${row.said.join("\n")}`));
  return letters.get(row);
}

/** The rows that hold `query`, in what is said or in what is written. A short list has no search, so nothing is left out of it. */
export function matching(rows, query) {
  const wanted = plain(query.trim());
  if (!wanted || rows.length <= SEARCHED_ABOVE) return rows;
  return rows.filter((row) => lettersOf(row).includes(wanted));
}

/** What of a removal comes back: what was taught again meanwhile stays as it is now. */
export const missing = (entries, terms) => {
  const now = writtenNow(terms);
  return entries.filter(({ spoken }) => !now.has(keyOf(spoken)));
};
