import { pageTitle, scrollPage } from "./controls.js";

export function livePage(frame, page) {
  return { node: scrollPage("live", pageTitle("live")), paint() {} };
}
