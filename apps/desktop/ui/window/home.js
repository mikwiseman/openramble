import { pageTitle, scrollPage } from "./controls.js";

export function homePage(frame, page) {
  return { node: scrollPage("home", pageTitle("home")), paint() {} };
}
