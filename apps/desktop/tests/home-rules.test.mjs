// What Home says and where its days stand.
//
//   node --test apps/desktop/tests/home-rules.test.mjs

import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { aboutVoice, BARE, capital, capPress, dayOf, facts, isKeyDown, isOpen, isTaking, isUp, lastWinds, liveTail, needsLesson, paperSize, plantField, saidOn, sentenceWords, underSentence, winds } from "../ui/window/home-rules.mjs";
import { needs } from "../ui/window/needs.mjs";

// ---------- the sentence ----------

test("a sentence is cut into words, and a full stop stays with the control before it", () => {
  assert.deepEqual(sentenceWords("{microphone} hears {who}."), [[{ slot: "microphone" }], [{ text: "hears" }], [{ slot: "who" }, { text: "." }]]);
  assert.deepEqual(sentenceWords("Hold {key} and speak.").map((word) => word.map(({ slot, text }) => slot ?? text).join("")), ["Hold", "key", "and", "speak."]);
});

test("a language may put its controls anywhere, and a French sign stays with its word", () => {
  assert.deepEqual(sentenceWords("\u200F{key} lang halten\u00A0!"), [[{ slot: "key" }], [{ text: "lang" }], [{ text: "halten\u00A0!" }]]);
  assert.deepEqual(sentenceWords("{who}を{microphone}で聞く"), [[{ slot: "who" }, { text: "を" }, { slot: "microphone" }, { text: "で聞く" }]]);
});

test("every sentence of Home has its controls", () => {
  const folder = new URL("../src-tauri/l10n/", import.meta.url);
  const tables = readdirSync(folder).filter((name) => name.endsWith(".json") && name !== "notes.json").map((name) => JSON.parse(readFileSync(new URL(name, folder), "utf8")));
  const slots = (id, text) => assert.deepEqual(sentenceWords(text).flat().filter(({ slot }) => slot).map(({ slot }) => slot).sort(), { "home.hold": ["key"], "home.hears": ["microphone", "who"] }[id]);
  for (const id of ["home.hold", "home.hears"]) for (const table of tables) if (table[id]) slots(id, table[id]);
});

test("a name gets a capital letter where it begins a sentence", () => {
  assert.equal(capital("right Ctrl", "en"), "Right Ctrl");
  assert.equal(capital("istanbul", "tr"), "İstanbul");
});

// ---------- a dictation that runs ----------

test("the microphone is open from the key to the letting go", () => {
  assert.deepEqual(["idle", "starting", "listening", "handsFree", "writing", "waiting"].map(isOpen), [false, true, true, true, false, false]);
  assert.deepEqual(["idle", "listening", "writing", "noMicrophone"].map(isTaking), [false, true, true, false]);
});

test("the drawn key is down with the real one, and up again when the hands are free", () => {
  assert.equal(isKeyDown({ phase: "idle" }), false);
  assert.equal(isKeyDown({ phase: "idle", isHeld: true }), true);
  assert.equal(isKeyDown({ phase: "listening" }), true);
  assert.equal(isKeyDown({ phase: "listening", isHandsFree: true }), false);
  assert.equal(isKeyDown({ phase: "writing" }), false);
});

test("a click on the drawn key chooses another, and holding it speaks", () => {
  const press = capPress();
  press.down(false);
  assert.equal(press.isDown, true);
  assert.equal(press.up(), "choose");
  press.down(false);
  assert.equal(press.heldLongEnough(), "start");
  assert.equal(press.heldLongEnough(), null);
  assert.equal(press.up(), "stop");
  assert.equal(press.isDown, false);
  assert.equal(press.up(), null);
});

test("the microphone does not stay open when the mouse is taken away", () => {
  const press = capPress();
  press.down(false);
  assert.equal(press.gone(), null, "it was not open yet");
  press.down(false);
  press.heldLongEnough();
  assert.equal(press.gone(), "stop");
});

test("while something is said already the mouse changes nothing about it", () => {
  const press = capPress();
  press.down(true);
  assert.equal(press.heldLongEnough(), null);
  assert.equal(press.up(), null);
});

// ---------- under the sentence ----------

const still = { phase: "idle", isHandsFree: false, hasKey: true, key: "right Ctrl", notices: [], isMicrophoneGone: false };
const ids = (state) => underSentence({ ...still, ...state }).map(({ id }) => id);

test("the line says where the words land, or how the dictation ends", () => {
  assert.deepEqual(ids({}), ["home.landing"]);
  assert.deepEqual(ids({ phase: "listening" }), ["home.letGo"]);
  assert.deepEqual(underSentence({ ...still, phase: "listening", isHandsFree: true }), [{ id: "home.pressAgain", values: { key: "right Ctrl" } }]);
  assert.deepEqual(ids({ phase: "writing" }), ["take.writing"]);
});

