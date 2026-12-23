// The words are covered, so that nobody reads them over a shoulder. The window
// asks for a page only when another one is opened, so a page of something that
// was said looks itself whether it is covered.

import { app, setPreference } from "./app.js";
import { pageTitle, peekPill, scrollPage } from "./controls.js";
import { theDictation } from "./dictation.js";
import { make } from "./dom.js";
import { isRecording } from "./list-index.mjs";
import { recordingPage } from "./recording.js";
import { isCovered, sound } from "./sound.js";

function theCover(peek) {
  const { say } = app;
  const show = peekPill({ label: say.label("history.showText"), kind: "ink", does: "show-text", peek, act: () => setPreference("set_cover_history", { enabled: false }) });
  const node = scrollPage("covered is-centred", pageTitle(say.say("said.covered")), show);
  return { node, land: () => show.focus({ preventScroll: true }) };
}

/** The page that `open` makes, and in its place the cover while words are covered. */
export function unlessCovered(open) {
  return (frame, page) => {
    const host = make("div", { className: "covers" });
    let wasCovered = null;
    let shown = null;
    /** The page under the cover, while somebody holds the button to look at it. */
    let peeked = null;
    function peek(is) {
      if (is === Boolean(peeked) || !wasCovered) return;
      peeked?.close?.();
      peeked?.node.remove();
      // The cover stays over it and is only not seen: it has the button that is held.
      peeked = is ? open(frame, page) : null;
      if (is) host.prepend(peeked.node);
      shown.node.classList.toggle("is-peeked", is);
    }
    const name = () => (wasCovered ? "covered" : isRecording(frame.rowOf(page.ids[0]) ?? {}) ? "recording" : "dictation");
    function lay() {
      const hadKeyboard = host.contains(document.activeElement);
      shown?.close?.();
      wasCovered = isCovered();
      // Nothing under the cover could stop it.
      if (wasCovered) sound.letGo();
      // Whoever looked under the cover already sees the page.
      shown = wasCovered ? theCover(peek) : (peeked ?? open(frame, page));
      peeked = null;
      host.replaceChildren(shown.node);
      host.closest(".sheet")?.setAttribute("data-page", name());
      if (hadKeyboard) land();
    }
    const land = () => shown.land?.();
    lay();
    return {
      node: host,
      land,
      paint(changed) {
        if (wasCovered !== isCovered()) return lay();
        shown.paint?.(changed);
        peeked?.paint?.(changed);
      },
      close() {
        peek(false);
        shown.close?.();
      },
    };
  };
}

/** The page that opens while words are covered. Shown again, it is the page of what was said. */
export const coveredPage = (frame, page) => unlessCovered(isRecording(frame.rowOf(page.ids[0]) ?? {}) ? recordingPage : theDictation)(frame, page);
