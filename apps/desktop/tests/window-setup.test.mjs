// The first run and the lesson of the own voice in a browser.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-setup.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const inLesson = async (query, more) => {
  const page = await open(`model=ready&${query}`, more);
  await emit(page, "tray-asks", "voice");
  await isOn(page, "voice");
  return page;
};
/** The same window on Windows, where the microphone has a switch of its own. */
const onWindows = async (query) => {
  const page = await open(query);
  await page.goto(page.url().replace("platform=linux", "platform=win11"));
  await page.waitForSelector(".window");
  return page;
};
const stage = (page, name) => page.waitForSelector(`.lesson[data-stage="${name}"]`);
const says = (page, selector, text) => page.waitForFunction(([one, wanted]) => document.querySelector(one)?.textContent.includes(wanted), [selector, text]);
const step = (name) => `.step[data-step="${name}"]`;
const isTicked = (page, name) => page.waitForSelector(`${step(name)} .step-done`);
const stored = (page, key) => page.evaluate((name) => localStorage.getItem(`openramble.${name}`), key);
const focused = (page) => page.evaluate(() => document.activeElement.dataset.does ?? document.activeElement.localName);
const invoke = (page, command, values) => page.evaluate(([name, what]) => window.__TAURI__.core.invoke(name, what), [command, values]);
const heard = (page, event) => emit(page, "voice-lock-teaching", { level: 0.4, enrolledSeconds: 4, requiredSeconds: 12, accepted: false, rejection: null, problem: null, done: false, status: null, ...event });
const TAUGHT = { enabled: true, modelReady: true, profileReady: true, hasProfile: true, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 };

// ---------- the lesson ----------

test("a line is read, the next one comes, and Stop closes the microphone", { skip }, async () => {
  const page = await inLesson("voicelock=off");
  assert.ok(!(await page.isVisible(".record")), "the microphone has one job here");
  const line = await page.textContent(".lesson-line");
  await page.focus(does("start"));
  await page.keyboard.press("Enter");
  await stage(page, "listening");
  assert.equal(await focused(page), "stop");
  await says(page, ".lesson-count", "0 of 12 s");
  await page.waitForFunction(() => document.querySelector(".lesson-line .is-unread").textContent && document.querySelector(".lesson-line span").textContent);
  await says(page, ".lesson-count", "of 12 s");
  await page.waitForFunction((was) => document.querySelector(".lesson-line").textContent !== was, line);
  await page.click(does("stop"));
  await stage(page, "ready");
  assert.equal(await asked(page, "stop_voice_lock_teaching"), 1);
  // It goes on where it stopped.
  await page.click(does("start"));
  await stage(page, "listening");
  assert.match(await page.textContent(".lesson-count"), /^[34] of 12 s$/);
});

test("the microphone never stays open: not behind another page, and not behind a window that was closed", { skip }, async () => {
  const page = await inLesson("voicelock=off");
  const ways = [
    () => page.click(does("leave")),
    () => page.keyboard.press("Escape"),
    () => page.click(does("place-settings")),
    () => emit(page, "window-hidden"),
  ];
  for (const [at, leave] of ways.entries()) {
    if (at) await emit(page, "tray-asks", "voice");
    await isOn(page, "voice");
    await page.click(does("start"));
    await stage(page, "listening");
    await leave();
    await page.waitForFunction((times) => window.__preview.asked.stop_voice_lock_teaching === times, at + 1);
    await page.waitForSelector('.sheet[data-page="voice"]', { state: "detached" });
  }
});

test("a recording whose microphone still opens stands still for the lesson", { skip }, async () => {
  const page = await open("model=ready&voicelock=off&silent=1");
  await page.evaluate(() => {
    window.__preview.holds.library_record = new Promise((done) => (window.opens = done));
  });
  await page.click(does("record"));
  await page.waitForSelector('.record[data-phase="starting"]');
  await emit(page, "tray-asks", "voice");
  await isOn(page, "voice");
  await page.evaluate(() => window.opens());
  await page.waitForFunction(() => window.__preview.with.library_record.action === "pause");
  assert.equal(await page.evaluate(() => import("/window/recorder.js").then(({ recorder }) => recorder.phase)), "paused");
});

