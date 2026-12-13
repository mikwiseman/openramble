// The first run's rules: node --test apps/desktop/tests/onboarding.test.mjs
//
// Which step the window opens at, which setup task is current, what the one
// button does and why it is dead, which demo a language may show, and what
// the tour lists. The page draws; ui/onboarding.mjs decides, and every
// decision is here, so none is discovered on a live screen.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import {
  STEPS,
  TASKS,
  buttonReason,
  canJump,
  canLeave,
  currentTask,
  demo,
  downloadsOnStart,
  footnote,
  leavesSetupByItself,
  openingStep,
  primary,
  setupAction,
  showsSkip,
  tour,
  trialShows,
  trialSucceeded,
  tryNotices,
} from "../ui/onboarding.mjs";

const english = JSON.parse(readFileSync(new URL("../src-tauri/l10n/en.json", import.meta.url), "utf8"));
const notes = JSON.parse(readFileSync(new URL("../src-tauri/l10n/notes.json", import.meta.url), "utf8"));

/** A computer where everything is in place: the conditions the tests vary. */
const MODEL = { ready: true, previousReady: false, problem: false, downloading: false, downloadBytes: 0 };
const ready = ({ model, ...more } = {}) => ({
  microphone: "ready",
  keyBlocked: false,
  phase: "idle",
  trialSucceeded: false,
  isReplay: false,
  ...more,
  model: { ...MODEL, ...model },
});
// No model yet, 639 MB to fetch; and the same with the fetch running.
const fresh = ({ model, ...more } = {}) => ready({ ...more, model: { ready: false, downloadBytes: 639_000_000, ...model } });
const downloading = ({ model, ...more } = {}) => fresh({ ...more, model: { downloading: true, ...model } });

test("five steps, one idea each, and three setup tasks in the order they depend on each other", () => {
  assert.deepEqual(STEPS, ["welcome", "setup", "try", "tour", "ready"]);
  assert.deepEqual(TASKS, ["microphone", "key", "model"]);
});

test("a first run opens at the welcome, and a run that got past it resumes at setup", () => {
  assert.equal(openingStep({ started: false }), "welcome");
  // Signed out for an X11 session, or quit mid-download: the welcome is not played again.
  assert.equal(openingStep({ started: true }), "setup");
});

test("setup asks one thing at a time: the microphone, then the key, then the speech model", () => {
  assert.equal(currentTask(fresh({ microphone: "off", keyBlocked: true })), "microphone");
  assert.equal(currentTask(fresh({ microphone: null })), "microphone");
  assert.equal(currentTask(fresh({ keyBlocked: true })), "key");
  assert.equal(currentTask(fresh()), "model");
  assert.equal(currentTask(downloading()), "model");
  assert.equal(currentTask(ready()), null);
  // Voice v2 still dictates while v3 downloads: nothing waits for it.
  assert.equal(currentTask(fresh({ model: { previousReady: true, downloading: true } })), null);
});

test("the setup button is the task in hand", () => {
  assert.equal(setupAction(fresh({ microphone: "off" })), "openMicrophoneSettings");
  assert.equal(setupAction(fresh({ microphone: "missing" })), "checkMicrophone");
  // Not asked yet: nothing to press while the answer is on its way.
  assert.equal(setupAction(fresh({ microphone: null })), "wait");
  // Nothing in the app fixes the key: the person signs in again.
  assert.equal(setupAction(fresh({ keyBlocked: true })), "wait");
  assert.equal(setupAction(fresh()), "download");
  assert.equal(setupAction(fresh({ model: { problem: true } })), "retry");
  assert.equal(setupAction(downloading()), "wait");
  assert.equal(setupAction(ready()), "next");
});

