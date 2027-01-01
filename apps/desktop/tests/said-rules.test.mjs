// What the page of a dictation shows and when, and where a voice is in its line.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { words as wordsFor } from "../ui/l10n.mjs";
import { momentOfWord } from "../ui/moments.mjs";
import {
  AS_SAID, FOOT, SHAPES, bare, canContinue, canCopy, heardOf, heardPart, isLarge, isLong, lengthSaid, lineOver, measureLine, partUnder, picturesOf, placeOfKey,
  shapesLeft, sharesOf, stateOf, stillChosen, tabsOver, whenSaid, wordFrom, wordNear, wordsOf,
} from "../ui/window/said-rules.mjs";

const read = (name) => JSON.parse(readFileSync(new URL(`../src-tauri/l10n/${name}`, import.meta.url), "utf8"));
const say = wordsFor({ strings: read("en.json"), language: "en", locale: "en-US", direction: "ltr", languages: [] });
const row = (more) => ({ id: "a", at: 0, text: "Call Maya.", seconds: 3, continueUntil: 0, voiceLockSuppressed: false, ...more });
/** The space that some versions of Intl put before AM is a narrow one. */
const plain = (text) => text.replace(/\s/gu, " ");

test("a locked blank take has no words to uncover and waits for an explicit transcription", () => {
  const held = row({ text: "", voiceLockSuppressed: true });
  assert.equal(stateOf(held), "locked");
  assert.equal(stateOf(held, { isUncovered: true }), "locked");
  assert.equal(stateOf(held, { isTryingAgain: true }), "writing");
  assert.equal(canCopy(held), false);
  assert.equal(canContinue(held, 0), false);
  assert.equal(say.label("history.transcribeAnyway"), "Transcribe anyway");
});

test("the line over a dictation says when and how long, as the Mac does", () => {
  const now = new Date(2026, 11, 23, 15, 0);
  const at = (...when) => new Date(2026, ...when) / 1000;
  assert.equal(plain(whenSaid(say, at(11, 23, 7, 14), now)), "Today, 7:14 AM");
  assert.equal(plain(whenSaid(say, at(11, 22, 21, 2), now)), "Yesterday, 9:02 PM");
  assert.equal(plain(whenSaid(say, at(11, 21, 21, 2), now)), "Dec 21, 2026, 9:02 PM");
  assert.deepEqual([0, 31, 59.9, 60, 1860, 3600, 3900].map((one) => lengthSaid(say, one)), ["0 s", "31 s", "59 s", "1 min", "31 min", "1 h", "1 h 5 min"]);
  assert.equal(plain(lineOver(say, row({ at: at(11, 23, 7, 14), seconds: 3.4 }), now)), "Today, 7:14 AM · 3 s");
  // One without a sound, and one that was no more than a click.
  for (const seconds of [null, 0.4]) assert.equal(plain(lineOver(say, row({ at: at(11, 23, 7, 14), seconds }), now)), "Today, 7:14 AM");
});

test("only a long dictation has tabs, and one that has a shape keeps them", () => {
  const long = Array(26).fill("word").join(" ");
  assert.equal(isLong(Array(25).fill("word").join("\n")), false);
  assert.equal(isLong(long), true);
  assert.deepEqual(tabsOver("Call Maya."), []);
  assert.deepEqual(tabsOver(long), [AS_SAID, "bullets", "action_items", "email"]);
  assert.deepEqual(shapesLeft(), ["spec", "post"]);
  assert.deepEqual(tabsOver("Call Maya.", "post"), [AS_SAID, "bullets", "action_items", "email", "post"]);
  assert.deepEqual(shapesLeft("post"), ["spec"]);
  assert.equal(isLarge("a".repeat(140)) && !isLarge("a".repeat(141)), true);
});

test("the shapes are those that the app knows", () => {
  const rust = readFileSync(new URL("../../../core/ramble-text/src/shape.rs", import.meta.url), "utf8");
  const names = [...rust.matchAll(/Recipe::\w+ => "([a-z_]+)"/g)].map(([, name]) => name);
  assert.deepEqual(Object.keys(SHAPES).sort(), names.sort());
});

test("what stands where the words are", () => {
  assert.equal(stateOf(row()), "words");
  assert.equal(stateOf(row(), { shape: {} }), "shaped");
  assert.equal(stateOf(row({ text: " " })), "wordless");
  assert.equal(stateOf(row({ text: "" }), { isTryingAgain: true }), "writing");
  // It has its words before the answer comes back.
  assert.equal(stateOf(row(), { isTryingAgain: true }), "words");
  assert.equal(stateOf(row({ voiceLockSuppressed: true }), { shape: {} }), "anotherVoice");
  assert.equal(stateOf(row({ voiceLockSuppressed: true }), { isUncovered: true }), "theirWords");
});

