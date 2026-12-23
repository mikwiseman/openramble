import assert from "node:assert/strict";
import { test } from "node:test";
import { momentOfWord } from "../ui/moments.mjs";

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
