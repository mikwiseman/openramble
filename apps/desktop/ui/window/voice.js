import { pageTitle, scrollPage } from "./controls.js";

export function voicePage(frame, page) {
  return { node: scrollPage("voice", pageTitle("voice")), paint() {} };
}
