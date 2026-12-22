// The first run's rules: node --test apps/desktop/tests/onboarding.test.mjs
//
// Three screens, one idea each: Welcome, Your voice, Try it.
// The page draws; ui/onboarding.mjs decides, and every decision is here,
// so none is discovered on a live screen.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import {
  STEPS,
  buttonReason,
  canJump,
  downloadLine,
  downloadsOnStart,
  footnote,
  modelUsable,
  openingStep,
  primary,
  stepNumber,
  trialShows,
  trialSucceeded,
  tryNotices,
  welcomeMicrophoneIssue,
} from "../ui/onboarding.mjs";

const english = JSON.parse(readFileSync(new URL("../src-tauri/l10n/en.json", import.meta.url), "utf8"));
const speechManifest = JSON.parse(readFileSync(new URL("../src-tauri/model-manifest.json", import.meta.url), "utf8"));
const speakerManifest = JSON.parse(readFileSync(new URL("../src-tauri/speaker-model-manifest.json", import.meta.url), "utf8"));
const MANIFEST_TOTAL_BYTES =
  speechManifest.files.reduce((sum, f) => sum + f.byteCount, 0) +
  speakerManifest.files.reduce((sum, f) => sum + f.byteCount, 0);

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
const fresh = ({ model, ...more } = {}) =>
  ready({ ...more, model: { ready: false, downloadBytes: MANIFEST_TOTAL_BYTES, ...model } });
const downloading = ({ model, ...more } = {}) => fresh({ ...more, model: { downloading: true, ...model } });

test("three steps, one idea each: welcome, voice, try", () => {
  assert.deepEqual(STEPS, ["welcome", "voice", "try"]);
  assert.equal(stepNumber("welcome"), 1);
  assert.equal(stepNumber("voice"), 2);
  assert.equal(stepNumber("try"), 3);
});

test("relaunch resumes on the exact saved screen", () => {
  assert.equal(openingStep({}), "welcome");
  assert.equal(openingStep({ savedStep: "welcome" }), "welcome");
  assert.equal(openingStep({ savedStep: "voice" }), "voice");
  assert.equal(openingStep({ savedStep: "try" }), "try");
  assert.equal(openingStep({ savedStep: "unknown", started: true }), "voice");
  assert.equal(openingStep({ savedStep: "unknown", started: false }), "welcome");
});

test("screen 1 starts both downloads unless blocked or already ready", () => {
  assert.equal(downloadsOnStart(fresh()), true);
  assert.equal(downloadsOnStart(fresh({ keyBlocked: true })), false);
  assert.equal(downloadsOnStart(fresh({ model: { downloadBytes: 0 } })), false);
  assert.equal(downloadsOnStart(downloading()), false);
  assert.equal(downloadsOnStart(ready()), false);
  assert.equal(downloadsOnStart(fresh({ model: { previousReady: true } })), true);
});

test("screen 1 checks the microphone silently and surfaces fixes inline", () => {
  assert.equal(welcomeMicrophoneIssue(fresh()), null);
  assert.equal(welcomeMicrophoneIssue(fresh({ microphone: "off" })), "off");
  assert.equal(welcomeMicrophoneIssue(fresh({ microphone: "missing" })), "missing");

  assert.deepEqual(primary("welcome", fresh()), { id: "wizard.getStarted" });
  assert.deepEqual(primary("welcome", fresh({ microphone: "off" })), { id: "setup.openSettings" });
  assert.deepEqual(primary("welcome", fresh({ microphone: "missing" })), { id: "voice.retry" });
  assert.deepEqual(primary("voice", fresh()), { id: "teach.start" });
  assert.deepEqual(primary("try", ready()), { id: "wizard.done" });
});

test("screen 1 footnote names the combined manifest size under Get started", () => {
  assert.deepEqual(footnote("welcome", fresh()), { id: "wizard.downloadNote", size: MANIFEST_TOTAL_BYTES });
  assert.equal(footnote("welcome", ready()), null);
  assert.equal(footnote("welcome", fresh({ microphone: "off" })), null);
  assert.equal(footnote("voice", fresh()), null);
  assert.equal(footnote("try", fresh()), null);
});