test("a system that can do less is not promised more", () => {
  assert.deepEqual(ids({ notices: ["notice.toggleOnly", "notice.clipboardOnly", "notice.slowProcessor"] }), ["notice.toggleOnly", "notice.clipboardOnly"]);
  assert.deepEqual(ids({ notices: ["notice.toggleOnly"], phase: "listening" }), ["home.pressAgain"], "nobody can let go of a key that is only pressed");
  assert.deepEqual(ids({ hasKey: false, notices: ["notice.noKey", "notice.clipboardOnly"] }), ["notice.noKey"]);
  assert.deepEqual(ids({ hasKey: false, notices: ["notice.askKeys"] }), [], "the card asks, and nothing beside it says that there is no key");
});

test("a microphone that is gone and a voice that is being learned are said there", () => {
  assert.deepEqual(ids({ isMicrophoneGone: true }), ["settings.microphoneMissing"]);
  assert.deepEqual(underSentence({ ...still, learned: 5 })[1], { id: "voiceLock.learning", values: { learned: "5" } });
});

test("of what is being said the newest words are dark, and only the end is kept", () => {
  assert.deepEqual(liveTail("One two three"), { quiet: "", fresh: "One two three" });
  const ten = liveTail("a b c d e f g h i j");
  assert.deepEqual(ten, { quiet: "a ", fresh: "b c d e f g h i j" });
  const text = "word ".repeat(1000);
  const { quiet, fresh } = liveTail(text, 100);
  assert.ok(quiet.length + fresh.length <= 200 && quiet.startsWith("word "));
  // The start moves in steps, or the lines would break anew with every word.
  const start = (length) => liveTail("word ".repeat(1000).slice(0, length), 100);
  assert.equal(start(4004).quiet.slice(0, 20), start(4060).quiet.slice(0, 20));
  assert.deepEqual(liveTail(""), { quiet: "", fresh: "" });
});

// ---------- who is heard ----------

test("the voice is described as it is", () => {
  const voice = { enabled: false, modelReady: true, profileReady: false, unreadable: false, enrolledSeconds: 5.9 };
  assert.equal(aboutVoice(voice, false, 7), null);
  assert.deepEqual(aboutVoice({ ...voice, enabled: true }, false, 7), { id: "voiceLock.learning", values: { learned: "5" } });
  assert.deepEqual(aboutVoice({ ...voice, modelReady: false }, false, 7), { id: "voiceLock.modelMissing", bytes: 7 });
  assert.equal(aboutVoice({ ...voice, modelReady: false }, true, 7).id, "voiceLock.gettingReady");
  assert.equal(aboutVoice({ ...voice, profileReady: true }, false, 7).id, "voiceLock.known");
  assert.equal(aboutVoice({ ...voice, profileReady: true, unreadable: true }, false, 7).id, "voiceLock.unreadable");
  assert.equal(needsLesson(voice), true);
  assert.equal(needsLesson({ ...voice, profileReady: true }), false);
});

// ---------- what needs the person ----------

const fine = { microphone: "ready", model: { ready: true, previousReady: false, problem: false }, isDownloading: false, notices: [], hasKey: true, voiceLock: { enabled: false, modelReady: true, unreadable: false }, isVoiceLockComing: false };
const kinds = (state) => needs({ ...fine, ...state }).map(({ kind }) => kind);
const missing = { ready: false, previousReady: false, problem: false };

test("nothing is asked where everything works", () => {
  assert.deepEqual(kinds({}), []);
  assert.deepEqual(kinds({ microphone: null }), [], "it is not known yet");
  assert.deepEqual(kinds({ notices: ["notice.slowProcessor", "notice.settingsDamaged", "notice.clipboardOnly"] }), []);
});

test("what stops every dictation comes first", () => {
  const all = needs({ ...fine, microphone: "off", model: missing, hasKey: false, notices: ["notice.keyStopped", "notice.filesClosed"], voiceLock: { enabled: true, modelReady: false, unreadable: false }, waiting: {} });
  assert.deepEqual(all.map(({ kind }) => kind), ["microphone", "model", "keyStopped", "voiceModel", "notPasted", "file", "noKey"]);
});

test("a desktop that has to ask is one need, and not a missing key as well", () => {
  assert.deepEqual(needs({ ...fine, hasKey: false, notices: ["notice.askKeys"] }), [{ kind: "ask", notice: "notice.askKeys" }]);
  assert.deepEqual(needs({ ...fine, notices: ["notice.askTyping"] }), [{ kind: "ask", notice: "notice.askTyping" }]);
});