test("a known voice stays until the new one is whole", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  await page.click(does("place-settings"));
  await page.click(does("voice"));
  await page.click(does("teach-again"));
  await isOn(page, "voice");
  await page.click(does("start"));
  await stage(page, "listening");
  await says(page, ".lesson-count", "0 of 12 s");
  await page.click(does("leave"));
  assert.ok((await invoke(page, "voice_lock_status")).profileReady);
});

test("when the voice is known it says so, and from then on hears only that voice", { skip }, async () => {
  const page = await inLesson("voicelock=off");
  await page.click(does("start"));
  await stage(page, "listening");
  await heard(page, { accepted: true, enrolledSeconds: 12, done: true, status: TAUGHT });
  await stage(page, "taught");
  assert.match(await page.textContent(".lesson-lead"), /Ramble knows your voice/);
  assert.equal(await focused(page), "done");
  await says(page, "#spoken", "Ramble knows your voice"); // said with the next picture
  await page.click(does("done"));
  await isOn(page, "home");
});

/** Reads the lesson to its end. */
const teach = async (page) => {
  await page.click(does("start"));
  await stage(page, "listening");
  await heard(page, { accepted: true, enrolledSeconds: 12, done: true, status: TAUGHT });
  await stage(page, "taught");
};

test("a voice that was just taught hears itself in a café, and the sound goes with the page", { skip }, async () => {
  const page = await inLesson("voicelock=off");
  await teach(page);
  await page.waitForSelector(".cafe-with");
  assert.match(await page.textContent(".lesson-lead"), /Ramble knows your voice.*café/);
  assert.match(await page.textContent(".cafe-without"), /There was nothing so very remarkable/);
  assert.equal(await asked(page, "lesson_in_a_cafe"), 1);
  assert.equal(await asked(page, "play_dictation"), 0, "no sound by itself");
  assert.equal(await focused(page), "done");
  await page.click(does("play-cafe"));
  await says(page, does("play-cafe"), "Pause");
  assert.equal((await page.evaluate(() => window.__preview.played)).id, "cafe");
  await page.click(does("done"));
  await isOn(page, "home");
  assert.equal(await asked(page, "forget_lesson"), 1);
});

test("where nothing would be written without the voice, the café says so", { skip }, async () => {
  const page = await inLesson("voicelock=off&cafe=nothing");
  await teach(page);
  await says(page, ".cafe-over", "If Ramble didn’t know your voice, it would write nothing.");
  assert.equal(await page.$(".cafe-without"), null);
});

test("without an answer from the café the page stays as it is", { skip }, async () => {
  const page = await inLesson("voicelock=off&cafe=none");
  await teach(page);
  await page.waitForFunction(() => window.__preview.asked.lesson_in_a_cafe === 1);
  assert.equal(await page.$(".cafe-with"), null);
  assert.ok(await page.isVisible(".lesson-line"));
  assert.equal(await page.$(does("play-cafe")), null);
});

test("what is wrong is said over the line and moves nothing", { skip }, async () => {
  const page = await inLesson("voicelock=off", { width: 700, height: 600 });
  await page.click(does("start"));
  await stage(page, "listening");
  await page.evaluate(() => Promise.all(document.querySelector(".lesson .column").getAnimations().map((move) => move.finished)));
  const tops = () => page.$$eval(".lesson-line, .lesson-buttons", (all) => all.map((one) => one.getBoundingClientRect().top));
  const before = await tops();
  for (const [rejection, words] of [["tooQuiet", "closer"], ["tooNoisy", "loud"], ["anotherVoice", "someone else"], ["silence", ""]]) {
    const was = await page.textContent(".lesson-lead");
    await heard(page, { rejection, level: 0 });
    await page.waitForFunction((old) => document.querySelector(".lesson-lead").textContent !== old, was);
    assert.match((await page.textContent(".lesson-lead")).toLowerCase(), new RegExp(words));
    assert.deepEqual(await tops(), before);
  }
  await heard(page, { accepted: true, enrolledSeconds: 4 });
  await says(page, ".lesson-lead", "Read this aloud");
  assert.deepEqual(await tops(), before);
});

