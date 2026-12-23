// What the list at the left shows. It is worked out once and kept until
// something it is made of changes. Plain values and no page, as in
// ListIndex.swift on the Mac.

export const isRecording = (row) => "startedAtUnix" in row;
/** When a dictation or a recording began, in seconds since 1970. */
export const begun = (row) => row.startedAtUnix ?? row.at;
/** How long it is in seconds, or nothing where no sound of it is kept. */
export const lengthOf = (row) => (isRecording(row) ? row.duration : row.seconds) ?? null;
/** A dictation that arrived a moment ago, while somebody could see the list: `since` and `now` are in seconds since 1970. */
export const isJustMade = (row, { since, now }) => !isRecording(row) && begun(row) >= since && now - begun(row) < 4;
/** A dictation that came to no words. Its sound is kept, so it can be tried again. */
export const isWordless = (row) => !isRecording(row) && !row.text.trim();

export const SCOPES = ["all", "dictations", "recordings"];

const isInOrder = (rows) => rows.every((row, at) => at === 0 || begun(rows[at - 1]) >= begun(row));
/** The app keeps them in this order already, so mostly nothing is sorted. */
const newestFirst = (rows) => (isInOrder(rows) ? rows : [...rows].sort((one, two) => begun(two) - begun(one)));

function merged(said, recorded) {
  const all = [];
  let next = 0;
  for (const row of said) {
    while (next < recorded.length && begun(recorded[next]) > begun(row)) all.push(recorded[next++]);
    all.push(row);
  }
  return [...all, ...recorded.slice(next)];
}

/** The rows of `next`, each of which that says what it said before is the one from before. */
export function keepSame(before, next) {
  const known = new Map(before.map((row) => [row.id, row]));
  const says = (one, two) => one === two || JSON.stringify(one) === JSON.stringify(two);
  const rows = next.map((row) => {
    const old = known.get(row.id);
    return old && Object.keys(row).every((key) => says(old[key], row[key])) ? old : row;
  });
  return rows.length === before.length && rows.every((row, at) => row === before[at]) ? before : rows;
}

/**
 * The parts of the list: its days, the newest first, and then what is similar
 * to a search, the closest first: `{ kind, day, items: [{ row, hit }] }`.
 * `found` is the answer to a search, `{ exact, related }`, or null to show all.
 */
export function parts({ history, recordings, scope = "all", found = null }) {
  const said = newestFirst(scope === "recordings" ? [] : history);
  const recorded = newestFirst(scope === "dictations" ? [] : recordings);
  let rows = merged(said, recorded).map((row) => ({ row, hit: null }));
  let similar = [];
  if (found) {
    const exact = new Map(found.exact.map((hit) => [hit.id, hit]));
    const all = new Map(rows.map(({ row }) => [row.id, row]));
    rows = rows.filter(({ row }) => exact.has(row.id)).map(({ row }) => ({ row, hit: exact.get(row.id) }));
    similar = found.related.filter((hit) => all.has(hit.id)).map((hit) => ({ row: all.get(hit.id), hit }));
  }
  const days = [];
  let from = Infinity; // when the day of the last part began: the calendar is asked once for a day
  for (const item of rows) {
    const at = begun(item.row);
    if (at < from || !days.length) {
      from = new Date(at * 1000).setHours(0, 0, 0, 0) / 1000;
      days.push({ kind: "day", day: from, items: [] });
    }
    days.at(-1).items.push(item);
  }
  return similar.length ? [...days, { kind: "similar", day: null, items: similar }] : days;
}

/** The start of what was said, in one line: an hour of words is not laid out to show five of them. */
export const lineOf = (text) => text.slice(0, 200).split(/\s*\n\s*/).join(" ").trim();

/** How much of a row a covered line takes, in percent: longer words, a longer bar. */
export const coveredShare = (text) => Math.round(Math.min(92, 45 + Math.min(90, Math.max(12, text.length)) / 1.8));

/**
 * A search that holds `most` letters shows its first match: the words before it
 * are cut where they would push it out of the row.
 */
export function passage({ snippet, matches }, before = 18) {
  if (!matches.length) return { text: lineOf(snippet), marks: [] };
  const [first] = matches[0];
  let from = 0;
  if (first > before) {
    const space = snippet.indexOf(" ", first - before);
    from = space >= 0 && space < first ? space + 1 : first;
  }
  const lead = from ? "…" : "";
  const text = lead + snippet.slice(from, from + 200).replace(/\s/g, " ");
  const shift = lead.length - from;
  return { text, marks: matches.map(([a, b]) => [a + shift, b + shift]).filter(([a, b]) => a >= 0 && b <= text.length) };
}