test("a damaged History is said on Home, beside the list of what it holds", () => {
  assert.deepEqual(needs({ ...fine, notices: ["notice.numbersDamaged", "notice.dictionaryDamaged", "notice.historyDamaged"] }), [
    { kind: "file", notice: "notice.historyDamaged" },
    { kind: "file", notice: "notice.numbersDamaged" },
  ]);
});

test("the model is missing, damaged or on its way", () => {
  const state = (more) => needs({ ...fine, ...more })[0];
  assert.deepEqual(state({ model: missing }), { kind: "model", state: "missing" });
  assert.deepEqual(state({ model: { ...missing, problem: true } }), { kind: "model", state: "damaged" });
  assert.deepEqual(state({ model: missing, isDownloading: true }), { kind: "model", state: "coming" });
});

test("a newer model waits, and can be put away until it comes", () => {
  const model = { ready: false, previousReady: true, problem: false };
  assert.deepEqual(needs({ ...fine, model }), [{ kind: "newerModel", state: "missing" }]);
  assert.deepEqual(kinds({ model, isNewerPutAway: true }), []);
  assert.deepEqual(needs({ ...fine, model, isNewerPutAway: true, isDownloading: true }), [{ kind: "newerModel", state: "coming" }]);
});

test("somebody who asked to be heard alone learns that everybody is", () => {
  assert.deepEqual(kinds({ voiceLock: { enabled: true, modelReady: true, unreadable: true } }), ["voice"]);
  assert.deepEqual(kinds({ voiceLock: { enabled: false, modelReady: false, unreadable: true } }), []);
});

// ---------- the numbers ----------

const say = {
  say: (id, values = {}) => [id, ...Object.values(values)].join(" "),
  number: (n, { unit } = {}) => `${n}${unit ? ` ${unit}s` : ""}`,
};

test("only facts that are something are said", () => {
  assert.equal(facts(say, { minutesSaved: 224, daysInARow: 12 }), "home.savedOver length.hoursAndMinutes 3 44 · home.inARow 12 days");
  assert.equal(facts(say, { minutesSaved: 0.4, daysInARow: 1 }), "");
});

test("a day leads to the newest thing that was said on it", () => {
  const at = (day, hour) => new Date(2026, 9, day, hour).getTime() / 1000;
  const rows = [{ id: "late", at: at(25, 23) }, { id: "early", at: at(25, 0) }, { id: "recorded", startedAtUnix: at(26, 9) }];
  assert.equal(saidOn(new Date(2026, 9, 25, 12), rows), "late", "also on the day that has 25 hours");
  assert.equal(saidOn(new Date(2026, 9, 26), rows), "recorded");
  assert.equal(saidOn(new Date(2026, 9, 24), rows), null);
  assert.equal(dayOf(new Date(2026, 0, 5)), 20260105);
});

test("a day bends by the words in one breath, against a usual day", () => {
  const [none, short, usual, long] = winds([{ words: 0, takes: 0 }, { words: 100, takes: 10 }, { words: 50, takes: 1 }, { words: 900, takes: 1 }]);
  assert.equal(none, 0);
  assert.equal(usual, 0.25);
  assert.ok(short < usual && usual < long && long < 1);
  assert.deepEqual(lastWinds([{ words: 50, takes: 1 }], 3), [0, 0, 0.25]);
});

test("one reed for each day, the taller the more was said, and all of it on the sheet", () => {
  const words = [0, 10, 400, 1600];
  const reeds = plantField({ words, bends: [0, 0.2, 0.9, 1], width: 700, height: 300, side: 44 });
  assert.equal(reeds.length, 4);
  assert.ok(reeds[0].tall < reeds[1].tall && reeds[1].tall < reeds[2].tall && reeds[2].tall < reeds[3].tall);
  assert.ok(Math.abs(reeds[3].tall - 300 * 0.86) < 1);
  for (const { x, tall, rest } of reeds) assert.ok(x >= 44 && x <= 656 && x + Math.sin(rest) * tall <= 700);
  assert.deepEqual(reeds, plantField({ words, bends: [0, 0.2, 0.9, 1], width: 700, height: 300, side: 44 }), "the same field every time");
  assert.ok(plantField({ words: BARE, width: 700, height: 300, side: 44 }).every(({ tall }) => tall === 5));
});

test("the first day grows first, and in the end all of them stand", () => {
  assert.ok(isUp(0.2, 0) > isUp(0.2, 0.5));
  assert.equal(isUp(0, 0), 0);
  assert.equal(isUp(1, 1), 1);
});

test("the picture is as large as it can be, and leaves room for the words beside it", () => {
  assert.deepEqual(paperSize(1200, 600), { width: 480, height: 600 });
  const narrow = paperSize(500, 600);
  assert.deepEqual(narrow, { width: 300, height: 375 });
  assert.deepEqual(paperSize(100, 100), { width: 0, height: 0 });
});
