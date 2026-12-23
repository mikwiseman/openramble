// What the pages of a recording show, and when: the rules, without a page.
//
//   node --test apps/desktop/tests/recording-rules.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { isOneSided, lastMarks, newest, noteOf, reedsFor, showsWords, soundOf, warnsIn } from "../ui/window/live-rules.mjs";
import {
  canTranscribeAgain, columnFor, isAsRead, linesIn, momentsOf, momentsToCopy, pageHead, roomFor, standOf, tabsOf, together, TOGETHER, turnAt, turnsOf, wordsToCopy,
} from "../ui/window/recording-rules.mjs";

const said = (id, channel, start, end, text = id, isFailed = false) => ({ id, channel, start, end, text, isFailed });
const clock = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
const names = { you: "You", them: "Them" };

test("a conversation is read in the order it was said, and a name stands where the voice changes", () => {
  const turns = turnsOf([said("c", "system", 9, 12), said("a", "microphone", 0, 4), said("b", "microphone", 5, 8), said("empty", "system", 4, 5, "  ")]);
  assert.deepEqual(turns.map(({ id, name, isFirst }) => [id, name, isFirst]), [["a", "you", true], ["b", null, false], ["c", "them", true]]);
});

test("with one voice nobody is named", () => {
  assert.deepEqual(turnsOf([said("a", "system", 0, 4), said("b", "system", 5, 8)]).map(({ name }) => name), [null, null]);
  assert.deepEqual(turnsOf([]), []);
  assert.equal(columnFor([]), 0);
  assert.equal(columnFor(["You", "Them"]), 76 / 16);
  assert.equal(columnFor(["x".repeat(60)]), 140 / 16);
});

test("a stretch that could not be written keeps its place", () => {
  const [turn] = turnsOf([said("a", "microphone", 0, 4, "", true)]);
  assert.equal(turn.isFailed, true);
});

test("what is heard at a moment is the one who began last, and nobody in a pause", () => {
  const turns = turnsOf([said("a", "microphone", 1, 10), said("b", "system", 4, 6), said("c", "microphone", 12, 14)]);
  const at = (time) => turns[turnAt(turns, time)]?.id ?? null;
  assert.deepEqual([0, 1, 5, 7, 11, 12, 14].map(at), [null, "a", "b", "a", null, "c", null]);
  assert.equal(turnAt([], 3), -1);
});

test("an hour of talk is laid out in parts that hold all of it", () => {
  const turns = turnsOf(Array.from({ length: 450 }, (_, at) => said(`${at}`, "microphone", at * 8, at * 8 + 7)));
  const parts = together(turns);
  assert.equal(parts.length, Math.ceil(450 / TOGETHER));
  assert.deepEqual(parts.flat(), turns);
  assert.ok(linesIn([{ text: "x".repeat(200) }], 80) > linesIn([{ text: "x" }], 80));
});

test("a moment has the words that were said then, or close to it", () => {
  const turns = turnsOf([said("a", "microphone", 0, 10), said("b", "system", 8, 12), said("lost", "system", 40, 42, "", true)]);
  const flag = (id, offset_ms, label) => ({ id, offset_ms, label });
  const moments = momentsOf([flag("4", 41_000), flag("2", 9_000, "Lease"), flag("1", 2_000), flag("3", 16_000), flag("5", 25_000)], turns);
  assert.deepEqual(moments.map(({ id, turn }) => [id, turn?.id ?? null]), [["1", "a"], ["2", "b"], ["3", "b"], ["5", null], ["4", null]]);
  assert.equal(momentsToCopy(moments, clock).split("\n")[1], "0:09 Lease b");
  assert.deepEqual(tabsOf(moments), ["said", "moments"]);
  assert.deepEqual(tabsOf([]), []);
});

test("the words are copied with their times and names, and without what could not be written", () => {
  const turns = turnsOf([said("Hello.", "microphone", 4, 5), said("Hi.", "system", 65, 70), said("", "system", 80, 81, "", true)]);
  assert.equal(wordsToCopy(turns, names, clock), "[0:04] You: Hello.\n[1:05] Them: Hi.");
});

test("a time past the first hour has the room it takes", () => {
  assert.ok(roomFor("59:59") * 16 < 46);
  assert.ok(roomFor("1:04:16") * 16 > 54);
});

const row = { transcriptionState: "complete", endReason: "stoppedByUser", duration: 60, utteranceCount: 1, preview: "Hello." };
const read = { gaps: [], systemAudio: { wasRequested: true, everDeliveredAudio: true } };
const one = turnsOf([said("a", "microphone", 0, 4)]);

test("a recording that is whole has nothing more to say", () => {
  assert.deepEqual(standOf(row, read, one), { warnings: [], instead: null });
  assert.equal(canTranscribeAgain(row), false);
});

test("without words the page says why", () => {
  const why = (transcriptionState) => standOf({ ...row, transcriptionState }, read, []).instead;
  assert.equal(why("complete").title, "meetings.noTranscript");
  assert.equal(why("failed").title, "meetings.failed");
  assert.equal(why("partial").detail, "recording.unfinished");
  assert.equal(why("none").title, "recording.none");
  assert.equal(why("waitingForModel").title, "meetings.waitingForModel");
  assert.equal(why("live").detail, "recording.coming");
});

test("words that stop before the sound does say so, and can be written again", () => {
  const partial = { ...row, transcriptionState: "partial" };
  assert.deepEqual(standOf(partial, read, one).warnings, ["recording.unfinished"]);
  assert.deepEqual(["none", "live", "complete", "partial", "failed", "waitingForModel"].filter((transcriptionState) => canTranscribeAgain({ ...row, transcriptionState })), ["none", "partial", "failed"]);
  assert.equal(canTranscribeAgain({ ...partial, duration: 0 }), false);
});

