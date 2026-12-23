import { pageTitle, scrollPage } from "./controls.js";

export function dictationPage(frame, page) {
  return { node: scrollPage("dictation", pageTitle("dictation")), paint() {} };
}
