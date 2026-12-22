// When a word of a recording was said. A recording knows when each stretch of
// speech began and ended, and not every word, so a word's moment is reckoned by
// its share of the letters. `WordAudioSlice.estimateWordRange` on the Mac
// reckons the same way.

const letters = (word) => Math.max(1, [...word.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "")].length);

/** The second at which the word around `offset` in `text` begins, said between `start` and `end`. */
export function momentOfWord(text, offset, start, end) {
  const words = [...text.matchAll(/\S+/gu)];
  const all = words.reduce((sum, word) => sum + letters(word[0]), 0);
  const before = words
    .filter((word) => word.index + word[0].length <= offset)
    .reduce((sum, word) => sum + letters(word[0]), 0);
  const first = Math.max(0, start);
  if (!all || end <= first) return first;
  // A press behind the last word means the last word.
  const share = before === all ? before - letters(words.at(-1)[0]) : before;
  return first + (end - first) * (share / all);
}
