// What Settings decides, without a page: `node --test apps/desktop/tests/settings-rules.test.mjs`

import assert from "node:assert/strict";
import { test } from "node:test";
import { SETTINGS } from "../ui/window/settings-list.mjs";
import {
  aboutFiles, asksBefore, canChangeWhoIsHeard, devicesPlan, hebrewChoices, isHere, keyNotice, limits, modelAction, modelState, readGroup, spaced, voiceState,
} from "../ui/window/settings-rules.mjs";

const linux = { os: "linux", win11: false, canPauseMedia: true, canTurnDownSound: true, tray: true };
const here = (platform, notices = []) => SETTINGS.map(({ id }) => id).filter((id) => isHere(id, { platform, notices }));
const missing = (platform, notices) => SETTINGS.map(({ id }) => id).filter((id) => !here(platform, notices).includes(id));

test("a computer has the rows that do something on it", () => {
  assert.equal(isHere("hebrew", { model: { hebrewReady: true } }), true);
  assert.equal(isHere("hebrew", { model: {}, preferences: { hebrew: "always" } }), true, "it can be turned off again");
  const second = ["checksWordsTwice", "cleansOtherVoices", "secondEarRu", "secondEarEn"];
  assert.deepEqual(missing(linux), ["hebrew", ...second, "solid", "limits", "quit"]);
  assert.deepEqual(missing({ ...linux, canPauseMedia: false, canTurnDownSound: false, tray: false }, ["notice.slowProcessor"]), ["hebrew", "quieterSound", ...second, "pauseMusic", "solid"]);
  assert.deepEqual(missing({ ...linux, os: "windows", win11: true, canPauseMedia: false }), ["hebrew", ...second, "pauseMusic", "limits", "quit"]);
  const model = { secondEars: [{ language: "en", ready: true }], cleanerReady: true };
  assert.deepEqual(second.filter((id) => isHere(id, { model })), ["checksWordsTwice", "cleansOtherVoices", "secondEarEn"]);
  assert.equal(isHere("cleansOtherVoices", { model: { cleanerReady: false } }), false, "cleaner row stays hidden when no cleaner file lies beside the model");
  assert.ok(missing({ ...linux, os: "windows" }).includes("solid"), "Windows 10 is never see-through");
  assert.ok(missing(linux, ["notice.historyDamaged"]).includes("limits"), "a damaged file is no limit of the computer");
});

test("Hebrew choices offer only modes whose files are present, plus Never and the current choice", () => {
  assert.deepEqual(hebrewChoices({}, "off"), ["off"]);
  assert.deepEqual(hebrewChoices({}, "always"), ["off", "always"]);
  assert.deepEqual(hebrewChoices({}, "automatic"), ["off", "automatic"]);
  assert.deepEqual(hebrewChoices({ hebrewReady: false, hebrewHears: true }, "automatic"), ["off", "automatic"]);
  assert.deepEqual(hebrewChoices({ hebrewReady: true, hebrewHears: false }, "off"), ["off", "always"]);
  assert.deepEqual(hebrewChoices({ hebrewReady: true, hebrewHears: false }, "automatic"), ["off", "automatic", "always"]);
  assert.deepEqual(hebrewChoices({ hebrewReady: true, hebrewHears: true }, "off"), ["off", "automatic", "always"]);
});

test("what happened to a file stands apart from what the computer cannot do", () => {
  const notices = ["notice.toggleOnly", "notice.devicesDamaged", "notice.slowProcessor", "notice.filesClosed"];
  assert.deepEqual(aboutFiles(notices), ["notice.filesClosed", "notice.devicesDamaged"]);
  assert.deepEqual(limits(notices), ["notice.toggleOnly", "notice.slowProcessor"]);
});

test("the tabs show the group that is read", () => {
  assert.equal(readGroup([90, 400, 520, 900], 60, false), 0, "nothing was scrolled");
  assert.equal(readGroup([-10, 400, 520, 900], 60, false), 0);
  assert.equal(readGroup([-600, -100, 60, 500], 60, false), 2);
  assert.equal(readGroup([-600, -100, 60, 500], 60, true), 3, "the last group is short, and the page ends");
  assert.equal(readGroup([90, 200, 300, 400], 60, true), 0, "a page that fits whole");
});

