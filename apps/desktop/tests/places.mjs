// Where one can be in the window, and how to get there: every page and its main
// states. layout.test.mjs reads all of them in every language, page.test.mjs
// asks of each page what holds for the whole window.
//
// A place is `{ name, query, go, again }`: what preview.mjs is asked for, what
// is pressed after that, and what is pressed once more when the window has
// another language or size, because a menu does not outlive that.

import { does, emit } from "./browser.mjs";

export const invoke = (page, command, values) => page.evaluate(([name, what]) => window.__TAURI__.core.invoke(name, what), [command, values]);
const on = (page, name) => page.waitForSelector(`.sheet[data-page="${name}"]`);
/** The list, also where it lies over the page and has to be opened first. */
async function openList(page) {
  // A window that has just become wide has it already, and no button for it.
  while (!(await page.$(".window.has-list"))) await page.click(does("open-list"), { timeout: 1000 }).catch(() => {});
  await page.waitForSelector(".side");
}
async function inList(page, selector) {
  await openList(page);
  await page.click(selector);
}
const place = (name) => async (page) => {
  await inList(page, does(`place-${name}`));
  await on(page, name);
};
const row = (id, name = "dictation") => async (page) => {
  await inList(page, `.row[data-id="${id}"]`);
  await on(page, name);
};
const WEEKLY = "6F9619FF-8B86-4011-B42D-00C04FC964FF";
const recording = async (page) => {
  await row(WEEKLY, "recording")(page);
  await page.waitForSelector(".sheet .recording");
};
/** Several things one after another. */
const then = (...steps) => async (page) => {
  for (const step of steps) await step(page);
};
const press = (name) => (page) => page.click(`.sheet ${does(name)}, .menu ${does(name)}, .record ${does(name)}, .side ${does(name)}`);
const tell = (event, payload = null) => (page) => emit(page, event, payload);
const see = (selector) => (page) => page.waitForSelector(selector);
const lesson = then(tell("tray-asks", "voice"), (page) => on(page, "voice"));
const record = then(press("record"), see('.record[data-phase="live"]'));
const recordBoth = then(press("record-menu"), press("record-both"), press("yes"), see('.record[data-phase="live"]'));
const search = (words, found) => async (page) => {
  await page.fill("#search", words);
  await page.waitForSelector(found);
};
/** What the window calls something, in the language it speaks now. */
const named = (page, id) => page.evaluate((id) => import("/window/app.js").then(({ app }) => app.say.label(id)), id);
const LONG = Array.from({ length: 14 }, (_, at) => `Sentence ${at} of what is being said, long enough for another line.`).join(" ");

/** The pages of the window as they are most of the time. */
export const PAGES = [
  { name: "home", query: "model=ready", go: see(does("days")) },
  { name: "year", query: "model=ready", go: then(press("year"), (page) => on(page, "year")) },
  { name: "dictionary", query: "model=ready", go: place("dictionary") },
  { name: "settings", query: "model=ready&devices=known", go: place("settings") },
  { name: "guide", query: "model=ready", go: then(place("settings"), press("howItWorks"), (page) => on(page, "guide")) },
  { name: "voice", query: "model=ready&voicelock=off", go: lesson },
  { name: "dictation", query: "model=ready&long=1", go: row("long") },
  { name: "recording", query: "model=ready&moments=1", go: recording },
  { name: "chosen", query: "model=ready", go: then(row("take-3"), async (page) => { await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] }); await on(page, "chosen"); }) },
  { name: "live", query: "model=ready&silent=1", go: then(record, (page) => on(page, "live")) },
  { name: "welcome", query: "first=1", go: (page) => on(page, "welcome") },
];