test("the button says what it does, and what it costs", () => {
  assert.deepEqual(primary("welcome", fresh()), { id: "wizard.downloadSize", size: 639_000_000 });
  assert.deepEqual(primary("welcome", downloading()), { id: "wizard.getStarted" });
  assert.deepEqual(primary("welcome", ready()), { id: "wizard.getStarted" });
  assert.deepEqual(primary("setup", fresh({ microphone: "off" })), { id: "setup.openSettings" });
  assert.deepEqual(primary("setup", fresh({ microphone: "missing" })), { id: "voice.retry" });
  assert.deepEqual(primary("setup", fresh()), { id: "wizard.downloadSize", size: 639_000_000 });
  assert.deepEqual(primary("setup", fresh({ model: { problem: true } })), { id: "voice.retry" });
  assert.deepEqual(primary("setup", downloading()), { id: "wizard.continue" });
  assert.deepEqual(primary("setup", ready()), { id: "wizard.continue" });
  assert.deepEqual(primary("try", ready()), { id: "wizard.continue" });
  assert.deepEqual(primary("tour", ready()), { id: "wizard.continue" });
  assert.deepEqual(primary("ready", ready()), { id: "wizard.done" });
});

test("a session without a dictation key explains the limit before offering a download", () => {
  const wayland = fresh({ keyBlocked: true });
  assert.equal(downloadsOnStart(wayland), false);
  assert.deepEqual(primary("welcome", wayland), { id: "wizard.continue" });
  assert.equal(footnote("welcome", wayland), null);
  assert.deepEqual(primary("welcome", fresh()), { id: "wizard.downloadSize", size: wayland.model.downloadBytes });
});

test("the welcome's button starts the download, which then runs under the next screens", () => {
  assert.equal(downloadsOnStart(fresh()), true);
  // A model that cannot be fetched, a running download, or one in place: nothing to start.
  assert.equal(downloadsOnStart(fresh({ model: { downloadBytes: 0 } })), false);
  assert.equal(downloadsOnStart(downloading()), false);
  assert.equal(downloadsOnStart(ready()), false);
  // Voice v2 in place and v3 on offer: the welcome fetches v3.
  assert.equal(downloadsOnStart(fresh({ model: { previousReady: true } })), true);
});

test("a dead button always says why, and only a dead one does", () => {
  // Setup's button is alive whenever the person can do something.
  assert.equal(buttonReason("setup", fresh({ microphone: "off" })), null);
  assert.equal(buttonReason("setup", fresh({ microphone: "missing" })), null);
  assert.equal(buttonReason("setup", fresh()), null);
  assert.equal(buttonReason("setup", ready()), null);
  // Dead only while work is in motion, or while the fix is outside the app.
  assert.equal(buttonReason("setup", downloading()), "setup.modelWaits");
  assert.equal(buttonReason("setup", fresh({ keyBlocked: true })), "setup.keyWaits");
  // The try-out waits for words, unless the person is only looking again.
  assert.equal(buttonReason("try", ready()), "wizard.sayFirst");
  assert.equal(buttonReason("try", ready({ trialSucceeded: true })), null);
  assert.equal(buttonReason("try", ready({ isReplay: true })), null);
  for (const step of ["welcome", "tour", "ready"]) assert.equal(buttonReason(step, fresh()), null);
  // A take in motion outranks everything: it is the one thing to wait for.
  for (const step of STEPS) {
    assert.equal(buttonReason(step, ready({ phase: "listening" })), "wizard.busy");
    assert.equal(buttonReason(step, ready({ phase: "writing" })), "wizard.busy");
  }
});

test("the line under the button: why it is dead, or what pressing it costs", () => {
  assert.equal(footnote("welcome", fresh()), "wizard.downloadNote");
  assert.equal(footnote("welcome", ready()), null);
  assert.equal(footnote("setup", downloading()), "setup.modelWaits");
  assert.equal(footnote("try", ready()), "wizard.sayFirst");
  assert.equal(footnote("tour", ready()), null);
});

test("Skip is offered on the try-out only, until words land, and never on a replay", () => {
  assert.equal(showsSkip("try", ready()), true);
  assert.equal(showsSkip("try", ready({ trialSucceeded: true })), false);
  assert.equal(showsSkip("try", ready({ isReplay: true })), false);
  for (const step of ["welcome", "setup", "tour", "ready"]) assert.equal(showsSkip(step, ready()), false);
});

test("setup moves on by itself only when it completes under the person's eyes", () => {
  assert.equal(leavesSetupByItself({ step: "setup", wasComplete: false, isComplete: true, isReplay: false }), true);
  assert.equal(leavesSetupByItself({ step: "setup", wasComplete: false, isComplete: true, isReplay: true }), false);
  assert.equal(leavesSetupByItself({ step: "setup", wasComplete: true, isComplete: true, isReplay: false }), false);
  assert.equal(leavesSetupByItself({ step: "try", wasComplete: false, isComplete: true, isReplay: false }), false);
  assert.equal(leavesSetupByItself({ step: "setup", wasComplete: false, isComplete: false, isReplay: false }), false);
});

