// The words of a dictation. A click on one opens what can be done with it, and
// so does Enter, once the arrow keys stand on it. While the voice plays, what
// is still to be heard is paler.
//
// They are plain text and not an element for each word, so an hour of them is
// laid out at once, and can be marked and copied like any text. The word under
// the pointer is found from the place, and the pale part is a highlight: both
// change nothing in the text.

import { app } from "./app.js";
import { announce } from "./controls.js";
import { make, show } from "./dom.js";
import { isPlainKey } from "./keys.mjs";
import { heardOf, isLarge, sharesOf, wordFrom, wordNear, wordsOf } from "./said-rules.mjs";

const TO_COME = "said-to-come";
/** More paragraphs than this are laid out only as they come onto the screen. */
const MANY = 40;

/**
 * `choose(at)` hears which word was asked for, `at` counted from the first.
 * Without it the words are only to be read.
 */
export function saidWords(text, { choose = null } = {}) {
  let from = 0;
  /** The paragraphs, each with the place of its first letter in the text. */
  const parts = text.split("\n").map((line) => {
    const part = { from, node: document.createTextNode(line), isEmpty: !line.trim() };
    from += line.length + 1;
    return part;
  });
  const words = wordsOf(text);
  const node = make("div", {
    className: `said${isLarge(text) ? " is-large" : ""}${choose ? " is-open" : ""}${parts.length > MANY ? " is-many" : ""}`, dir: "auto",
    tabIndex: choose ? 0 : undefined, role: choose ? "group" : undefined, "aria-label": choose ? app.say.say("said.words") : undefined, "aria-description": choose ? app.say.say("terms.fixWord") : undefined, dataset: { does: "words" },
  }, parts.map(({ node, isEmpty }) => make("p", { className: isEmpty ? "is-gap" : "" }, node)));

  // ---------- where a word is ----------
  /** The text node that holds the letter `at` of the text, and its place there. */
  const inPage = (at) => {
    const part = parts.findLast(({ from }) => from <= at);
    return [part.node, Math.min(at - part.from, part.node.length)];
  };
  function rangeOf({ start, end }) {
    const range = document.createRange();
    range.setStart(...inPage(start));
    range.setEnd(...inPage(end));
    return range;
  }
  /** Where the word `at` stands, from the corner of all words. One that is broken into two lines stands in the first. */
  function placeOf(at) {
    const box = rangeOf(words[at]).getClientRects()[0];
    const all = node.getBoundingClientRect();
    return box && { left: box.left - all.left, top: box.top - all.top, width: box.width, height: box.height };
  }
  /** The word under the pointer, or -1 beside all of them. Half the space round a word is its own. */
  function under({ clientX: x, clientY: y }) {
    const caret = document.caretPositionFromPoint?.(x, y);
    const range = caret ? null : document.caretRangeFromPoint?.(x, y);
    const [host, offset] = caret ? [caret.offsetNode, caret.offset] : [range?.startContainer, range?.startOffset];
    const part = parts.find((one) => one.node === host);
    if (!part) return -1;
    const near = wordNear(words, part.from + offset);
    const isUnder = (at) => words[at] && [...rangeOf(words[at]).getClientRects()].some((box) => x >= box.left - box.height / 8 && x <= box.right + box.height / 8 && y >= box.top && y <= box.bottom);
    return [near, near + 1, near - 1].find(isUnder) ?? -1;
  }

  // ---------- the marks under words ----------
  const mark = (className) => {
    const one = make("i", { className, hidden: true, "aria-hidden": "true" });
    one.at = -1;
    one.stand = (at) => {
      one.at = at;
      const place = at < 0 ? null : placeOf(at);
      show(one, Boolean(place));
      if (place) Object.assign(one.style, { left: `${place.left}px`, top: `${place.top}px`, width: `${place.width}px`, height: `${place.height}px` });
    };
    return node.appendChild(one);
  };
  const hovered = mark("said-mark");
  const opened = mark("said-mark");
  const cursor = mark("said-mark is-cursor");
  let width = 0;
  const resized = new ResizeObserver(() => {
    if (node.clientWidth === width) return;
    width = node.clientWidth;
    hovered.stand(-1);
    for (const one of [opened, cursor]) one.stand(one.at);
  });

  if (choose) {
    resized.observe(node);
    node.addEventListener("pointermove", (event) => {
      const at = event.pointerType === "touch" || event.buttons ? -1 : under(event);
      if (at !== hovered.at) hovered.stand(at);
    });
    node.addEventListener("pointerleave", () => hovered.stand(-1));
    // The second press of a double click does not take the hand from the field that the first one opened.
    node.addEventListener("mousedown", (event) => event.detail > 1 && event.preventDefault());
    node.addEventListener("click", (event) => {
      // Marking words to copy them is not a wish to change one.
      if (event.detail && !getSelection().isCollapsed) return;
      // A screen reader presses all of them at once.
      const at = event.detail ? under(event) : Math.max(cursor.at, wordFrom(text, words, 0));
      if (at >= 0) choose(at);
    });
    node.addEventListener("keydown", (event) => {
      if (event.target !== node || !isPlainKey(event) || event.shiftKey) return;
      const isMirrored = getComputedStyle(node).direction === "rtl";
      const by = { ArrowRight: isMirrored ? -1 : 1, ArrowLeft: isMirrored ? 1 : -1 }[event.key];
      if (by) stand(cursor.at < 0 ? wordFrom(text, words, 0) : wordFrom(text, words, cursor.at + by, by));
      else if (event.key === "Enter") {
        const at = cursor.at < 0 ? wordFrom(text, words, 0) : cursor.at;
        if (at >= 0) choose(at);
      } else return;
      event.preventDefault();
      event.stopPropagation();
    });
    node.addEventListener("blur", () => cursor.stand(-1));
  }
  function stand(at) {
    if (at < 0) return;
    hovered.stand(-1);
    cursor.stand(at);
    cursor.scrollIntoView({ block: "nearest" });
    announce(app.say.say("said.position", { at: app.say.number(at + 1), length: app.say.number(words.length) }));
  }
  const wordAt = (at) => text.slice(words[at].start, words[at].end);

  // ---------- what was heard ----------
  let shares = null; // reckoned when it is first heard
  let heard = null;
  let pale = null;
  const highlights = CSS.highlights; // older web views have none, and the words stay as they are

  return {
    node,
    words,
    wordAt,
    placeOf,
    /** How much was said before the word `at`, 0 to 1. */
    shareOf: (at) => (shares ??= sharesOf(text, words))[at],
    /** Makes what is said after `part` of the sound paler, or nothing of it. */
    hear(part) {
      if (!highlights || !words.length) return;
      shares ??= part === null ? null : sharesOf(text, words);
      const next = part === null ? null : heardOf(shares, part);
      if (next === heard) return;
      heard = next;
      if (pale) highlights.delete(TO_COME);
      pale = next === null || next >= words.length ? null : new Highlight(rangeOf({ start: words[next].start, end: text.length }));
      if (pale) highlights.set(TO_COME, pale);
    },
    /** The keyboard comes to the word `at`, or to all of them. */
    land(at = -1) {
      node.focus({ preventScroll: true });
      if (at >= 0 && at < words.length) cursor.stand(at);
    },
    /** The word that is being put right keeps a mark; -1 takes it away. */
    open: opened.stand,
    close() {
      resized.disconnect();
      if (pale) highlights.delete(TO_COME);
    },
  };
}
