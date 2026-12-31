// What the lesson of the own voice, the first run and the dictionary decide,
// without a page.
//
//   node --test apps/desktop/tests/setup-rules.test.mjs

import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";
import * as dictionary from "../ui/window/dictionary-rules.mjs";
import * as voice from "../ui/window/voice-rules.mjs";
import * as welcome from "../ui/window/welcome-rules.mjs";

const l10n = new URL("../src-tauri/l10n/", import.meta.url);
const english = JSON.parse(readFileSync(new URL("en.json", l10n), "utf8"));

test("every sentence these pages name is in the tables", () => {
  const ids = new Set();
  for (const file of ["voice.js", "welcome.js", "dictionary.js", "lesson.js", "voice-rules.mjs", "welcome-rules.mjs", "dictionary-rules.mjs"]) {
    const code = readFileSync(new URL(`../ui/window/${file}`, import.meta.url), "utf8").replace(/^\s*\/\/.*$/gm, "");
    for (const [, id] of code.matchAll(/"((?:teach|welcome|terms|commands|setup|notice|take|try|voice|voiceLock|wizard|guide|settings|window|stats|tray|meetings|dictating|language|history|sign)\.[A-Za-z0-9.]+)"/g)) ids.add(id);
  }
  assert.ok(ids.size > 50, `only ${ids.size}`);
  assert.deepEqual([...ids].filter((id) => !(id in english)), []);
});

// ---------- the lesson ----------

const LOCK = { profileReady: false, unreadable: false, hasProfile: false, enrolledSeconds: 0, requiredSeconds: 12 };
/** `seconds` of a voice, a message every tenth of a second. */
function talk(lesson, seconds, { from = 0, level = 0.5, ...event } = {}) {
  let now = lesson;
  for (let at = 0; at <= Math.round(seconds * 10); at += 1) now = voice.hear(now, { level, enrolledSeconds: lesson.enrolled, ...event }, from + at / 10);
  return now;
}

test("a lesson goes on where it stopped, and from nothing where a voice is known", () => {
  assert.equal(voice.fresh({ ...LOCK, enrolledSeconds: 7 }).enrolled, 7);
  assert.equal(voice.fresh({ ...LOCK, profileReady: true, enrolledSeconds: 12 }).enrolled, 0);
  assert.equal(voice.fresh({ ...LOCK, unreadable: true, enrolledSeconds: 7 }).enrolled, 0);
  assert.equal(voice.fresh({ ...LOCK, requiredSeconds: 0 }).required, 12);
});

test("a line that was good brings the next one, and after the last the first again", () => {
  let lesson = voice.fresh(LOCK);
  for (const next of [1, 2, 3, 0]) {
    lesson = voice.hear(lesson, { level: 0.4, accepted: true, enrolledSeconds: 3 }, 1);
    assert.equal(lesson.line, next);
    assert.equal(lesson.spoken, 0);
  }
  assert.equal(voice.hear(lesson, { enrolledSeconds: 99 }, 2).enrolled, 12, "never more than it needs");
});

test("the words of a line go with a voice and not with the room", () => {
  const start = voice.fresh(LOCK);
  assert.equal(voice.wordsRead(talk(start, 2, { level: 0.02 }), 11), 0);
  assert.equal(voice.wordsRead(talk(start, 1.75), 10), 5);
  assert.equal(voice.wordsRead({ spoken: 99 }, 10), 10);
  // Nothing came of the line for a second: it is read once more.
  assert.ok(talk(start, voice.SECONDS_FOR_LINE + 1.4).spoken < 1);
  // The computer slept: that was no voice.
  assert.ok(voice.hear(voice.hear(start, { level: 0.5 }, 0), { level: 0.5 }, 500).spoken <= 0.2);
});

