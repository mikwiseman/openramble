import assert from "node:assert/strict";
import { test } from "node:test";
import { momentOfWord, wordAt } from "../ui/moments.mjs";

test("a word begins after the letters before it", () => {
  // The case of the Mac's own test, and what its formula gives for it.
  const text = "one two three four";
  assert.equal(momentOfWord(text, text.indexOf("two"), 10, 14), 10 + (4 * 3) / 15);
  assert.equal(momentOfWord(text, 0, 10, 14), 10);
  assert.equal(momentOfWord(text, text.length, 10, 14), 10 + (4 * 11) / 15, "behind the last word is the last word");
});

test("punctuation takes no time, and a mark of its own takes a little", () => {
  assert.equal(momentOfWord("“Yes,” no", 7, 0, 5), 3);
  assert.equal(momentOfWord("a — b", 4, 0, 3), 2);
});

test("a stretch with no words or no length has one moment", () => {
  assert.equal(momentOfWord("", 0, 3, 9), 3);
  assert.equal(momentOfWord("word", 2, 3, 3), 3);
});

test("a press finds the word under it, without its marks, and nothing between two words", () => {
  const text = "Hello “Rambel,”\n\nдон’т — סנטרי.";
  const found = (piece, by = 0) => wordAt(text, text.indexOf(piece) + by);
  assert.deepEqual(found("ambel"), { index: 1, word: "Rambel", start: 7, end: 13 });
  assert.deepEqual(found(",”", 2)?.word, "Rambel", "behind its last mark is still its own");
  assert.equal(found("\n", 1), null);
  assert.equal(found("дон")?.word, "дон’т");
  assert.equal(found("—"), null, "a dash is no word");
  // Counted as the app counts it: the dash has a place, although it is no word.
  assert.deepEqual([found("סנטרי").index, found("סנטרי").word], [4, "סנטרי"]);
  assert.equal(wordAt("", 0), null);
});
