// More than one thing is chosen in the list: all of them are copied or deleted
// together.

import { app } from "./app.js";
import { copyPill, pageTitle, pill, scrollPage } from "./controls.js";
import { make, part, write } from "./dom.js";
import { canCopy } from "./said-rules.mjs";
import { isCovered } from "./sound.js";

export function chosenPage(frame) {
  const { say } = app;
  const title = pageTitle("");
  const actions = part(make("div", { className: "said-acts" }));
  function paint() {
    const now = frame.chosen;
    write(title, say.count("said.chosen", now.length));
    const hasWords = !isCovered() && now.map(frame.rowOf).some(canCopy);
    actions.draw([hasWords, now.length > 0], () => [
      hasWords && copyPill({ label: say.label("history.copy"), copied: say.label("history.copied"), act: () => frame.copySaid(frame.chosen) }),
      pill({ label: say.label("history.delete"), does: "delete", isDisabled: !now.length, act: () => frame.deleteSaid(frame.chosen) }),
    ]);
  }
  paint();
  return {
    node: scrollPage("chosen is-centred", title, actions.host),
    paint,
    land: () => actions.host.querySelector(".pill:not(:disabled)")?.focus({ preventScroll: true }),
  };
}