test("advice stays until a line was good, and the silence is over with the first word", () => {
  const said = voice.hear(voice.fresh(LOCK), { level: 0.5, rejection: "tooNoisy" }, 1);
  assert.equal(said.advice, "tooNoisy");
  assert.equal(talk(said, 3, { from: 1 }).advice, "tooNoisy");
  assert.equal(voice.hear(said, { level: 0.5, accepted: true }, 2).advice, null);
  const quiet = voice.hear(said, { level: 0, rejection: "silence" }, 7);
  assert.equal(voice.hear(quiet, { level: 0.01 }, 8).advice, "silence");
  assert.equal(voice.hear(quiet, { level: 0.5 }, 8).advice, null);
  assert.equal(voice.hear(said, { level: 0.5, rejection: "of a newer app" }, 2).advice, "tooNoisy");
});

test("it is over when the voice is known, or when it cannot be kept", () => {
  const lesson = talk(voice.fresh(LOCK), 1);
  const done = voice.hear(lesson, { done: true, accepted: true, enrolledSeconds: 12 }, 2);
  assert.deepEqual([done.phase, done.enrolled], ["taught", 12]);
  const problem = { id: "error.voiceLock", with: { detail: "no space" } };
  const failed = voice.hear(lesson, { accepted: true, problem }, 2);
  assert.equal(failed.phase, "stopped");
  assert.equal(voice.leadOf("stopped", failed), problem);
});

test("what the page of the voice shows before a start", () => {
  const lesson = voice.fresh(LOCK);
  const stage = (more) => voice.stageOf(lesson, { modelReady: true, isComing: false, isKnown: false, ...more });
  assert.equal(stage(), "ready");
  assert.equal(stage({ modelReady: false }), "needsModel");
  assert.equal(stage({ modelReady: false, isComing: true }), "getting");
  assert.equal(stage({ isKnown: true }), "taught");
  assert.equal(voice.stageOf({ ...lesson, phase: "listening" }, { modelReady: false }), "listening");
  assert.ok(["ready", "starting", "stopped", "taught", "getting", "needsModel"].every((one) => !voice.isListening(one)), "red only while it hears");
  assert.ok(!voice.isSaid("listening"), "what is spoken now would be learned");
});

test("every sentence over the line has its room", () => {
  for (const advice of Object.keys(voice.ADVICE)) assert.ok(voice.LEADS.includes(voice.leadOf("listening", { advice }).id));
  for (const stage of ["ready", "starting", "listening", "taught", "getting", "needsModel"]) assert.ok(voice.LEADS.includes(voice.leadOf(stage, { advice: null }).id));
});

test("the café shows lines without a name that the model was never taught", () => {
  assert.deepEqual([...voice.LINES].sort(), ["teach.line1", "teach.line2", "teach.line3", "teach.line4"]);
  for (const name of readdirSync(l10n).filter((name) => name.endsWith(".json") && name !== "notes.json")) {
    const table = JSON.parse(readFileSync(new URL(name, l10n), "utf8"));
    for (const line of voice.LINES.slice(0, 2)) assert.doesNotMatch(table[line], /Ramble/, name);
  }
});

test("a line is cut between words, and nothing of it is lost", () => {
  const line = "Coffee machines, open  offices";
  for (let words = 0; words <= 5; words += 1) assert.equal(voice.parted(line, words).join(""), line);
  assert.deepEqual(voice.parted(line, 2), ["Coffee machines,", " open  offices"]);
  assert.equal(voice.countWords(line), 4);
});

// ---------- the first run ----------

const MODEL = { ready: true, previousReady: false, problem: false, detail: null, downloadBytes: 0 };
const NONE = { ...MODEL, ready: false, downloadBytes: 901e6 };
const KEY = { id: "rightControl" };
const now = (more) => ({ isDone: false, model: NONE, hotkey: KEY, keyBlocked: false, dictations: 0, recordings: 0, counted: 0, ...more });

