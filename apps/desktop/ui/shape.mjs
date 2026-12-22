// A shaped dictation is copied as Markdown, so its lists arrive as lists in a
// note or an issue. On screen the same marks are drawn: a box for a task, a
// dot for a point, a larger line for a title.

const MARKS = [
  ["- [ ] ", "task"],
  ["- ", "point"],
  ["# ", "title"],
];

/** The lines of a shaped text, each with what it is and its words without the mark. */
export const shapedLines = (text) =>
  text
    .split("\n")
    .filter((line) => line.trim())
    .map((line) => {
      const [mark, kind] = MARKS.find(([start]) => line.startsWith(start)) ?? ["", "text"];
      return { kind, words: line.slice(mark.length) };
    });
