// One word of a dictation is put right where it stands: how to write it, and
// whether it is always written so. The phones and the Mac ask the same.

import { wordAt } from "./moments.mjs";
import { letterAt } from "./player.js";

const made = (name, className, inside = []) => {
  const element = document.createElement(name);
  element.className = className;
  element.append(...inside);
  return element;
};

/**
 * The line under a dictation in which `heard` is put right. `save` hears how it
 * is written and whether always, `close` that nothing changes, and `step` the
 * way to the word before or after, for someone who has no pointer.
 */
export function wordFix({ heard, say, isOrdinary, save, close, step }) {
  const field = made("input", "field");
  field.dataset.does = "fix";
  field.dir = "auto";
  field.value = heard;
  field.setAttribute("aria-label", say.say("terms.written"));
  const always = made("input", "tog");
  always.type = "checkbox";
  const done = made("button", "btn content", [say.label("wizard.done")]);
  done.type = "button";
  const cancel = made("button", "btn quiet", [say.label("cancel")]);
  cancel.type = "button";
  const node = made("div", "word-fix", [
    field,
    made("label", "", [made("span", "", [say.label("terms.always")]), always]),
    made("span", "word-fix-acts", [done, cancel]),
  ]);

  // Only a word nobody says otherwise starts out as a rule, and only until the
  // person decides. `WordFix.teachesByDefault` on the Mac.
  let teaches = false;
  let isDecided = false;
  const written = () => field.value.trim();
  function paint() {
    done.disabled = !written() || written() === heard;
    if (!isDecided) always.checked = teaches && !done.disabled;
  }
  isOrdinary(heard).then((ordinary) => {
    teaches = !ordinary;
    paint();
  }, () => {});
  paint();

  async function finish() {
    if (done.disabled) return;
    done.disabled = true; // once, however often it is pressed
    await save(written(), always.checked);
    paint();
  }
  field.addEventListener("input", paint);
  always.addEventListener("change", () => (isDecided = true));
  done.addEventListener("click", finish);
  cancel.addEventListener("click", close);
  node.addEventListener("keydown", (event) => {
    const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (event.key === "Escape") close();
    else if (event.target !== field) return;
    else if (event.key === "Enter") finish();
    else if (by && written() === heard) step(by);
    else return;
    event.preventDefault();
    event.stopPropagation();
  });
  return { node, field };
}

/** The word of `text` under a press, if it fell on one and not beside it. */
export function pressedWord(text, event) {
  const letter = letterAt(text, event);
  const found = letter === null ? null : wordAt(text.textContent, letter);
  if (!found) return null;
  const range = document.createRange();
  const nodes = document.createTreeWalker(text, NodeFilter.SHOW_TEXT);
  for (let from = 0; nodes.nextNode(); from += nodes.currentNode.length) {
    const { currentNode: node } = nodes;
    if (from <= found.start) range.setStart(node, Math.min(node.length, found.start - from));
    if (from < found.end) range.setEnd(node, Math.min(node.length, found.end - from));
  }
  const isUnder = (box) => event.clientX >= box.left - 2 && event.clientX <= box.right + 2 && event.clientY >= box.top && event.clientY <= box.bottom;
  return [...range.getClientRects()].some(isUnder) ? found : null;
}

/** The nearest word of `text` from `at` on, or before it where `by` is -1, that is not the `index`-th. */
export function nextWord(text, at, by = 1, index = -1) {
  for (; at >= 0 && at <= text.length; at += by) {
    const found = wordAt(text, at);
    if (found && found.index !== index) return found;
  }
  return null;
}