test("under the key stands what is true of it", () => {
  assert.equal(keyNotice([]), "dictating.handsFree");
  assert.equal(keyNotice(["notice.slowProcessor", "notice.toggleOnly"]), "notice.toggleOnly");
  assert.equal(keyNotice(["notice.toggleOnly", "notice.keyStopped"]), "notice.keyStopped");
});

test("who is heard is not changed in the middle of a dictation", () => {
  assert.deepEqual(["idle", "listening", "writing", "waiting"].map(canChangeWhoIsHeard), [true, false, false, true]);
});

test("the own voice is known, learned, missing something, or nothing", () => {
  const lock = { enabled: false, modelReady: true, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0 };
  const state = (more, { isComing = false, isModelWanted = true } = {}) => voiceState({ ...lock, ...more }, { isComing, isModelWanted });
  assert.equal(state({}), "nothing");
  assert.equal(state({ enrolledSeconds: 0.4 }), "nothing");
  assert.equal(state({ enrolledSeconds: 4 }), "learning");
  assert.equal(state({ enabled: true }), "learning");
  assert.equal(state({ enabled: true, profileReady: true, hasProfile: true }), "known");
  assert.equal(state({ profileReady: true, hasProfile: true }), "known", "it is off, and the voice is kept");
  assert.equal(state({ unreadable: true, hasProfile: true, enabled: true }), "unreadable");
  assert.equal(state({ modelReady: false }), "missing");
  assert.equal(state({ modelReady: false }, { isComing: true }), "coming");
  // It comes with the speech model, so without that one there is nothing to say.
  assert.equal(state({ modelReady: false }, { isModelWanted: false }), "nothing");
  assert.equal(state({ modelReady: false, hasProfile: true, profileReady: true }, { isModelWanted: false }), "missing");
});

test("a shorter time asks first when it takes something away", () => {
  const now = 1_800_000_000;
  const day = 86_400;
  const rows = [{ at: now - 60 }, { at: now - 10 * day }];
  assert.equal(asksBefore("30d", "forever", rows, now), false);
  assert.equal(asksBefore("7d", "forever", rows, now), true);
  assert.equal(asksBefore("24h", "7d", rows, now), true);
  assert.equal(asksBefore("never", "forever", rows, now), true);
  assert.equal(asksBefore("never", "forever", [], now), false);
  assert.equal(asksBefore("forever", "7d", rows, now), false);
  assert.equal(asksBefore("7d", "7d", rows, now), false);
  assert.equal(asksBefore("7d", "never", [{ at: now - 10 * day, held: true }], now), false, "it goes when Ramble quits anyway");
});

test("the speech model is there, on its way, or has a button", () => {
  const model = { ready: false, previousReady: false, problem: false };
  const both = (more, download = null) => {
    const state = modelState({ ...model, ...more }, download);
    return [state, modelAction(state)];
  };
  assert.deepEqual(both({}), ["missing", "voice.download"]);
  assert.deepEqual(both({ previousReady: true }), ["newer", "voice.downloadNew"]);
  assert.deepEqual(both({ previousReady: true, problem: true }), ["problem", "voice.retry"]);
  assert.deepEqual(both({ ready: true }), ["ready", null]);
  assert.deepEqual(both({ problem: true }, { received: 1, total: 2 }), ["coming", null]);
});

test("adding a device goes from those near to six digits", () => {
  const view = { devices: [{ id: "mac" }], adding: false, nearby: [], asking: null };
  assert.deepEqual(devicesPlan(view), { step: "resting", rows: view.devices });
  const nearby = [{ id: "near" }];
  assert.deepEqual(devicesPlan({ ...view, adding: true, nearby }), { step: "looking", rows: nearby });
  assert.equal(devicesPlan({ ...view, adding: true, nearby, asking: { waits: false } }).step, "comparing");
  assert.deepEqual(devicesPlan({ ...view, adding: true, nearby, asking: { waits: true } }), { step: "waiting", rows: [] });
  assert.equal(spaced("482913"), "482 913");
});