test("a voice that cannot be read or saved is said, and can be taught again", { skip }, async () => {
  const page = await inLesson("voicelock=unreadable&teach=fails");
  await page.click(does("start"));
  await stage(page, "stopped");
  assert.match(await page.textContent(".lesson-lead"), /not enough space/);
  assert.ok(await page.isEnabled(does("start")));
});

test("the small model that tells voices apart is asked for once, and its failure is said", { skip }, async () => {
  const page = await inLesson("voicelock=missing");
  await stage(page, "needsModel");
  assert.match(await page.textContent(".lesson-model"), /one small download/);
  await page.click(does("get-model"));
  await page.waitForSelector('.lesson:not([data-stage="needsModel"])');
  await stage(page, "ready");
  assert.equal(await asked(page, "install_speaker_model"), 1);
  const broken = await inLesson("voicelock=missing&broken=1");
  await broken.click(does("get-model"));
  await says(broken, ".lesson-model", "failed");
  assert.equal(await broken.textContent(does("get-model")), "Try again");
});

test("a microphone that is off leads to the settings of Windows, one that is missing can be plugged in", { skip }, async () => {
  const page = await onWindows("model=ready&voicelock=off&microphone=off");
  await emit(page, "tray-asks", "voice");
  await page.click(does("start"));
  await stage(page, "stopped");
  await page.click(does("open-settings"));
  assert.equal(await asked(page, "open_microphone_settings"), 1);
  await emit(page, "window-focus", true);
  await stage(page, "ready");
  const missing = await inLesson("voicelock=off&microphone=missing");
  await missing.click(does("start"));
  await stage(missing, "stopped");
  assert.match(await missing.textContent(".lesson-lead"), /microphone/);
  assert.ok(await missing.isVisible(does("start")));
});

test("a page that waits and is not in front has nothing to draw", { skip }, async () => {
  const page = await inLesson("voicelock=off");
  await emit(page, "window-focus", false);
  await page.waitForTimeout(1500);
  const frames = await page.evaluate(async () => {
    let asked = 0;
    const real = window.requestAnimationFrame;
    window.requestAnimationFrame = (then) => ((asked += 1), real(then));
    await new Promise((done) => setTimeout(done, 400));
    window.requestAnimationFrame = real;
    return asked;
  });
  assert.equal(frames, 0);
});

// ---------- the first run ----------

test("the first run is alone in the window, and its three things tick themselves", { skip }, async () => {
  const page = await open("first=1");
  await isOn(page, "welcome");
  assert.ok(!(await page.isVisible(".side")));
  assert.ok(!(await page.isVisible(".record")));
  await page.keyboard.press("Control+n");
  assert.equal(await asked(page, "start_meeting"), 0, "the keys of the window wait");
  await isTicked(page, "microphone");
  await isTicked(page, "key");
  assert.ok(await page.isDisabled(does("leave")));
  assert.match(await page.textContent(does("download")), /^Download · \d+ MB$/);
  await page.click(does("download"));
  await says(page, `${step("model")} .step-hint`, "%");
  await page.waitForSelector(does("cancel-download"));
  await isTicked(page, "model");
  // Now there is something to try, and a field to try it in.
  await page.waitForSelector(does("practice"));
  assert.ok(await page.isEnabled(does("leave")));
  await page.click(does("leave"));
  await isOn(page, "home");
  assert.equal(await stored(page, "onboardingDone"), "1");
  await emit(page, "window-hidden");
  await emit(page, "window-shown");
  await page.waitForTimeout(50);
  await isOn(page, "home");
});

test("a first dictation lands in the field of the page", { skip }, async () => {
  const page = await open("first=1&model=ready");
  await page.focus(does("leave"));
  await page.keyboard.type("x");
  await emit(page, "take-phase", "listening");
  await says(page, `${step("try")} .step-hint`, "Listening");
  assert.equal(await focused(page), "practice", "its words go where the keyboard is");
  assert.ok(await page.isDisabled(does("leave")), "nobody leaves while words are on their way");
  await emit(page, "take-phase", "writing");
  await page.keyboard.insertText("Can we meet on Wednesday at three?");
  await emit(page, "take-phase", "idle");
  await says(page, `${step("try")} .step-hint`, "That is how it works");
  await isTicked(page, "try");
  await page.click(does("clear"));
  assert.equal(await page.inputValue(does("practice")), "");
  assert.equal(await focused(page), "practice");
  assert.equal(await stored(page, "onboardingDone"), null, "it is over when the person says so");
});

