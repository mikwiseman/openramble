// The voice of one thing that was said, at the foot of its page: a large line
// of reeds that plays, with the moments that were marked in it.

import { make } from "./dom.js";

/**
 * The line of `row`. `flags` are `{ id, at, label }`, `at` in seconds.
 * It fills the width it is given and is 152 high.
 */
export function footLine(frame, row, { flags = [] } = {}) {
  const node = make("div", { className: "foot" });
  return { node, setFlags() {}, paint() {}, close() {} };
}
