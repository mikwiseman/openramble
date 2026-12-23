import { pageTitle, scrollPage } from "./controls.js";

export function dictionaryPage(frame, page) {
  return { node: scrollPage("dictionary", pageTitle("dictionary")), paint() {} };
}
