// What the page of a recording shows, and when: who says what, what is said at
// a moment, and what went wrong with it. Plain values and no page, as in
// SaidRules.swift and RecordingsPlaceholder.swift on the Mac.

// ---------- a conversation ----------

/**
 * The stretches of speech in the order they were said. `name` is "you" or
 * "them" where the voice changes, and null where it goes on. With one voice
 * there is nobody to tell apart, so nobody is named.
 */
export function turnsOf(utterances) {
  const said = utterances.filter(({ text, isFailed }) => isFailed || text?.trim()).sort((one, two) => one.start - two.start);
  const hasTwo = said.some(({ channel }) => channel !== said[0].channel);
  return said.map(({ id, channel, start, end, text, isFailed }, at) => {
    const who = channel === "system" ? "them" : "you";
    const isFirst = at === 0 || said[at - 1].channel !== channel;
    return { id, start, end, text: (text ?? "").trim(), isFailed: Boolean(isFailed), who, name: isFirst && hasTwo ? who : null, isFirst };
  });
}

/** What is being said at `time`: where two speak at once, who began last. -1 where nobody speaks. */
export function turnAt(turns, time) {
  let low = 0;
  for (let high = turns.length; low < high;) {
    const middle = (low + high) >> 1;
    if (turns[middle].start <= time) low = middle + 1;
    else high = middle;
  }
  for (let at = low - 1; at >= Math.max(0, low - 8); at -= 1) if (time < turns[at].end) return at;
  return -1;
}

/** The column for the names beside the words, in rem: wider for a longer name, and none where nobody is named. */
export function columnFor(names) {
  const letters = Math.max(0, ...names.map((name) => [...name].length));
  return letters ? Math.min(140, Math.max(76, letters * 8 + 4)) / 16 : 0;
}

/** The room a time takes in the margin, in rem. Past the first hour it is longer than the margin is wide. */
export const roomFor = (time) => [...time].reduce((sum, letter) => sum + (letter === ":" ? 0.21 : 0.505), 0.5);

/** Turns are laid out by so many at once, and only those that are near the window. */
export const TOGETHER = 24;
export function together(turns) {
  const groups = [];
  for (let at = 0; at < turns.length; at += TOGETHER) groups.push(turns.slice(at, at + TOGETHER));
  return groups;
}
/** How many lines these turns take where one holds `letters`: so far, nobody has laid them out. */
export const linesIn = (turns, letters) => turns.reduce((sum, { text }) => sum + Math.max(1, Math.ceil(text.length / letters)) + 0.4, 0);

/** How the words are copied: a line for each turn, with its time and who said it. */
export const wordsToCopy = (turns, names, clock) =>
  turns.filter(({ text }) => text).map(({ start, who, text }) => `[${clock(start)}] ${names[who]}: ${text}`).join("\n");

// ---------- the moments that were marked ----------

/** A moment belongs to what is said then, or to what was said no further from it than this. */
const NEAR = 5; // seconds

/** The marked moments, each with what was said there: `{ id, at, label, turn }`, and `turn` null where nobody spoke. */
export function momentsOf(flags, turns) {
  return flags
    .map(({ id, offset_ms: ms, label }) => ({ id, at: ms / 1000, label: label || null }))
    .sort((one, two) => one.at - two.at)
    .map((moment) => ({ ...moment, turn: near(turns, moment.at) }));
}
function near(turns, time) {
  // Where two speak at once it is who began last.
  let found = turns.findLast(({ start, end }) => start <= time && time <= end) ?? null;
  let nearest = Infinity;
  for (const turn of found ? [] : turns) {
    const away = time < turn.start ? turn.start - time : time - turn.end;
    if (away <= NEAR && away < nearest) [found, nearest] = [turn, away];
  }
  return found?.isFailed ? null : found;
}
export const momentsToCopy = (moments, clock) => moments.map(({ at, label, turn }) => [clock(at), label, turn?.text].filter(Boolean).join(" ")).join("\n");

/** One way to read it needs no tab. */
export const tabsOf = (moments) => (moments.length ? ["said", "moments"] : []);

// ---------- how it stands ----------

/** What helps: its words are written once more. Not while they are being written, and not when they are all there. */
export const canTranscribeAgain = (row) => row.duration > 0 && ["none", "partial", "failed"].includes(row.transcriptionState);

const ENDED = { diskFull: "recording.diskFull", writeFailed: "recording.writeFailed", applicationQuit: "recording.quit", crashRecovered: "recording.recovered" };

/** Whether nothing at all came from one side: its gap goes from the start to the end. */
const isLost = (gaps, channel, duration) => gaps.some((gap) => gap.channel === channel && gap.start <= 0.5 && gap.end >= duration - 0.5);

/** The sentence for a side that never came, or null. */
function lostSide({ duration }, { gaps = [], systemAudio }) {
  if (!(duration > 0)) return null;
  const isYouLost = isLost(gaps, "microphone", duration);
  const areTheyLost = Boolean(systemAudio?.wasRequested) && !systemAudio.everDeliveredAudio;
  if (isYouLost && areTheyLost) return "recording.neither";
  if (isYouLost) return "recording.onlyThem";
  return areTheyLost ? "recording.onlyYou" : null;
}

/**
 * What stands on the page beside the words, as ids of sentences:
 *
 *   warnings    a sound that was lost, an end nobody asked for, words that stop
 *               before the sound does. They stay on the page
 *   instead     in place of the words, `{ title, detail }`: why there are none
 *
 * `read` is what get_meeting_transcript gave.
 */
export function standOf(row, read, turns) {
  const { transcriptionState: state } = row;
  const isUnfinished = state === "partial" || state === "failed";
  const warnings = [ENDED[row.endReason] ?? lostSide(row, read)];
  if (turns.length && isUnfinished) warnings.push("recording.unfinished");
  const why = {
    live: { title: null, detail: "recording.coming" }, // the line over it says that they are being written
    waitingForModel: { title: "meetings.waitingForModel", detail: "recording.waitsForModel" },
    partial: { title: "meetings.failed", detail: "recording.unfinished" },
    failed: { title: "meetings.failed", detail: "recording.unfinished" },
    none: { title: "recording.none", detail: "recording.noneWhy" },
  }[state] ?? { title: "meetings.noTranscript", detail: null };
  return { warnings: warnings.filter(Boolean), instead: turns.length ? null : why };
}

/** What a row has to say anew before its words are read again. Its name is not among them. */
export const isAsRead = (one, two) => ["transcriptionState", "utteranceCount", "duration", "endReason", "preview"].every((name) => one[name] === two[name]);

/** What stands at the head of the page that is made of it: its name, or its day, and when it was. */
export function pageHead(row, say) {
  const day = say.day(new Date(row.startedAtUnix * 1000), "long");
  const rest = [say.time(row.startedAtUnix), say.minutes(row.duration / 60)].join(" · ");
  return { title: row.title || day, when: row.title ? `${day}, ${rest}` : rest };
}
