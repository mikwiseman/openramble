// One global for the previews: every part of parts.js, read when the first of
// them is asked for, so that a preview can first choose what is made up:
//
//   Ramble.asked = "language=he&model=missing";
//   document.body.append(Ramble.HomeSentence());
//
// `asked` takes what apps/desktop/tests/preview.mjs takes in its address.

import { standIn } from "./made-up.js";

/** The themes of the design system by their names, and the classes the app itself uses. */
const root = document.documentElement;
function wear() {
  const isDark = (root.dataset.theme ?? "").startsWith("dark");
  root.classList.toggle("dark", isDark);
  root.classList.toggle("light", !isDark);
}
wear();
new MutationObserver(wear).observe(root, { attributeFilter: ["data-theme"] });

// A preview stands on a page with others: nothing in it takes the keyboard before somebody touches it.
const { focus } = HTMLElement.prototype;
HTMLElement.prototype.focus = () => {};
for (const name of ["pointerdown", "keydown"]) addEventListener(name, () => (HTMLElement.prototype.focus = focus), { capture: true, once: true });

let parts = null;
function read() {
  if (parts) return parts;
  standIn(window.Ramble.asked);
  return (parts = require("./parts.js"));
}

const PARTS = [
  "Pill", "CopyPill", "MorePill", "ChangeWord", "ChoiceWord", "TextTabs", "SwitchRow", "SettingRow", "Field", "KeyCap", "Note", "Progress", "PageTitle", "Sign",
  "SideList", "RecordButton", "NeedCard", "HomeSentence", "Days", "YearPicture", "Reeds", "VoiceLine",
];
window.Ramble = {
  asked: "model=ready&voicelock=on",
  ...Object.fromEntries(PARTS.map((name) => [name, (...how) => read()[name](...how)])),
  /** Opens a menu at `anchor`, and again when the size of the preview was found. */
  Menu: (anchor, items, how) => stays(() => read().openMenu(anchor, items, how)),
  Question: (anchor, how) => stays(() => read().ask(anchor, how)),
  /** The whole window on `page`, such as `{ name: "settings" }`: the real one, and everything in it works. */
  async Window(page) {
    const { app, begin, open } = read();
    const frame = await open();
    if (page?.said !== undefined) frame.openSaid(...[page.said].flat().map((at) => app.history[at].id));
    else if (page?.recording !== undefined) frame.openSaid(app.recordings[page.recording].id);
    else if (page?.name === "live") document.getElementById("record").click();
    else if (page) frame.go(page);
    return frame;
  },
  emit: (event, payload) => (read(), window.__preview.emit(event, payload)),
  words: () => read().app.say,
  make: (...how) => read().make(...how),
};
function stays(open) {
  open();
  addEventListener("resize", () => requestAnimationFrame(() => HTMLElement.prototype.focus === focus || open()));
}
