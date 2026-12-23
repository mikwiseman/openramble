import { pageTitle, scrollPage } from "./controls.js";

export const hasSetting = () => true;
export function settingsPage(frame, page) {
  return { node: scrollPage("settings", pageTitle("settings")), paint() {} };
}
