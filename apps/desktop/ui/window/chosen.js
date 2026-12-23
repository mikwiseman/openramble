import { pageTitle, scrollPage } from "./controls.js";

export function chosenPage(frame, page) {
  return { node: scrollPage("chosen", pageTitle("chosen")), paint() {} };
}