test("words that were typed by hand are no dictation", { skip }, async () => {
  const page = await open("first=1&model=ready");
  await page.fill(does("practice"), "typed");
  await page.waitForTimeout(50);
  assert.equal(await page.$(`${step("try")} .step-done`), null);
});

test("nobody is held: every step can be left out, and it does not come back", { skip }, async () => {
  const page = await open("first=1&microphone=missing");
  await page.click(does("not-now"));
  await isOn(page, "home");
  assert.ok(await page.isVisible(".record"));
  assert.equal(await stored(page, "onboardingDone"), "1");
});

test("a microphone that is off or missing is said with what helps, and looked for again with the window in front", { skip }, async () => {
  const page = await onWindows("first=1&microphone=off");
  await says(page, `${step("microphone")} .step-hint`, "Windows");
  await page.click(does("open-settings"));
  await emit(page, "window-focus", true);
  await isTicked(page, "microphone");
  const missing = await open("first=1&microphone=missing");
  await missing.click(does("ask-microphone"));
  await missing.waitForFunction(() => document.activeElement.dataset.does === "ask-microphone");
  assert.equal(await missing.$(`${step("microphone")} .step-done`), null);
});

test("the key can be another one", { skip }, async () => {
  const page = await open("first=1");
  await page.click(does("key"));
  await page.click(".menu-item >> nth=1");
  await says(page, `${step("key")} .step-hint`, "right Alt");
});

test("where the desktop gives the keys, it is asked for them, and for others", { skip }, async () => {
  const page = await open("first=1&portal=1&model=ready");
  await page.click(`${step("key")} ${does("ask-desktop")}`);
  await isTicked(page, "key");
  await says(page, does("key"), "Ctrl+Super+Space");
  await page.click(does("leave"));
  await isOn(page, "home");
  await page.focus(does("key"));
  await page.keyboard.press("Enter");
  await page.click(does("key-others"));
  await says(page, does("key"), "Pause");
});

test("a session that cannot watch a key says how to get one, and Ramble still records", { skip }, async () => {
  const page = await open("first=1&nokey=1&model=ready");
  await isOn(page, "welcome");
  assert.equal(await page.$$eval(`${step("key")} li`, (all) => all.length), 4);
  assert.ok(!(await page.isVisible(step("try"))));
  await page.click(does("leave"));
  await isOn(page, "home");
});

test("a download that stalls, is cancelled or fails is said, and can begin again", { skip }, async () => {
  const page = await open("first=1");
  await page.click(does("download"));
  await page.click(does("cancel-download"));
  await page.waitForSelector(does("download"));
  assert.equal(await asked(page, "cancel_install"), 1);
  assert.equal(await focused(page), "download", "the keyboard stays with the step");
  const broken = await open("first=1&broken=1");
  await broken.click(does("download"));
  await says(broken, does("download"), "Try again");
  assert.ok((await broken.textContent(`${step("model")} .step-hint`)).length > 10);
  assert.ok(await broken.isEnabled(does("not-now")));
});

test("a stalled download names what it waits for", { skip }, async () => {
  const page = await open("first=1&stall=1");
  await page.click(does("download"));
  await page.waitForFunction((hint) => document.querySelector(hint).textContent.includes("MB"), `${step("model")} .step-hint`, { timeout: 20_000 });
  assert.ok(await page.isVisible(does("cancel-download")));
});

test("the voice can be taught in the middle, and the way back leads to the list", { skip }, async () => {
  const page = await open("first=1&model=ready&voicelock=off");
  await page.fill(does("practice"), "half a sentence");
  await page.click(does("teach"));
  await page.waitForSelector(".lesson");
  await page.click(does("start"));
  await stage(page, "listening");
  await page.keyboard.press("Escape");
  await page.waitForSelector(step("voice"));
  assert.equal(await asked(page, "stop_voice_lock_teaching"), 1);
  assert.equal(await focused(page), "teach");
  assert.equal(await page.inputValue(does("practice")), "half a sentence");
  await page.click(does("teach"));
  await page.click(does("start"));
  await stage(page, "listening");
  await heard(page, { accepted: true, enrolledSeconds: 12, done: true, status: TAUGHT });
  await page.click(does("done"));
  await isTicked(page, "voice");
});