test("leaving a step: setup when it is done, the try-out when words landed or were skipped", () => {
  assert.equal(canLeave("welcome", fresh()), true);
  assert.equal(canLeave("setup", downloading()), false);
  assert.equal(canLeave("setup", fresh({ keyBlocked: true })), false);
  assert.equal(canLeave("setup", ready()), true);
  assert.equal(canLeave("try", ready()), false);
  assert.equal(canLeave("try", ready({ trialSucceeded: true })), true);
  assert.equal(canLeave("tour", ready()), true);
  assert.equal(canLeave("setup", ready({ phase: "listening" })), false);
});

test("the progress blocks jump back freely and forward only over open steps", () => {
  assert.equal(canJump("try", "welcome", ready()), true);
  assert.equal(canJump("welcome", "welcome", ready()), false);
  assert.equal(canJump("welcome", "setup", downloading()), true);
  assert.equal(canJump("welcome", "try", downloading()), false);
  assert.equal(canJump("welcome", "try", ready()), true);
  assert.equal(canJump("welcome", "tour", ready()), false);
  assert.equal(canJump("welcome", "tour", ready({ trialSucceeded: true })), true);
  // Not while a take runs, not even back.
  assert.equal(canJump("try", "welcome", ready({ phase: "writing" })), false);
  // A replay is for looking: every step is open.
  assert.equal(canJump("welcome", "ready", downloading({ isReplay: true, keyBlocked: true })), true);
});

test("the try-out succeeds when a real take left words in the field", () => {
  assert.equal(trialSucceeded({ heardTake: true, text: "Let's meet Wednesday." }), true);
  // Typed by hand: no take was heard.
  assert.equal(trialSucceeded({ heardTake: false, text: "typed by hand" }), false);
  assert.equal(trialSucceeded({ heardTake: true, text: "  \n" }), false);
});

test("the try-out pad shows the take live, then that it worked", () => {
  assert.deepEqual(trialShows({ phase: "idle", succeeded: false }), { sign: null, label: "try.label" });
  assert.deepEqual(trialShows({ phase: "listening", succeeded: false }), { sign: "listening", label: "take.listening" });
  assert.deepEqual(trialShows({ phase: "writing", succeeded: false }), { sign: "writing", label: "take.writing" });
  assert.deepEqual(trialShows({ phase: "idle", succeeded: true }), { sign: "done", label: "try.works" });
  // Live state outranks the earlier success: a second take shows as one.
  assert.deepEqual(trialShows({ phase: "listening", succeeded: true }), { sign: "listening", label: "take.listening" });
  assert.deepEqual(trialShows({ phase: "noMicrophone", succeeded: false }), { sign: "need", label: "take.noMicrophone" });
  assert.deepEqual(trialShows({ phase: "microphonePermission", succeeded: false }), { sign: "need", label: "take.microphonePermission" });
  assert.deepEqual(trialShows({ phase: "waiting", succeeded: false }), { sign: "need", label: "take.notPasted" });
});

test("what this computer does differently is said on the try-out; the blocked key is setup's", () => {
  assert.deepEqual(tryNotices(["notice.noKey"]), []);
  assert.deepEqual(tryNotices(["notice.clipboardOnly", "notice.slowProcessor"]), ["notice.clipboardOnly", "notice.slowProcessor"]);
  assert.deepEqual(tryNotices([]), []);
});

// ---------- the honest demo ----------

test("only English and Russian show clean-up, because only their speech is cleaned up", () => {
  assert.deepEqual(demo("en"), {
    cleansUp: true,
    spoken: "said.demo.en",
    typed: "typed.demo.en",
    note: "demo.cleanupNote.en",
    suggestion: "said.cleanup.en",
  });
  assert.deepEqual(demo("ru"), {
    cleansUp: true,
    spoken: "said.demo.ru",
    typed: "typed.demo.ru",
    note: "demo.cleanupNote.ru",
    suggestion: "said.cleanup.ru",
  });
  for (const language of ["de", "el", "uk", "mt", "he"]) {
    assert.deepEqual(demo(language), {
      cleansUp: false,
      spoken: "demo.spoken",
      typed: "try.sentencePhrase",
      note: "try.sentenceNote",
      suggestion: "try.sentencePhrase",
    });
  }
});

