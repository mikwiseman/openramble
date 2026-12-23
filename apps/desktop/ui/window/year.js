import { pageTitle, scrollPage } from "./controls.js";

export function yearPage(frame, page) {
  return { node: scrollPage("year", pageTitle("year")), paint() {} };
}