test("an end nobody asked for and a side that never came are said", () => {
  const warned = (more, answer) => standOf({ ...row, ...more }, { ...read, ...answer }, one).warnings;
  assert.deepEqual(warned({ endReason: "crashRecovered" }), ["recording.recovered"]);
  assert.deepEqual(warned({ endReason: "diskFull" }), ["recording.diskFull"]);
  assert.deepEqual(warned({ endReason: "writeFailed" }), ["recording.writeFailed"]);
  assert.deepEqual(warned({ endReason: "applicationQuit" }), ["recording.quit"]);
  const silent = { systemAudio: { wasRequested: true, everDeliveredAudio: false } };
  const deaf = { gaps: [{ channel: "microphone", start: 0, end: 60, reason: "microphoneUnavailable" }] };
  assert.deepEqual(warned({}, silent), ["recording.onlyYou"]);
  assert.deepEqual(warned({}, deaf), ["recording.onlyThem"]);
  assert.deepEqual(warned({}, { ...silent, ...deaf }), ["recording.neither"]);
  assert.deepEqual(warned({}, { gaps: [{ channel: "microphone", start: 20, end: 30, reason: "clockUnavailable" }] }), []);
  assert.deepEqual(warned({}, { systemAudio: { wasRequested: false, everDeliveredAudio: false } }), []);
});

test("the words are read again when they changed, and not for a new name", () => {
  assert.equal(isAsRead(row, { ...row, title: "Plans" }), true);
  assert.equal(isAsRead(row, { ...row, transcriptionState: "live" }), false);
  assert.equal(isAsRead(row, { ...row, utteranceCount: 2 }), false);
});

test("the page that is made of it is called by its name, or by its day", () => {
  const say = { day: () => "Monday, June 1", time: () => "9:02 AM", minutes: (n) => `${n} min` };
  assert.deepEqual(pageHead({ startedAtUnix: 0, duration: 1860, title: "Plans" }, say), { title: "Plans", when: "Monday, June 1, 9:02 AM · 31 min" });
  assert.deepEqual(pageHead({ startedAtUnix: 0, duration: 1860, title: null }, say), { title: "Monday, June 1", when: "9:02 AM · 31 min" });
});

test("the sentence that came last stands out of those before it", () => {
  assert.deepEqual(newest(""), { quiet: "", fresh: "" });
  assert.deepEqual(newest("So, the first"), { quiet: "", fresh: "So, the first" });
  assert.deepEqual(newest("One. Two! And three."), { quiet: "One. Two! ", fresh: "And three." });
  assert.deepEqual(newest("He said “no.” Then what"), { quiet: "He said “no.” ", fresh: "Then what" });
  assert.deepEqual(newest("At 9.30 we meet"), { quiet: "", fresh: "At 9.30 we meet" });
  const long = "A sentence of six short words. ".repeat(20_000);
  const began = performance.now();
  assert.equal(newest(long).fresh, "A sentence of six short words.");
  assert.ok(performance.now() - began < 20);
});

test("only a sound that arrives is named", () => {
  assert.equal(soundOf({ kind: "voice", hearsComputer: null }), "microphone");
  assert.equal(soundOf({ kind: "both", hearsComputer: true }), "both");
  assert.equal(soundOf({ kind: "both", hearsComputer: null }), "both");
  assert.equal(soundOf({ kind: "both", hearsComputer: false }), "microphone");
  assert.equal(isOneSided({ kind: "both", hearsComputer: false }), true);
  assert.equal(isOneSided({ kind: "voice", hearsComputer: null }), false);
});

test("words are promised only where they come while it runs", () => {
  const voice = { kind: "voice" };
  assert.equal(showsWords(voice, { isCovered: false, isOnlyMe: false }), true);
  assert.equal(showsWords(voice, { isCovered: true, isOnlyMe: false }), false);
  assert.equal(showsWords(voice, { isCovered: false, isOnlyMe: true }), false);
  assert.equal(showsWords({ kind: "both" }, { isCovered: false, isOnlyMe: false }), false);
});

test("a recording that ends by itself says so a minute before", () => {
  assert.equal(warnsIn({ kind: "voice" }, 0, 600), 540);
  assert.equal(warnsIn({ kind: "voice" }, 580, 600), 0);
  assert.equal(warnsIn({ kind: "both" }, 580, 600), null);
});

test("a recording that ended says the one thing that matters most", () => {
  const none = { unkept: null, voiceLocked: false, keptApart: false, nothingToInsert: false, nothingRecognized: false, truncated: false };
  assert.equal(noteOf(none), null);
  assert.equal(noteOf({ ...none, truncated: true }), "take.truncated");
  assert.equal(noteOf({ ...none, truncated: true, keptApart: true }), "history.keptApart");
  assert.equal(noteOf({ ...none, truncated: true, voiceLocked: true }), "take.voiceLocked");
  assert.equal(noteOf({ ...none, truncated: true, nothingRecognized: true }), "history.wordless");
  assert.equal(noteOf({ ...none, truncated: true, nothingToInsert: true }), "take.nothingToInsert");
});

test("the last marks are shown, and the reeds stay while a microphone opens", () => {
  assert.deepEqual(lastMarks([1, 2, 3], 2), { marks: [2, 3], isMore: true });
  assert.deepEqual(lastMarks([1], 2), { marks: [1], isMore: false });
  assert.deepEqual(["starting", "live", "paused", "saving", "idle"].map(reedsFor), [null, "listening", "paused", "writing", null]);
});
