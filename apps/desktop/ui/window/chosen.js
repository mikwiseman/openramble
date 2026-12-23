// More than one thing is chosen in the list: all of them are copied or deleted
// together.

import { app } from "./app.js";
import { copyPill, pageTitle, pill, scrollPage } from "./controls.js";
import { make, part, write } from "./dom.js";
import { canCopy, stillChosen } from "./said-rules.mjs";

export function chosenPage(frame, page) {
  const { say } = app;
  /** A search or a tab may have taken some of them out of sight since. */
  const ids = () => stillChosen(page.ids, frame.rowOf, frame.order);
  const title = pageTitle("");
  const actions = part(make("div", { className: "said-acts" }));
  function paint() {
    const now = ids();
    write(title, say.count("said.chosen", now.length));
    const hasWords = now.map(frame.rowOf).some(canCopy);
    actions.draw([hasWords, now.length > 0], () => [
      hasWords && copyPill({ label: say.label("history.copy"), copied: say.label("history.copied"), act: () => frame.copySaid(ids()) }),
      pill({ label: say.label("history.delete"), does: "delete", isDisabled: !now.length, act: () => frame.deleteSaid(ids()) }),
    ]);
  }
  paint();
  return {
    node: scrollPage("chosen is-centred", title, actions.host),
    paint,
    land: () => actions.host.querySelector(".pill:not(:disabled)")?.focus({ preventScroll: true }),
  };
}
