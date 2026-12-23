// What the rows of Settings are made of, besides the controls of the window. A
// row is `{ node, paint, close }`: it is drawn again only when something it
// shows is another than before.

import { app } from "./app.js";
import { switchRow } from "./controls.js";
import { make, part } from "./dom.js";

/** Something that is so and is not changed here. */
export const fact = (...inside) => make("span", { className: "fact" }, ...inside);

/** Sentences under the name of a row, one under another, or nothing. */
export function hint(...all) {
  const said = all.flat().filter(Boolean);
  return said.length ? said.map((one) => make("span", { className: "hint" }, one)) : null;
}

/** What is wrong with it, with the sign that Home has beside such a sentence. */
export const wrong = (text) => make("span", { className: "hint is-wrong" }, make("i", { className: "sg need", "aria-hidden": "true" }), make("span", {}, text));

/** A row that `draw` makes again when one of the values that `from` gives has changed. */
export function drawnRow(from, draw) {
  const drawn = part(make("div"));
  return { node: drawn.host, paint: () => drawn.draw(from(), draw) };
}

/**
 * A row that is on or off. `turn(isOn)` does it, and the switch shows what is so
 * after that: it goes back where the computer refused.
 */
export function turnRow({ id, title, isOn, turn, says = () => null }) {
  let box;
  let isTurning = false;
  const row = drawnRow(() => [says()], () => {
    const node = switchRow({ id, title: app.say.label(title), hint: says(), isOn: isOn(), turn: (wanted) => go(wanted) });
    box = node.querySelector("input");
    return node;
  });
  async function go(wanted) {
    isTurning = true;
    await turn(wanted);
    isTurning = false;
    paint();
  }
  function paint() {
    row.paint();
    if (!isTurning && box.checked !== isOn()) box.checked = isOn();
  }
  return { node: row.node, paint };
}