test("the first run plays once, on a computer where nothing was said yet", () => {
  assert.ok(welcome.begins(now()));
  assert.ok(welcome.begins(now({ model: MODEL })), "also where the model is here already");
  assert.ok(welcome.begins(now({ hotkey: null, keyBlocked: true })), "Wayland is told how");
  assert.ok(!welcome.begins(now({ hotkey: null })));
  assert.ok(!welcome.begins(now({ isDone: true, model: MODEL })));
  assert.ok(!welcome.begins(now({ model: { ...NONE, previousReady: true } })), "an older Ramble was set up");
});

test("whoever has said something is not sent through it, also when it was left half way", () => {
  for (const said of [{ dictations: 1 }, { recordings: 1 }, { counted: 12 }]) {
    assert.ok(!welcome.begins(now(said)));
    assert.ok(!welcome.begins(now({ ...said, isDone: true })), "Home says that the model is missing");
  }
});

test("without a model and without a word said it comes again", () => {
  assert.ok(welcome.begins(now({ isDone: true })));
  assert.ok(!welcome.begins(now({ isDone: true, hotkey: null })));
});

test("the microphone and the key say what is missing and what helps", () => {
  assert.deepEqual(welcome.microphoneStep("ready"), { hint: null, isDone: true, act: null });
  assert.equal(welcome.microphoneStep("off").act, "settings");
  assert.equal(welcome.microphoneStep("missing").act, "again");
  assert.ok(welcome.keyStep({ hotkey: KEY, notices: [] }).isDone);
  const wayland = welcome.keyStep({ hotkey: null, notices: ["notice.noKey", "notice.clipboardOnly"] });
  assert.deepEqual([wayland.isDone, wayland.steps.length, wayland.notes], [false, 4, []]);
  for (const [hotkey, notice] of [[null, "notice.askKeys"], [KEY, "notice.askTyping"]]) {
    const { hint, isDone, act } = welcome.keyStep({ hotkey, notices: [notice] });
    assert.deepEqual([hint, isDone, act], [notice, false, "ask"]);
  }
  assert.ok(!welcome.keyStep({ hotkey: KEY, notices: ["notice.keyStopped"] }).isDone);
  assert.deepEqual(welcome.keyStep({ hotkey: KEY, notices: ["notice.clipboardOnly", "notice.slowProcessor"] }).notes, ["notice.clipboardOnly"]);
});

test("the speech model: to get, on its way, stalled, failed, here", () => {
  const step = (model, download = null, more = {}) => welcome.modelStep({ model, download, ...more });
  assert.deepEqual([step(NONE).act, step(NONE).hint], ["get", "welcome.modelNote"]);
  assert.equal(step({ ...NONE, previousReady: true }).hint, "voice.previousReady");
  const coming = step(NONE, { received: 90, total: 900, isStalled: false });
  assert.deepEqual([coming.act, coming.share, coming.hint], ["cancel", 0.1, "welcome.modelShare"]);
  assert.equal(step(NONE, { received: 0, total: 0 }).share, 0);
  assert.equal(step(NONE, { received: 9, total: 90, isStalled: true }).hint, "voice.stalledProgress");
  const detail = { id: "error.download", with: {} };
  assert.deepEqual([step({ ...NONE, problem: true, detail }).act, step({ ...NONE, problem: true, detail }).hint], ["again", detail]);
  assert.ok(step(MODEL).isDone);
  // Known before the download and not after it.
  assert.deepEqual(step(NONE, null, { language: "he" }).notes, ["language.hebrew"]);
  assert.deepEqual(step(MODEL, null, { language: "he" }).notes, []);
});

test("every notice has one place", () => {
  const all = ["notice.noKey", "notice.keyStopped", "notice.slowProcessor", "notice.toggleOnly", "notice.clipboardOnly", "notice.historyDamaged", "notice.other"];
  assert.deepEqual(welcome.otherNotices(all), ["notice.other"]);
});