test("Hebrew is never promised: its demo is the plain example, left in English", () => {
  // The plain example is a phrase a person says aloud, so its notes keep it
  // in English for Hebrew, and the Hebrew table does.
  const hebrew = JSON.parse(readFileSync(new URL("../src-tauri/l10n/he.json", import.meta.url), "utf8"));
  assert.match(notes["demo.spoken"], /Hebrew: leave it in English/);
  assert.match(notes["try.sentencePhrase"], /Hebrew: leave it in English/);
  assert.equal(hebrew["try.sentencePhrase"] ?? english["try.sentencePhrase"], english["try.sentencePhrase"]);
  if ("demo.spoken" in hebrew) assert.equal(hebrew["demo.spoken"], english["demo.spoken"]);
});

test("the spoken demo is speech: no capitals and no punctuation the model would add", () => {
  assert.equal(english["demo.spoken"], english["try.sentencePhrase"].toLowerCase().replace(/[?.!]$/, ""));
});

// ---------- the tour ----------

test("the tour shows each ability the desktop app has, once", () => {
  const ids = tour("en").map((topic) => topic.id);
  assert.deepEqual(ids, ["cleanup", "waiting", "clipboard", "words", "developer", "languages", "history"]);
  assert.equal(new Set(ids).size, ids.length);
  // No ability that exists only on the Mac: hands-free, editing by voice,
  // recording calls or the screen, files.
  for (const topic of tour("en")) assert.doesNotMatch(english[topic.text], /hands-free|Apple|meeting|record your screen|file into/i);
});

test("the clean-up topic follows the demo's language rule", () => {
  const cleanup = (language) => tour(language).find((topic) => topic.id === "cleanup");
  assert.deepEqual([cleanup("en").title, cleanup("en").text], ["tour.messy.en", "tour.messyText.en"]);
  assert.deepEqual([cleanup("ru").title, cleanup("ru").text], ["tour.messy.ru", "tour.messyText.ru"]);
  for (const language of ["de", "he"]) {
    assert.deepEqual([cleanup(language).title, cleanup(language).text], ["tour.punctuation", "tour.punctuationText"]);
  }
});

test("every string the first run can name is in the English table", () => {
  const named = new Set();
  const conditions = [
    fresh(), fresh({ microphone: "off" }), fresh({ microphone: "missing" }), fresh({ microphone: null }),
    fresh({ keyBlocked: true }), downloading(), fresh({ model: { problem: true } }), ready(),
    ready({ trialSucceeded: true }), ready({ phase: "listening" }), ready({ isReplay: true }),
  ];
  for (const step of STEPS) {
    for (const c of conditions) {
      named.add(primary(step, c).id);
      const reason = footnote(step, c);
      if (reason) named.add(reason);
    }
  }
  for (const language of ["en", "ru", "de", "he"]) {
    for (const id of Object.values(demo(language))) if (typeof id === "string") named.add(id);
    for (const topic of tour(language)) {
      named.add(topic.title);
      named.add(topic.text);
      for (const id of Object.values(topic.values ?? {})) named.add(id);
    }
  }
  for (const phase of ["idle", "listening", "writing", "noMicrophone", "microphonePermission", "waiting"]) {
    named.add(trialShows({ phase, succeeded: false }).label);
  }
  named.add(trialShows({ phase: "idle", succeeded: true }).label);
  const holes = [...named].filter((id) => !(id in english));
  assert.deepEqual(holes, []);
});

test("what only English or Russian speech says is kept, never translated", () => {
  for (const id of ["said.demo.en", "typed.demo.en", "said.demo.ru", "typed.demo.ru", "demo.cleanupNote.en", "demo.cleanupNote.ru", "tour.messy.en", "tour.messy.ru", "tour.messyText.en", "tour.messyText.ru"]) {
    assert.equal(notes[id], "KEEP", id);
  }
});
