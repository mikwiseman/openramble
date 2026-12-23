import { pageTitle, scrollPage } from "./controls.js";

export function coveredPage(frame, page) {
  return { node: scrollPage("covered", pageTitle("covered")), paint() {} };
}
