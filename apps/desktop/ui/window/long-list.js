// A list of thousands of rows that costs no more than what is seen of it. Its
// rows stand in blocks, and a block that is far from the window keeps its
// height and none of its rows.

import { make, redraw } from "./dom.js";

const ROWS = 40;
/** How far from what is seen a block has its rows: farther than a turn of the wheel. */
const NEAR = 600;
/** The least a row is high, as in setup.css. */
const ROW = 48;

/**
 * `draw(row, at, count)` gives the element of a row, and every row has an `id`.
 * `scroller` is what scrolls. Call `close()` when the list is left.
 */
export function longList({ scroller, name, draw }) {
  const node = make("div", { className: "long-list", role: "list", "aria-label": name });
  let rows = [];
  let blocks = [];

  const fill = (block) => {
    if (block.isFull) return;
    block.isFull = true;
    block.node.style.height = "";
    block.node.append(...rows.slice(block.from, block.from + ROWS).map((row, at) => draw(row, block.from + at, rows.length)));
  };
  const empty = (block, height) => {
    // The row that has the keyboard stays, wherever the wheel goes.
    if (!block.isFull || block.node.contains(document.activeElement)) return;
    block.isFull = false;
    block.node.style.height = `${height}px`;
    block.node.replaceChildren();
  };
  const watch = new IntersectionObserver(
    (seen) => {
      for (const { target, isIntersecting, boundingClientRect } of seen) {
        const block = blocks.find((one) => one.node === target);
        if (!block) continue;
        if (isIntersecting) fill(block);
        else empty(block, boundingClientRect.height);
      }
    },
    { root: scroller, rootMargin: `${NEAR}px 0px` },
  );

  return {
    node,
    /** Shows other rows. Where there were rows before there are some at once, and nothing blinks. */
    show(next) {
      const isFull = blocks.map((block) => block.isFull);
      rows = next;
      watch.disconnect();
      redraw(node, () => {
        blocks = Array.from({ length: Math.ceil(rows.length / ROWS) }, (_, at) => {
          const block = { from: at * ROWS, isFull: false, node: make("div", { role: "none" }) };
          if (isFull[at] ?? at === 0) fill(block);
          else block.node.style.height = `${Math.min(ROWS, rows.length - block.from) * ROW}px`;
          return block;
        });
        node.replaceChildren(...blocks.map((block) => block.node));
      });
      for (const block of blocks) watch.observe(block.node);
    },
    /** The element of the row at `at`, which has one from now on. */
    at(at) {
      const block = blocks[Math.floor(at / ROWS)];
      if (!block) return null;
      fill(block);
      return block.node.children[at - block.from] ?? null;
    },
    close: () => watch.disconnect(),
  };
}