/** What else can stand on them. */
export const STATES = [
  // Home, and what it needs
  { name: "home, no model", query: "model=missing" },
  { name: "home, a model that comes", query: "model=missing&stall=1", go: then(press("need"), see(".home-need .prog")) },
  { name: "home, a damaged model", query: "model=damaged" },
  { name: "home, a newer model", query: "model=previous" },
  { name: "home, no key", query: "model=ready&nokey=1&notices=notice.slowProcessor" },
  { name: "home, a silent key", query: "model=ready&notices=notice.keyStopped" },
  { name: "home, the microphone is off", query: "model=ready&microphone=off&platform=win11" },
  { name: "home, no microphone", query: "model=ready&microphone=missing" },
  { name: "home, files that are closed", query: "model=ready&notices=notice.filesClosed" },
  { name: "home, damaged numbers", query: "model=ready&notices=notice.numbersDamaged" },
  { name: "home, everybody is heard", query: "model=ready&voicelock=gone" },
  { name: "home, an unreadable voice", query: "model=ready&voicelock=unreadable" },
  { name: "home, a voice that is learned", query: "model=ready&voicelock=learning" },
  { name: "home, words that did not land", query: "model=ready&block=waitingUnkept", go: then(tell("take-phase", "waiting"), see(".home-need")) },
  { name: "home, nothing said yet", query: "model=ready&numbers=none&empty=1" },
  { name: "home, somebody talks", query: "model=ready", go: then(tell("take-phase", "listening"), tell("live-words", { words: LONG })) },
  { name: "home, hands free", query: "model=ready", go: tell("take-phase", "handsFree") },
  { name: "home, it writes", query: "model=ready", go: tell("take-phase", "writing") },
  { name: "home, the menu of the key", query: "model=ready", again: async (page) => { await page.focus(does("key")); await page.keyboard.press("Enter"); await page.waitForSelector(".menu"); } },
  { name: "home, who is heard", query: "model=ready&voicelock=on", again: then(press("who"), see(".menu")) },
  // The list and the Record button
  { name: "the list over the page", query: "model=ready&failed=1&recordings=3", again: openList },
  { name: "the list, a search", query: "model=ready", again: async (page) => { await openList(page); await search(await named(page, "settings.keep"), ".find")(page); } },
  { name: "the list, nothing found", query: "model=ready", again: async (page) => { await openList(page); await search("zzzz", ".nothing")(page); } },
  { name: "the menu of Record", query: "model=ready", again: then(press("record-menu"), see(".menu")) },
  { name: "both sounds, for the first time", query: "model=ready", again: then(press("record-menu"), press("record-both"), see(".asks")) },
  { name: "deleted a moment ago", query: "model=ready", go: async (page) => { await row("take-2")(page); await page.focus(".list"); await page.keyboard.press("Delete"); await page.waitForSelector(does("undo")); } },
  { name: "something went wrong", query: "model=ready", go: then(tell("tray-problem", { id: "error.copy", with: { detail: "Access is denied. (os error 5)" } }), see(".record-note.is-problem")) },
  // A dictation
  { name: "a dictation, its menu", query: "model=ready", go: row("take-3"), again: then(press("more"), see(".menu")) },
  { name: "a dictation, a word", query: "model=ready", go: async (page) => { await row("take-3")(page); await page.focus(does("words")); await page.keyboard.press("Enter"); await page.waitForSelector(".fix"); } },
  { name: "a dictation, going on", query: "model=ready&window=600", go: then(row("take-3"), see(does("continue"))) },
  { name: "a dictation without words", query: "model=ready&failed=1&never=1", go: async (page) => { await inList(page, ".row:has(.is-quiet)"); await on(page, "dictation"); } },
  { name: "a dictation of another voice", query: "model=ready&othervoice=1", go: then(record, press("stop"), (page) => on(page, "dictation")) },
  { name: "a dictation, covered", query: "model=ready", go: then(row("take-3"), (page) => page.evaluate(() => import("/window/app.js").then(({ setPreference }) => setPreference("set_cover_history", { enabled: true }))), (page) => on(page, "covered")) },
  // A recording
  { name: "a recording, its moments", query: "model=ready&moments=1", go: then(recording, press("tab-moments")) },
  { name: "a recording, its menu", query: "model=ready", go: recording, again: then(press("more"), see(".menu")) },
  { name: "a recording, a page is made", query: "model=ready", go: then(recording, press("make-page"), see(".recording-news")) },
  { name: "a recording that failed", query: "model=ready&recording=failed", go: recording },
  { name: "a recording that is written", query: "model=ready&recording=live", go: recording },
  { name: "a recording, words of a part", query: "model=ready&recording=partial&onesided=1&ended=crashRecovered", go: recording },
  { name: "a recording that waits", query: "model=missing&recording=waitingForModel", go: recording },
  // One that runs
  { name: "a recording that is paused", query: "model=ready", go: then(record, press("pause"), see('.record[data-phase="paused"]')) },
  { name: "a recording of both sounds", query: "model=ready&silent=1", go: then(recordBoth, press("flag"), tell("live-words", { words: LONG })) },
  { name: "a recording, thrown away", query: "model=ready&silent=1", go: then(record, press("pause")), again: then(press("discard"), see(".asks")) },
  { name: "a recording that is kept nowhere", query: "model=ready&never=1", go: then(record, see(".live-said .is-old:not(:empty)"), press("stop"), see(".live-left")) },
  // The dictionary
  { name: "the dictionary, nothing in it", query: "model=ready&terms=0", go: place("dictionary") },
  { name: "the dictionary, damaged", query: "model=ready&notices=notice.dictionaryDamaged", go: place("dictionary") },
  { name: "the dictionary, many words", query: "model=ready&terms=40", go: place("dictionary") },
  { name: "the dictionary, a field is missing", query: "model=ready", go: async (page) => { await place("dictionary")(page); await page.fill(does("said"), "fig ma"); await page.focus(does("said")); await page.keyboard.press("Enter"); } },
  // Settings
  { name: "settings of Windows", query: "model=ready&platform=win11&microphone=off&notray=1", go: place("settings") },
  { name: "settings, no model and no key", query: "model=missing&nokey=1&voicelock=missing", go: place("settings") },
  { name: "settings, a model that comes", query: "model=missing&stall=1", go: then(place("settings"), press("speechModel"), see(".settings .prog")) },
  { name: "settings, damaged files", query: "model=damaged&voicelock=unreadable&notices=notice.settingsDamaged,notice.devicesDamaged", go: place("settings") },
  { name: "settings, a device is compared", query: "model=ready&devices=comparing", go: place("settings") },
  { name: "settings, a device that is lost", query: "model=ready&devices=lost", go: place("settings") },
  { name: "settings, delete everything", query: "model=ready", go: place("settings"), again: then(press("everything"), see(".asks")) },
  { name: "settings, how long", query: "model=ready", go: place("settings"), again: then(press("keep"), see(".menu")) },
  // The own voice
  { name: "the voice, the small model", query: "model=ready&voicelock=missing", go: lesson },
  { name: "the voice, no microphone", query: "model=ready&voicelock=off&microphone=missing", go: then(lesson, press("start"), see('.lesson[data-stage="stopped"]')) },
  { name: "the voice, advice", query: "model=ready&voicelock=off&teach=tooNoisy", go: then(lesson, press("start"), see(".lesson-lead.is-advice")) },
  // The first run
  { name: "welcome, all is here", query: "first=1&model=ready&voicelock=off" },
  { name: "welcome, a model that comes", query: "first=1&stall=1", go: then(press("download"), see(does("cancel-download"))) },
  { name: "welcome, no key and no microphone", query: "first=1&nokey=1&microphone=off&platform=win11&notices=notice.slowProcessor" },
  { name: "welcome, a damaged model", query: "first=1&model=damaged&microphone=missing" },
];
