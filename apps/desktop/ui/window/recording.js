import { pageTitle, scrollPage } from "./controls.js";

export function recordingPage(frame, page) {
  return { node: scrollPage("recording", pageTitle("recording")), paint() {} };
}