test("a voice taught during the download can go to the café when the model is there", { skip }, async () => {
  const page = await open("first=1&voicelock=off");
  await page.click(does("teach"));
  await teach(page);
  assert.equal(await asked(page, "lesson_in_a_cafe"), 0, "nothing can be written yet");
  await page.click(does("done"));
  await isTicked(page, "voice");
  assert.equal(await page.$(does("visit-cafe")), null);
  await page.click(does("download"));
  await page.click(does("visit-cafe"), { timeout: 20_000 });
  await page.waitForSelector(".cafe-with");
  await page.click(does("done"));
  await page.waitForSelector(step("voice"));
  assert.equal(await asked(page, "forget_lesson"), 0, "it can be opened once more");
  await page.click(does("leave"));
  await isOn(page, "home");
  assert.equal(await asked(page, "forget_lesson"), 1);
});

test("opened again from Settings it leads back there and forgets nothing", { skip }, async () => {
  const page = await open("model=missing");
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  await page.click(does("firstSteps"));
  await isOn(page, "welcome");
  assert.ok(await page.isEnabled(does("leave")), "nothing holds the person");
  await page.keyboard.press("Escape");
  await isOn(page, "settings");
});

test("whoever has dictated is not asked to begin, also when the setup was left half way", { skip }, async () => {
  const page = await open("first=1&said=1&started=1");
  await isOn(page, "home");
  assert.equal(await stored(page, "onboardingDone"), "1");
});

test("a window that is closed in the middle goes on there, and does not once all is here", { skip }, async () => {
  const page = await open("first=1");
  await emit(page, "window-hidden");
  await emit(page, "window-shown");
  await isOn(page, "welcome");
  const ready = await open("first=1&model=ready");
  await emit(ready, "window-hidden");
  await emit(ready, "window-shown");
  await isOn(ready, "home");
});

test("another language does not begin anew", { skip }, async () => {
  const page = await open("first=1&model=ready");
  await page.fill(does("practice"), "words");
  await page.click(does("language"));
  await page.click('.menu-item[lang="he"]');
  await page.waitForFunction(() => document.documentElement.dir === "rtl");
  assert.equal(await page.inputValue(does("practice")), "words");
  assert.equal(await focused(page), "language");
});

test("everything is reached in the smallest window, in long languages", { skip }, async () => {
  for (const query of ["first=1&model=ready", "first=1&portal=1&model=ready", "first=1&nokey=1&microphone=off&notices=notice.slowProcessor"]) {
    for (const language of ["de", "ru", "he"]) {
      const page = await open(`${query}&language=${language}`, { width: 620, height: 560 });
      await isOn(page, "welcome");
      const wrong = await page.evaluate(() => {
        const out = [];
        const host = document.querySelector(".welcome .scroller");
        if (host.scrollWidth > host.clientWidth) out.push("it scrolls sideways");
        for (const node of document.querySelectorAll(".welcome :is(h1, p, .step-name, .step-hint, .pill)")) if (node.scrollWidth > node.clientWidth + 1 && getComputedStyle(node).display !== "inline") out.push(node.textContent);
        for (const one of document.querySelectorAll(".step")) {
          const [words, control] = [".step-words", ".step-control"].map((name) => one.querySelector(name).getBoundingClientRect());
          if (control.width && words.left < control.right && control.left < words.right) out.push(`${one.dataset.step} overlaps`);
        }
        const last = document.querySelector(".way-out").getBoundingClientRect();
        host.scrollTop = host.scrollHeight;
        if (document.querySelector(".way-out").getBoundingClientRect().bottom > host.getBoundingClientRect().bottom + 1) out.push(`the way out is cut at ${last.bottom}`);
        return out;
      });
      assert.deepEqual(wrong, [], `${query} ${language}`);
      await page.context().close();
    }
  }
});