test("a dictation can be continued until its time is over", () => {
  assert.equal(canContinue(row({ continueUntil: 100 }), 99), true);
  assert.equal(canContinue(row({ continueUntil: 100 }), 100), false);
  assert.equal(canContinue(row({ continueUntil: 100, text: "" }), 99), false);
  assert.equal(canContinue(row({ continueUntil: 100, voiceLockSuppressed: true }), 99), false);
});

test("of several only what is still there counts", () => {
  const there = { a: row(), b: row({ id: "b", text: "" }), c: { id: "c", startedAtUnix: 1, duration: 3 } };
  const rowOf = (id) => there[id] ?? null;
  assert.deepEqual(stillChosen(["a", "gone", "c"], rowOf), ["a", "c"]);
  assert.deepEqual(stillChosen(["a", "b", "c"], rowOf, ["c", "b"]), ["b", "c"]);
  assert.deepEqual(Object.values(there).map(canCopy), [true, false, false]);
  assert.equal(canCopy(row({ voiceLockSuppressed: true })), false);
});

test("a word is found from its letter, and the arrows skip what is none", () => {
  const text = "Then — «Madrid»,\n\nand 9:30.";
  const words = wordsOf(text);
  assert.deepEqual(words.map(({ start, end }) => text.slice(start, end)), ["Then", "—", "«Madrid»,", "and", "9:30."]);
  assert.equal(wordNear(words, 0), 0);
  assert.equal(wordNear(words, 4), 0);
  assert.equal(wordNear(words, 9), 2);
  assert.equal(wordNear(wordsOf("  a"), 0), -1);
  assert.equal(wordFrom(text, words, 1), 2);
  assert.equal(wordFrom(text, words, 1, -1), 0);
  assert.equal(wordFrom(text, words, 5), -1);
  assert.equal(wordFrom("…", wordsOf("…"), 0), -1);
  assert.deepEqual(["«Madrid»,", "9:30.", "don’t"].map(bare), ["Madrid", "9:30", "don’t"]);
});

test("a word was said where its share of the letters is", () => {
  const text = "Поезд уходит в шесть. Встретимся у третьего вагона.";
  const words = wordsOf(text);
  const shares = sharesOf(text, words);
  words.forEach(({ start }, at) => assert.ok(Math.abs(shares[at] - momentOfWord(text, start, 0, 1)) < 1e-9));
  assert.equal(heardOf(shares, 0), 1);
  assert.equal(heardOf(shares, shares[3] - 0.001), 3);
  assert.equal(heardOf(shares, shares[3]), 4);
  assert.equal(heardOf(shares, 1), words.length);
});

test("a short voice is a short line, and a recording goes across the page", () => {
  const short = measureLine(28, 700);
  assert.equal(short.width, 28 * FOOT.widest);
  assert.equal(measureLine(100, 700).width, 700);
  // In a narrow room there are fewer reeds, never closer than can be told apart.
  assert.equal(measureLine(100, 300).count, 60);
  assert.equal(measureLine(160, 800, { isAcross: true }).width, 800);
  assert.equal(measureLine(40, 800, { isAcross: true }).width, 40 * FOOT.widestAcross);
  assert.equal(measureLine(100, 0).count, 12);
});

test("at rest the line is whole", () => {
  assert.equal(heardPart(null, 10, false), null);
  assert.equal(heardPart(0, 10, false), null);
  assert.equal(heardPart(0, 10, true), 0);
  assert.equal(heardPart(5, 10, false), 0.5);
  assert.equal(heardPart(9.97, 10, false), null);
  assert.equal(heardPart(11, 10, true), 1);
  assert.equal(heardPart(5, 0, true), null);
});

test("an hour that plays needs few pictures", () => {
  assert.equal(picturesOf(150, 3600), 4);
  assert.equal(picturesOf(28, 3), 30);
  assert.equal(picturesOf(100, 100), 12);
});

test("a hand and the keys go to a place in the sound, right to left too", () => {
  const box = { left: 100, width: 200 };
  assert.equal(partUnder(150, box, false), 0.25);
  assert.equal(partUnder(150, box, true), 0.75);
  assert.equal(partUnder(0, box, false), 0);
  assert.equal(partUnder(900, box, false), 1);
  const go = (key, isMirrored = false) => placeOfKey(key, 20, 60, isMirrored);
  assert.deepEqual(["ArrowRight", "ArrowLeft", "ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", "a"].map((key) => go(key)), [25, 15, 25, 15, 50, 0, 0, 60, null]);
  assert.deepEqual([go("ArrowRight", true), go("ArrowLeft", true)], [15, 25]);
});