test("the way out: nobody is held, and nothing is called ready that is not", () => {
  const all = { isReplay: false, microphone: "ready", hotkey: KEY, notices: [], model: MODEL };
  assert.equal(welcome.exit(all), "start");
  assert.equal(welcome.exit({ ...all, model: NONE }), "notYet");
  assert.equal(welcome.exit({ ...all, model: { ...NONE, previousReady: true } }), "start", "the older one writes meanwhile");
  assert.equal(welcome.exit({ ...all, microphone: "off" }), "notYet");
  assert.equal(welcome.exit({ ...all, hotkey: null, notices: ["notice.noKey"] }), "start", "there is no key to wait for");
  assert.equal(welcome.exit({ ...all, isReplay: true, model: NONE }), "done");
});

test("the try-out is over only when a real dictation left words in the field", () => {
  assert.ok(welcome.hasLanded({ heardTake: true, text: "Can we meet on Wednesday at three?" }));
  assert.ok(!welcome.hasLanded({ heardTake: false, text: "typed by hand" }));
  assert.ok(!welcome.hasLanded({ heardTake: true, text: "  \n" }));
});

test("the try-out says what goes on first, then what to do", () => {
  const hint = (phase, landed = false) => welcome.trial({ phase, landed }).hint;
  assert.equal(hint("idle"), "dictating.handsFree");
  assert.equal(hint("idle", true), "welcome.tried");
  assert.equal(hint("listening", true), "take.listening");
  assert.equal(hint("writing"), "take.writing");
  assert.equal(hint("noMicrophone"), "take.noMicrophone");
  assert.equal(hint("microphonePermission"), "take.microphonePermission");
  assert.equal(hint("waiting"), "take.notPasted");
  assert.deepEqual(["idle", "listening", "writing"].map((phase) => welcome.trial({ phase }).sign), [null, "live", null], "red only while the microphone is open");
});

test("it can be tried only when all three are there", () => {
  const all = { microphone: "ready", hotkey: KEY, notices: [], model: MODEL };
  assert.ok(welcome.canTry(all));
  for (const less of [{ microphone: "off" }, { hotkey: null }, { notices: ["notice.keyStopped"] }, { model: NONE }]) assert.ok(!welcome.canTry({ ...all, ...less }));
});

test("the reeds grow with the download, from a quarter and never back", () => {
  let before = 0;
  for (let received = 0; received <= 100; received += 1) {
    const height = welcome.growth({ model: NONE, download: { received, total: 100 } });
    assert.ok(height >= before && height >= 0.25 && height <= 1);
    before = height;
  }
  assert.equal(before, 1);
  assert.equal(welcome.growth({ model: MODEL, download: null }), 1);
});

// ---------- the dictionary ----------

const TERMS = [
  { spoken: "century", written: "Sentry" },
  { spoken: "cooper netties", written: "Kubernetes" },
  { spoken: "сентри", written: "Sentry" },
  { spoken: "Onest", written: "Onest" },
];
const advise = (said, written) => dictionary.advice({ said, written }, dictionary.writtenNow(TERMS));

test("what is said about the two fields", () => {
  assert.equal(advise("", " ").kind, "empty");
  assert.equal(advise("sentry", "").kind, "needsWritten");
  assert.equal(advise("", "Figma").kind, "listens");
  assert.equal(advise("", "x".repeat(61)).kind, "needsSaid", "a whole sentence is not listened for");
  assert.equal(advise(" Century ", "Sentry").kind, "isThere", "capitals are the same phrase");
  assert.deepEqual(advise("CENTURY", "Centaury"), { kind: "changes", from: "Sentry" });
  assert.equal(advise("fig ma", "Figma").kind, "ready");
  assert.deepEqual(dictionary.entryOf({ said: "", written: " Figma " }), { spoken: "Figma", written: "Figma" });
  assert.deepEqual(["empty", "needsWritten", "needsSaid", "isThere", "listens", "changes", "ready"].filter((kind) => dictionary.canAdd({ kind })), ["listens", "changes", "ready"]);
});