test("download status is one quiet line on every screen and shows retry on failure", () => {
  assert.deepEqual(downloadLine(downloading()), { kind: "downloading", id: "voice.downloading" });
  assert.deepEqual(downloadLine(fresh({ model: { problem: true } })), { kind: "problem", id: "voice.retry" });
  assert.equal(downloadLine(ready()), null, "all is well, so nothing is said");
  assert.equal(downloadLine(fresh(), "welcome"), null, "Get started downloads it");
  // Ramble was closed in the middle of the download, or the download was cancelled.
  for (const step of ["voice", "try"]) {
    assert.deepEqual(downloadLine(fresh(), step), { kind: "missing", id: "voice.download" });
    assert.equal(downloadLine(fresh({ keyBlocked: true }), step), null);
    assert.equal(downloadLine(fresh({ model: { previousReady: true } }), step), null);
  }
  assert.equal(modelUsable(fresh({ model: { previousReady: true } }).model), true);
});

test("navigation allows moving back and forward freely except while dictating", () => {
  assert.equal(canJump("voice", "welcome", downloading()), true);
  assert.equal(canJump("try", "voice", downloading()), true);
  assert.equal(canJump("welcome", "voice", fresh()), true);
  assert.equal(canJump("voice", "try", fresh()), true);
  assert.equal(canJump("try", "try", ready()), false);
  for (const step of STEPS) {
    assert.equal(buttonReason(step, ready({ phase: "listening" })), "wizard.busy");
    assert.equal(buttonReason(step, ready({ phase: "writing" })), "wizard.busy");
    assert.equal(canJump(step, step === "welcome" ? "voice" : "welcome", ready({ phase: "listening" })), false);
  }
});

test("the try-out succeeds only when a real dictation left words in the field", () => {
  assert.equal(trialSucceeded({ heardTake: true, text: "Can we meet on Wednesday at three?" }), true);
  assert.equal(trialSucceeded({ heardTake: false, text: "typed by hand" }), false);
  assert.equal(trialSucceeded({ heardTake: true, text: "  \n" }), false);
});

test("the try-out pad shows live state first, then Done", () => {
  assert.deepEqual(trialShows({ phase: "idle", succeeded: false }), { sign: null, label: "try.label" });
  assert.deepEqual(trialShows({ phase: "listening", succeeded: false }), { sign: "listening", label: "take.listening" });
  assert.deepEqual(trialShows({ phase: "writing", succeeded: false }), { sign: "writing", label: "take.writing" });
  assert.deepEqual(trialShows({ phase: "idle", succeeded: true }), { sign: "done", label: "ready.title" });
  assert.deepEqual(trialShows({ phase: "listening", succeeded: true }), { sign: "listening", label: "take.listening" });
  assert.deepEqual(trialShows({ phase: "noMicrophone", succeeded: false }), { sign: "need", label: "take.noMicrophone" });
  assert.deepEqual(trialShows({ phase: "microphonePermission", succeeded: false }), { sign: "need", label: "take.microphonePermission" });
  assert.deepEqual(trialShows({ phase: "waiting", succeeded: false }), { sign: "need", label: "take.notPasted" });
});

test("Wayland noKey is rendered in its own panel; other notices remain in the list", () => {
  assert.deepEqual(tryNotices(["notice.noKey"]), []);
  assert.deepEqual(tryNotices(["notice.clipboardOnly", "notice.slowProcessor"]), ["notice.clipboardOnly", "notice.slowProcessor"]);
  assert.deepEqual(tryNotices(["notice.historyDamaged"]), [], "that is said in History");
});

test("every string the first run names is in the English table", () => {
  const named = new Set();
  const conditions = [
    fresh(), fresh({ microphone: "off" }), fresh({ microphone: "missing" }),
    fresh({ keyBlocked: true }), downloading(), fresh({ model: { problem: true } }), ready(),
    ready({ trialSucceeded: true }), ready({ phase: "listening" }), ready({ isReplay: true }),
  ];
  for (const step of STEPS) {
    for (const c of conditions) {
      named.add(primary(step, c).id);
      const reason = buttonReason(step, c);
      if (reason) named.add(reason);
      const foot = footnote(step, c);
      if (foot) named.add(foot.id);
      const dl = downloadLine(c);
      if (dl) named.add(dl.id);
    }
  }
  for (const phase of ["idle", "listening", "writing", "noMicrophone", "microphonePermission", "waiting"]) {
    named.add(trialShows({ phase, succeeded: false }).label);
  }
  named.add(trialShows({ phase: "idle", succeeded: true }).label);
  const holes = [...named].filter((id) => !(id in english));
  assert.deepEqual(holes, []);
});
