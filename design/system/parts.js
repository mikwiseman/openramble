// The parts of the window as the design system shows them: the shipping
// modules, each under one name, on made-up data. Nothing is drawn here a second
// time. make.mjs puts `ui` beside this file, a copy of apps/desktop/ui.
//
// A part is a function that gives an element:
//
//   Ramble.Pill({ label: "Copy", kind: "ink", act: () => {} })

import { grow, paintOf, sharpen, still } from "./ui/field.js";
import { words } from "./ui/l10n.mjs";
import { drawLine, plantLine } from "./ui/line.js";
import { app, begin, on, tell } from "./ui/window/app.js";
import * as controls from "./ui/window/controls.js";
import { make, sign } from "./ui/window/dom.js";
import { homePage } from "./ui/window/home.js";
import { needCard } from "./ui/window/needs.js";
import { numbersFoot } from "./ui/window/numbers-field.js";
import { recordPill } from "./ui/window/record-pill.js";
import { side } from "./ui/window/side.js";
import { yearPage } from "./ui/window/year.js";
import { open } from "./ui/window/main.js";

const answer = (command) => window.__preview.answers[command]();
Object.assign(app, {
  say: words(answer("l10n")), hotkey: answer("dictation_hotkey"), model: answer("model_report"), preferences: answer("preferences"), voiceLock: answer("voice_lock_status"),
  microphones: answer("microphones"), platform: answer("platform_surface"), history: answer("dictation_history"), recordings: answer("list_meetings"), numbers: answer("numbers"), terms: answer("dictionary"),
});
document.documentElement.lang = app.say.language;
document.documentElement.dir = app.say.direction;
// Where the window has them, a part finds them too.
const spoken = make("div", { id: "spoken", className: "is-only-heard", "aria-live": "polite" });
document.body.append(spoken);

/** What a page of the window asks of the window round it. */
const frame = {
  host: make("div"), place: { page: { name: "home" }, before: { name: "home" } }, shape: { isNarrow: false, showsList: true }, pointedSetting: null, notesHigh: 0, order: [],
  hasSetting: () => true, go() {}, leave() {}, openSettings() {}, openSaid: (id) => ((frame.place = { ...frame.place, page: { name: "said", ids: [id] } }), tell("place")),
  putListAway() {}, land() {}, playSaid() {}, toggleList() {}, deleteSaid() {}, undoDelete() {}, copySaid: async () => true, rename: (id) => list?.rename(id), rowOf: (id) => [...app.history, ...app.recordings].find((row) => row.id === id) ?? null,
};
let list = null;
/** Calls `paint` once the part stands on the page, and whenever something changed. */
function alive(node, paint) {
  on((changed) => node.isConnected && paint(changed));
  const placed = new MutationObserver(() => {
    if (!node.isConnected) return;
    placed.disconnect();
    paint(new Set(["shown", "place"]));
  });
  placed.observe(document.documentElement, { childList: true, subtree: true });
  return node;
}
const everything = new Set(["words", "place", "history", "recordings", "terms", "preferences", "recorder", "platform", "shown", "phase", "numbers", "focus", "microphones", "voiceLock", "model", "hotkey"]);

export const {
  pill: Pill, copyPill: CopyPill, morePill: MorePill, changeWord: ChangeWord, choiceWord: ChoiceWord, textTabs: TextTabs, switchRow: SwitchRow, settingRow: SettingRow,
  well: Field, keyCap: KeyCap, note: Note, progress: Progress, pageTitle: PageTitle, openMenu: openMenu, ask: ask, clock,
} = controls;

export const Sign = (name, size) => sign(name, size);

/** The left of the window: the search, the places and everything that was said. */
export function SideList() {
  list = side(frame);
  alive(list.node, () => list.paint(everything));
  return list.node;
}
/** The one Record button. */
export function RecordButton() {
  const record = recordPill(frame);
  record.paint();
  return record.node;
}
/** The card on Home for one thing that needs the person, as needs.mjs names it: `{ kind: "model", state: "missing" }`. */
export const NeedCard = (need) => needCard(frame, need).node;
/** The sentence on Home, whose underlined words are the settings. */
export const HomeSentence = () => homePage(frame).node.querySelector(".sentence");
/** The foot of Home: the numbers and a reed for every day. */
export function Days() {
  const foot = numbersFoot(frame, () => true, () => {});
  return alive(make("div", { className: "home is-days" }, foot.node), () => (foot.paint(), foot.begin()));
}
/** The picture of a year with its page. */
export const YearPicture = () => yearPage(frame).node;

/** A living field. `phase` is resting, listening, paused or writing; the made-up voice blows through it. */
export function Reeds({ size = "stage", phase = "listening", ink = size === "capsule" ? "--live" : "--ink", isOpen = phase === "listening" } = {}) {
  const canvas = make("canvas", { className: `reeds is-${size}`, "aria-hidden": "true" });
  let field = null;
  alive(canvas, () => {
    if (field) return;
    field = grow(canvas, { size, seed: 7, ink });
    field.phase(phase, isOpen);
    window.__TAURI__.event.listen("take-level", ({ payload }) => phase === "listening" && field.level(payload));
  });
  canvas.setPhase = (next) => field?.phase((phase = next), next === "listening");
  return canvas;
}
/** The voice of one dictation as a line: `seconds` long, `played` 0...1 of it heard, or null. */
export function VoiceLine({ seconds = 14, height = 64, played = null, room = Infinity } = {}) {
  const canvas = make("canvas", { className: "voice-line", "aria-hidden": "true" });
  const { wind } = window.__preview.answers.made_up_voice(seconds);
  const line = plantLine({ wind, room, height });
  Object.assign(canvas.style, { width: `${line.width + 14}px`, height: `${height}px` });
  alive(canvas, () => {
    const context = canvas.getContext("2d");
    sharpen(canvas, context);
    drawLine(context, line, { ink: paintOf(canvas, "--ink").ink, played, isStill: true });
  });
  return canvas;
}

export { app, begin, on, open, tell, make, still };