test("a missing field is named only once Add was pressed", () => {
  for (const kind of ["empty", "needsWritten", "needsSaid"]) {
    assert.equal(dictionary.hint({ kind }, false), null);
    assert.ok(dictionary.hint({ kind }, true).id);
  }
  assert.equal(dictionary.hint({ kind: "isThere" }, false).id, "terms.isThere");
  assert.equal(dictionary.hint({ kind: "changes", from: "w ".repeat(60) }, false).with.word.length, 48);
  assert.equal(dictionary.hint({ kind: "ready" }, true), null);
});

test("a word stands once with all that is said for it, the newest first", () => {
  const rows = dictionary.rowsOf(TERMS);
  assert.deepEqual(rows.map(({ written }) => written), ["Onest", "Sentry", "Kubernetes"]);
  assert.deepEqual(rows[1].said, ["century", "сентри"]);
  assert.equal(rows[1].parts.length, 2);
  assert.deepEqual([rows[0].said, rows[0].parts], [["Onest"], []]);
});

test("what was just added is on top, and what came back stands where it stood", () => {
  const ids = (more) => dictionary.rowsOf(TERMS, more).map(({ id }) => id);
  assert.deepEqual(ids({ fresh: ["Kubernetes", "gone"] }), ["Kubernetes", "Onest", "Sentry"]);
  assert.deepEqual(ids({ returned: [{ id: "Onest", place: 2 }] }), ["Sentry", "Kubernetes", "Onest"]);
  assert.deepEqual(ids({ returned: [{ id: "Onest", place: 99 }, { id: "gone", place: 0 }] }), ["Sentry", "Kubernetes", "Onest"]);
});

test("a search looks through both sides, without capitals and accents", () => {
  const many = dictionary.rowsOf([...TERMS, { spoken: "cafe", written: "Café Zürich" }, ...Array.from({ length: 30 }, (_, at) => ({ spoken: `heard ${at}`, written: `Word ${at}` }))]);
  const found = (query) => dictionary.matching(many, query).map(({ written }) => written);
  assert.deepEqual(found("COOPER"), ["Kubernetes"]);
  assert.deepEqual(found(" zurich "), ["Café Zürich"]);
  assert.deepEqual(found("nowhere"), []);
  assert.equal(found("").length, many.length);
  // A short list has no search, so nothing hides behind an old one.
  assert.equal(dictionary.matching(dictionary.rowsOf(TERMS), "cooper").length, 3);
});

test("what comes back does not write over what was taught meanwhile", () => {
  const gone = [{ spoken: "century", written: "Sentry" }, { spoken: "fig ma", written: "Figma" }];
  assert.deepEqual(dictionary.missing(gone, [{ spoken: "Century", written: "Centaury" }]), [gone[1]]);
});

test("the café is for a voice that was just read, a model that is there, and a language it writes", () => {
  const visit = { stage: "taught", wasRead: true, canWrite: true, language: "de" };
  assert.ok(voice.canVisitCafe(visit));
  // Taught another day, still reading, still downloading, and Hebrew, which it does not write.
  for (const other of [{ wasRead: false }, { stage: "listening" }, { canWrite: false }, { language: "he" }]) assert.ok(!voice.canVisitCafe({ ...visit, ...other }));
  const under = (without) => voice.withoutVoice({ withVoice: "One might, with less reason than now.", without })?.id;
  assert.equal(under("One might be late."), "cafe.without");
  assert.equal(under(" "), "cafe.nothing");
  assert.equal(under("one might with less reason than now"), undefined, "the same words are not said twice");
  const lesson = voice.fresh({ enrolledSeconds: 0 });
  assert.equal(voice.leadOf("taught", lesson).id, "teach.known");
  assert.equal(voice.leadOf("taught", lesson, { withVoice: "", without: "" }).id, "cafe.lead");
});
