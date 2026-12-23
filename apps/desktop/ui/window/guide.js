import { pageTitle, scrollPage } from "./controls.js";

export function guidePage(frame, page) {
  return { node: scrollPage("guide", pageTitle("guide")), paint() {} };
}
