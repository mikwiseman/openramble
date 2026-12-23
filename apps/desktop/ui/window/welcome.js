import { pageTitle, scrollPage } from "./controls.js";

export const beginsWithWelcome = () => false;
export function welcomePage(frame, page) {
  return { node: scrollPage("welcome", pageTitle("welcome")), paint() {} };
}
