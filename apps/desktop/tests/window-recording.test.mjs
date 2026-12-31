// The page of a recording, and the page of one that runs now.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-recording.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const WEEKLY = "6F9619FF-8B86-4011-B42D-00C04FC964FF";
/** The part of the page, and not of the list or the Record button, that `data-does` names. */
const at = (name) => `.sheet ${does(name)}`;
const text = (page, selector) => page.$eval(selector, (node) => node.textContent);
const shows = (page, selector, wanted) => page.waitForFunction(([where, what]) => document.querySelector(where)?.textContent === what, [selector, wanted]);
const isGone = (page, selector) => page.waitForSelector(selector, { state: "detached" });
const count = async (page, selector) => (await page.$$(selector)).length;
const hasKeyboard = (page, selector) => page.$eval(selector, (node) => node === document.activeElement);
/** What the page sent with the last `command`. */
const sent = (page, command) => page.evaluate((name) => window.__preview.with[name] ?? null, command);
const isSent = (page, command) => page.waitForFunction((name) => name in window.__preview.with, command);
/** The app cannot do `command` until it is let. */
const refuses = (page, command, detail = "Access is denied. (os error 5)") =>
  page.evaluate(([name, why]) => {
    const refusal = Promise.reject({ id: "error.meeting", with: { detail: why } });
    refusal.catch(() => {});
    window.__preview.holds[name] = refusal;
  }, [command, detail]);
const lets = (page, command) => page.evaluate((name) => delete window.__preview.holds[name], command);
/** Clicks the word of turn `turn`, as a hand would. */
async function pressWord(page, turn, word) {
  const place = await page.evaluate(([one, wanted]) => {
    const node = document.querySelectorAll(".turn-words")[one].firstChild;
    const from = node.data.indexOf(wanted);
    const range = document.createRange();
    range.setStart(node, from);
    range.setEnd(node, from + wanted.length);
    const { left, top, width, height } = range.getBoundingClientRect();
    return { x: left + width / 2, y: top + height / 2 };
  }, [turn, word]);
  await page.mouse.click(place.x, place.y);
}
const recording = async (query, more) => {
  const page = await open(`model=ready&${query}`, more);
  await openRow(page, query.includes("hour=") ? "hour" : WEEKLY);
  await isOn(page, "recording");
  return page;
};
const menu = async (page, item) => {
  await page.click('.recording-acts [aria-haspopup="menu"]');
  await page.click(does(item));
};

// ---------- a recording ----------

test("a recording shows who said what, and when", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  assert.deepEqual(await page.$$eval(".turn", (all) => all.map((one) => [...one.children].map((part) => part.textContent))), [
    ["0:04", "You", "Let’s ship offline meetings for Windows and Linux today."],
    ["0:12", "Them", "Sounds great, both tracks stay local on disk."],
  ]);
  // Without a name its date is its name, and is not said twice.
  assert.match(await text(page, "h1"), /^Dec 10, 2026/);
  assert.equal(await text(page, ".said-over"), "3 min");
  assert.equal(await count(page, ".recording-tabs .tab"), 0, "nothing was marked, so there is one way to read it");
  await page.waitForSelector(".foot canvas");
});

test("a click on a word or a time plays from there, and marks who speaks", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  await pressWord(page, 1, "disk");
  const word = (await sent(page, "play_recording")).from;
  assert.ok(word > 18 && word < 21, `the last word of 12...21, and not ${word}`);
  await page.waitForSelector('.turn.is-now[data-at="1"]');
  await page.click(at("turn-0"));
  assert.equal((await sent(page, "play_recording")).from, 4);
  await page.waitForSelector('.turn.is-now[data-at="0"][aria-current="true"]');
  assert.equal(await count(page, ".is-now"), 1);
  // Space stops it, and it stays marked where it is.
  await page.focus(".page.recording");
  await page.keyboard.press("Space");
  await page.waitForFunction(() => window.__preview.sounds === false);
  assert.equal(await count(page, ".is-now"), 1);
});

test("marking words is not a wish to hear them, and copies them privately", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  const box = await (await page.$(".turn-words")).boundingBox();
  await page.mouse.move(box.x + 4, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + 160, box.y + box.height / 2, { steps: 4 });
  await page.mouse.up();
  assert.equal(await sent(page, "play_recording"), null);
  await page.keyboard.press("Control+c");
  await isSent(page, "copy_history_text");
  assert.match((await sent(page, "copy_history_text")).text, /^(Let|et)’s ship/);
});

test("the times are one stop for the keyboard", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  await page.focus(at("turn-0"));
  await page.keyboard.press("ArrowDown");
  assert.ok(await hasKeyboard(page, at("turn-1")));
  assert.equal(await count(page, '.turn-time[tabindex="0"]'), 1);
  await page.keyboard.press("Enter");
  assert.equal((await sent(page, "play_recording")).from, 12);
});

test("a sound that cannot be played says so", { skip }, async () => {
  const page = await recording("broken=1");
  await page.waitForSelector(".turn");
  await page.click(at("turn-1"));
  await page.waitForSelector(".record-note.is-problem");
  await isGone(page, '.foot [data-does="play"][aria-pressed="true"]');
});

test("a found word opens the recording at its place", { skip }, async () => {
  const page = await open("model=ready");
  await page.fill("#search", "local");
  await page.waitForSelector(".row mark");
  await openRow(page, WEEKLY);
  await isOn(page, "recording");
  await page.waitForSelector('.turn.is-now[data-at="1"]');
  assert.equal(await page.evaluate(() => window.__preview.sounds ?? false), false, "it does not play by itself");
});

test("a recording is named where its name stands", { skip }, async () => {
  const page = await recording("");
  const day = await text(page, "h1");
  await page.click(at("rename"));
  assert.ok(await hasKeyboard(page, at("name")));
  assert.equal(await page.getAttribute(at("name"), "placeholder"), day);
  await page.keyboard.type("Plans for the shop ");
  await page.keyboard.press("Enter");
  await shows(page, "h1", "Plans for the shop");
  assert.deepEqual(await sent(page, "rename_meeting"), { id: WEEKLY, title: "Plans for the shop" });
  assert.ok(await hasKeyboard(page, at("rename")));
  await page.waitForFunction(() => /Dec 10, 2026.* · 3 min$/.test(document.querySelector(".said-over").textContent));
  await shows(page, `.row[data-id="${WEEKLY}"] .row-head`, "Plans for the shop");
  // Escape leaves it, and a click beside it keeps what was typed.
  await page.click(at("rename"));
  await page.keyboard.type("No");
  await page.keyboard.press("Escape");
  assert.equal(await text(page, "h1"), "Plans for the shop");
  await menu(page, "menu-rename");
  await page.fill(at("name"), "Shop");
  await page.click(".said-over");
  await shows(page, "h1", "Shop");
  // An empty name is its date.
  await page.click(at("rename"));
  await page.fill(at("name"), "  ");
  await page.keyboard.press("Enter");
  await shows(page, "h1", day);
  assert.deepEqual(await sent(page, "rename_meeting"), { id: WEEKLY, title: null });
});

test("a name that could not be kept says so, and the old one stands again", { skip }, async () => {
  const page = await recording("");
  const day = await text(page, "h1");
  await refuses(page, "rename_meeting");
  await page.click(at("rename"));
  await page.keyboard.type("Shop");
  await page.keyboard.press("Enter");
  await page.waitForSelector(".record-note.is-problem");
  await shows(page, "h1", day);
});

test("a name that is being typed is kept when another page opens", { skip }, async () => {
  const page = await recording("");
  await page.click(at("rename"));
  await page.keyboard.type("Shop");
  // A press with the pointer would leave the field first.
  await page.$eval(does("place-settings"), (button) => button.click());
  await isOn(page, "settings");
  await isSent(page, "rename_meeting");
  assert.equal((await sent(page, "rename_meeting")).title, "Shop");
});

test("the transcript is copied with its times and names", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  await page.click(at("copy"));
  await shows(page, at("copy"), "Copied");
  assert.equal((await sent(page, "copy_history_text")).text, "[0:04] You: Let’s ship offline meetings for Windows and Linux today.\n[0:12] Them: Sounds great, both tracks stay local on disk.");
});

test("a page is made, and it is said where it is", { skip }, async () => {
  const page = await recording("");
  await page.click(at("make-page"));
  await shows(page, ".recording-news .note", "Making the page…");
  assert.ok(await page.isDisabled(at("make-page")));
  await page.waitForFunction(() => /Downloads/.test(document.querySelector(".recording-news").textContent));
  assert.ok(await page.isEnabled(at("make-page")));
  const made = await sent(page, "make_recording_page");
  assert.equal(made.id, WEEKLY);
  assert.match(made.title, /December 10/);
});

test("a page that could not be made can be tried again, also from elsewhere", { skip }, async () => {
  const page = await recording("");
  await refuses(page, "make_recording_page", "There is not enough space");
  await page.click(at("make-page"));
  await page.waitForSelector(at("make-page-again"));
  assert.match(await text(page, ".recording-news"), /not enough space/);
  await lets(page, "make_recording_page");
  await page.click(at("make-page-again"));
  await page.waitForFunction(() => /Downloads/.test(document.querySelector(".recording-news").textContent));
  // Whoever went on to something else hears of it there.
  await page.evaluate(() => {
    window.__preview.holds.make_recording_page = new Promise((_, no) => setTimeout(() => no({ id: "error.meeting", with: { detail: "gone" } }), 500));
  });
  await page.click(at("make-page"));
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await page.waitForSelector(".record-note.is-problem");
});

test("a deleted recording can come back", { skip }, async () => {
  const page = await recording("");
  await menu(page, "menu-delete");
  await isGone(page, `.row[data-id="${WEEKLY}"]`);
  await page.click(does("undo"));
  await isOn(page, "recording");
  await shows(page, '.turn[data-at="1"] .turn-words', "Sounds great, both tracks stay local on disk.");
});

test("the folder opens, and a failure of it is said", { skip }, async () => {
  const page = await recording("");
  await menu(page, "menu-folder");
  assert.equal(await asked(page, "open_meetings_folder"), 1);
  await refuses(page, "open_meetings_folder");
  await menu(page, "menu-folder");
  await page.waitForSelector(".record-note.is-problem");
});

test("words that failed are written again, and come onto the page", { skip }, async () => {
  const page = await recording("recording=failed");
  await shows(page, ".recording-none h2", "Transcription didn’t finish");
  assert.ok(await page.isDisabled(at("copy")));
  await page.click(at("again"));
  await page.waitForSelector('.page.recording[aria-busy="true"] .dots3');
  assert.match(await text(page, ".recording-none"), /You can already play it/);
  await page.waitForSelector(".turn");
  assert.equal(await count(page, ".turn"), 2);
  assert.equal(await count(page, ".dots3"), 0);
  assert.ok(await page.isEnabled(at("copy")));
});

test("words that stop too early say so, beside the words that are there", { skip }, async () => {
  const page = await recording("recording=partial&onesided=1");
  await page.waitForSelector(".turn");
  const notes = await page.$$eval(".recording-news .note", (all) => all.map((one) => one.querySelector("span:not(.sg)").textContent));
  assert.deepEqual(notes, ["Only your microphone was recorded. The others in this call weren’t.", "The sound is complete, but some of the words are missing."]);
  await page.click(at("again"));
  await page.waitForFunction(() => document.querySelectorAll(".recording-news .note").length === 1);
  await page.waitForFunction(() => !document.querySelector(".dots3"));
});

test("a recording that waits for the speech model offers it", { skip }, async () => {
  const page = await open("model=missing&recording=waitingForModel&said=1");
  await openRow(page, WEEKLY);
  await page.waitForSelector(".recording-none");
  assert.match(await text(page, ".recording-none"), /^Waiting for the speech model/);
  await page.click(at("get-model"));
  assert.equal(await asked(page, "install_model"), 1);
  await isGone(page, at("get-model"));
});

test("words that could not be read can be asked for again", { skip }, async () => {
  const page = await open("model=ready");
  await refuses(page, "get_meeting_transcript");
  await openRow(page, WEEKLY);
  await page.waitForSelector(at("read-again"));
  await lets(page, "get_meeting_transcript");
  await page.click(at("read-again"));
  await page.waitForSelector(".turn");
  assert.equal(await count(page, at("read-again")), 0);
});

test("marked moments have a tab of their own, and play", { skip }, async () => {
  const page = await recording("moments=1");
  await page.waitForSelector(".recording-tabs .tab");
  assert.deepEqual(await page.$$eval(".recording-tabs .tab", (all) => all.map((one) => one.textContent)), ["Original", "Bookmarks, 3"]);
  await page.click(at("tab-moments"));
  assert.deepEqual(await page.$$eval(".moment", (all) => all.map((one) => one.textContent)), [
    "0:06ReleaseYouLet’s ship offline meetings for Windows and Linux today.",
    "0:14ThemSounds great, both tracks stay local on disk.",
    "2:00Nobody spoke at this moment.",
  ]);
  await page.click(at("copy"));
  await isSent(page, "copy_history_text");
  assert.match((await sent(page, "copy_history_text")).text, /^0:06 Release Let’s ship.*\n0:14 Sounds great.*\n2:00$/);
  await page.click(at("moment-14"));
  assert.equal((await sent(page, "play_recording")).from, 14);
  await page.click(at("tab-said"));
  await page.waitForSelector('.turn.is-now[data-at="1"]');
});

test("an hour of words opens without a long pause", { skip }, async () => {
  // Opened up to three times: a machine that is busy with other tests holds up
  // one opening, a page with too much to do is slow in every one.
  const pauses = [];
  while (pauses.length < 3) {
    const page = await open("model=ready&hour=3");
    await page.waitForSelector('.row[data-id="hour"]');
    await page.evaluate(() => {
      window.slow = [];
      new PerformanceObserver((list) => window.slow.push(...list.getEntries().map(({ duration }) => duration))).observe({ entryTypes: ["longtask"] });
    });
    await openRow(page, "hour");
    await page.waitForSelector(".turn");
    await page.waitForTimeout(500);
    assert.equal(await count(page, ".turn"), 1350);
    // The browser counts from 50 ms on.
    pauses.push(Math.max(0, ...(await page.evaluate(() => window.slow))));
    if (pauses.at(-1) < 150) return;
  }
  assert.fail(`took ${pauses.join(", ")} ms`);
});

test("a recording stays where it is read when the list changes", { skip }, async () => {
  const page = await recording("hour=1");
  await page.waitForSelector(".turn");
  const scroll = (to) => page.$eval(".page.recording", (node, top) => (top === null ? node.scrollTop : (node.scrollTop = top)), to);
  await scroll(9000);
  await page.waitForTimeout(100);
  const before = await scroll(null);
  await emit(page, "meetings-changed", null);
  await emit(page, "history-changed", null);
  await page.waitForTimeout(300);
  assert.equal(await scroll(null), before);
  assert.equal(await asked(page, "get_meeting_transcript"), 1, "its words are the same");
});

test("the voice is followed until the person scrolls, and again after a jump", { skip }, async () => {
  const page = await recording("hour=1");
  await page.waitForSelector(".turn");
  await page.evaluate(() => {
    // The voice, a second at a time.
    window.says = (at, playing = true) => window.__preview.emit("recording-plays", { id: "hour", at, level: 0.5, playing, ended: false });
  });
  await page.click(at("turn-0"));
  const says = (second) => page.evaluate((one) => window.says(one), second);
  const inSight = (turn) =>
    page.waitForFunction((one) => {
      const box = document.querySelector(`.turn[data-at="${one}"].is-now`)?.getBoundingClientRect();
      return box && box.top > 0 && box.bottom < innerHeight - 150;
    }, turn);
  await page.click('.foot [data-does="play"]'); // the stand-in is still, and only what is said here is heard
  await says(1);
  // A jump far down, as with the line at the foot.
  await says(2000);
  await inSight(250);
  // Read somewhere else: the voice goes on and the page stays.
  await page.mouse.move(600, 300);
  await page.mouse.wheel(0, -4000);
  await page.waitForTimeout(200);
  const there = await page.$eval(".page.recording", ({ scrollTop }) => scrollTop);
  for (let second = 2001; second < 2030; second += 1) await says(second);
  await page.waitForTimeout(200);
  assert.ok(Math.abs((await page.$eval(".page.recording", ({ scrollTop }) => scrollTop)) - there) < 2);
  await says(100);
  await inSight(12);
});

test("while it plays, only what is said now changes", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  await page.click(at("turn-0"));
  await page.waitForSelector(".is-now");
  await page.waitForTimeout(300);
  const changes = await page.evaluate(async () => {
    const seen = [];
    const watch = new MutationObserver((all) => seen.push(...all.map(({ target, type }) => `${type} ${target.className ?? target.nodeName}`)));
    watch.observe(document.querySelector(".page.recording"), { subtree: true, childList: true, attributes: true, characterData: true });
    await new Promise((done) => setTimeout(done, 1500));
    return seen;
  });
  assert.deepEqual(changes, []);
});

test("another language makes the page anew, with its words", { skip }, async () => {
  const page = await recording("");
  await page.waitForSelector(".turn");
  await page.evaluate(() => window.__TAURI__.core.invoke("set_language", { code: "he" }));
  await page.waitForFunction(() => document.documentElement.dir === "rtl" && document.querySelector(".turn-name")?.textContent === "אני");
  assert.equal(await count(page, ".turn"), 2);
});

// ---------- one that runs ----------

const record = async (query = "", { kind = "record", ...more } = {}) => {
  const page = await open(`model=ready&${query}`, more);
  if (kind === "both") {
    await page.click(does("record-menu"));
    await page.click(does("record-both"));
    await page.click(does("yes")).catch(() => {});
  } else await page.click(does("record"));
  await isOn(page, "live");
  await page.waitForSelector('.record[data-phase="live"]');
  return page;
};
const phase = (page, name) => page.waitForSelector(`.record[data-phase="${name}"]`);
const recorder = (page, work) => page.evaluate(`import("/window/recorder.js").then(({ recorder }) => (${work})(recorder))`);

test("the words of a recording stand on its page as they come", { skip }, async () => {
  const page = await record();
  assert.equal(await text(page, ".live-said"), "Your transcript appears here as you speak.");
  assert.equal(await text(page, ".live-over"), "USB-C Microphone");
  await page.waitForFunction(() => document.querySelector(".live-said .is-old")?.textContent.length > 0);
  const [old, fresh] = await page.$$eval(".live-said span", (all) => all.map((one) => one.textContent));
  assert.match(old, /[.!?] $/, "the sentences before the last one are quieter");
  assert.ok(fresh.length);
  // The sun is the recording light, and stops it.
  await page.click(at("sun"));
  await isOn(page, "dictation");
});

test("a pause says so, and nothing is heard or asked", { skip }, async () => {
  const page = await record();
  await page.waitForFunction(() => (window.__preview.asked.library_level ?? 0) > 3);
  await recorder(page, "(one) => one.pause()");
  await phase(page, "paused");
  assert.match(await text(page, ".live-over"), /^Paused/);
  assert.equal(await page.isVisible(at("sun")), false);
  await page.waitForTimeout(100);
  const before = await asked(page, "library_level");
  await page.waitForTimeout(400);
  assert.equal(await asked(page, "library_level"), before);
  await recorder(page, "(one) => one.resume()");
  await phase(page, "live");
  assert.equal(await text(page, ".live-over"), "USB-C Microphone");
  // Another page is shown: nobody sees the reeds, so nobody asks how loud it is.
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  const there = await asked(page, "library_level");
  await page.waitForTimeout(400);
  assert.ok((await asked(page, "library_level")) <= there + 1);
});

test("a recording is thrown away only after a question", { skip }, async () => {
  const page = await record();
  await recorder(page, "(one) => one.pause()");
  await page.click(at("discard"));
  assert.match(await text(page, '[role="alertdialog"], [role="dialog"]'), /gone for good/);
  await page.keyboard.press("Escape");
  await phase(page, "paused");
  await page.click(at("discard"));
  await page.click(does("yes"));
  await isOn(page, "home");
  assert.equal(await count(page, ".row"), 4, "nothing was kept");
});

test("while it is written the page says so", { skip }, async () => {
  const page = await record();
  await page.evaluate(() => {
    window.__preview.holds.library_record = new Promise((done) => (window.goOn = done));
  });
  await recorder(page, "(one) => one.stop()");
  await phase(page, "saving");
  assert.equal(await text(page, ".live-over"), "Writing");
  assert.equal(await page.isVisible(at("sun")), false);
  await page.evaluate(() => window.goOn());
  await isOn(page, "dictation");
});

test("marked moments stand on the page", { skip }, async () => {
  const page = await record();
  await page.waitForTimeout(1100);
  await recorder(page, "(one) => one.flag()");
  await page.waitForSelector(".live-marks li");
  assert.match(await text(page, ".live-marks .is-only-heard"), /^Bookmark added at 0:0[1-3]\.$/);
});

test("both sounds are named, and one that never came is said", { skip }, async () => {
  const both = await record("silent=1", { kind: "both" });
  assert.equal(await text(both, ".live-over"), "USB-C Microphone and this computer’s sound");
  assert.equal(await text(both, ".live-said"), "The words are written when you stop.");
  assert.equal(await count(both, ".live-warnings .note"), 0);
  await recorder(both, "(one) => one.pause()");
  await phase(both, "paused");
  assert.equal(await count(both, at("discard")), 0, "one with both sides is kept, and deleted from its page");
  await recorder(both, "(one) => one.stop()");
  await isOn(both, "recording");

  const deaf = await record("silent=1&deaf=1", { kind: "both" });
  await shows(deaf, ".live-warnings .note", "Only your microphone is being recorded");
  assert.equal(await text(deaf, ".live-over"), "USB-C Microphone");
});

test("a recording that will end by itself says so in its last minute", { skip }, async () => {
  const page = await open("model=ready&silent=1");
  await page.clock.install();
  await page.click(does("record"));
  await page.clock.runFor(100);
  await phase(page, "live");
  await page.clock.fastForward(530_000);
  assert.equal(await count(page, ".live-warnings .note"), 0);
  await page.clock.fastForward(12_000);
  const warning = await page.evaluate(async () => (await import("/window/app.js")).app.say.say("live.endsSoon", { time: "10:00" }));
  assert.equal(await text(page, ".live-warnings"), warning);
  await page.clock.fastForward(61_000);
  await isOn(page, "dictation");
});

test("words that are kept nowhere wait until they are read", { skip }, async () => {
  const page = await record("never=1");
  await page.waitForTimeout(700);
  await recorder(page, "(one) => one.stop()");
  await page.waitForSelector(".live-left");
  assert.match(await text(page, ".live-left"), /does not keep this one/);
  await page.click(at("copy"));
  await isSent(page, "copy_history_text");
  assert.equal((await sent(page, "copy_history_text")).text, await text(page, ".live-left .live-said"));
  // It waits on its own page while something else is looked at.
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await page.click("#row-live");
  await page.waitForSelector(".live-left");
  await page.click(at("close"));
  await isOn(page, "home");
  assert.equal(await count(page, "#row-live"), 0);
});

test("a recording that came to nothing says so", { skip }, async () => {
  const page = await record("emptied=1");
  await recorder(page, "(one) => one.stop()");
  await shows(page, ".live-left .live-said", "There were no words to type.");
  assert.equal(await count(page, at("copy")), 0);
  await page.click(at("close"));
  await isOn(page, "home");
});

test("the newest words are in sight until the person scrolls up", { skip }, async () => {
  const page = await record("silent=1", { width: 700, height: 560 });
  const say = (sentences) => emit(page, "live-words", { words: Array.from({ length: sentences }, (_, one) => `Sentence ${one} of a long talk.`).join(" ") });
  const fromEnd = () => page.$eval(".live-words", (node) => node.scrollHeight - node.scrollTop - node.clientHeight);
  await say(40);
  await page.waitForFunction(() => document.querySelector(".live-words").scrollTop > 0);
  assert.ok((await fromEnd()) < 2);
  await say(45);
  await page.waitForTimeout(100);
  assert.ok((await fromEnd()) < 2);
  assert.equal(await page.isVisible(at("latest")), false);
  await page.mouse.move(300, 220);
  await page.mouse.wheel(0, -400);
  await page.waitForSelector(at("latest"));
  const there = await page.$eval(".live-words", ({ scrollTop }) => scrollTop);
  await say(60);
  await page.waitForTimeout(100);
  assert.equal(await page.$eval(".live-words", ({ scrollTop }) => scrollTop), there);
  await page.click(at("latest"));
  assert.ok((await fromEnd()) < 2);
  await page.waitForSelector(at("latest"), { state: "hidden" });
});

test("the newest words stay in sight while the window or its text changes size", { skip }, async () => {
  const page = await record("silent=1", { width: 1080, height: 760 });
  await emit(page, "live-words", { words: Array.from({ length: 80 }, (_, one) => `Sentence ${one} of a long talk.`).join(" ") });
  await page.waitForFunction(() => document.querySelector(".live-words").scrollTop > 0);
  const isAtEnd = () => page.waitForFunction(() => {
    const { scrollHeight, scrollTop, clientHeight } = document.querySelector(".live-words");
    return scrollHeight - scrollTop - clientHeight < 2 && document.querySelector('[data-does="latest"]').hidden;
  }, null, { timeout: 2000 });
  // An edge that is drawn: another size in every picture.
  for (let step = 1; step <= 12; step += 1) await page.setViewportSize({ width: 1080 - step * 30, height: 760 - step * 16 });
  await isAtEnd();
  await page.evaluate(() => (document.documentElement.style.fontSize = "150%"));
  await isAtEnd();
});

test("covered words are covered here too", { skip }, async () => {
  const page = await record("silent=1");
  await page.evaluate(() => import("/window/app.js").then(({ setPreference }) => setPreference("set_cover_history", { enabled: true })));
  await shows(page, ".live-said", "The words are written when you stop.");
  // Words that came before stay out of sight until they are asked for.
  await emit(page, "live-words", { words: "Private words." });
  await page.waitForSelector(at("show-text"));
  assert.equal(await count(page, ".live-said"), 0);
  await page.click(at("show-text"));
  await shows(page, ".live-said", "Private words.");
});

// ---------- what comes in between ----------

/** The app's own side answers a command with what `window.bends[command]` makes of its answer. */
const bends = () => {
  let real;
  window.bends = {};
  Object.defineProperty(window, "__TAURI__", {
    get: () => real,
    set(app) {
      const { invoke } = app.core;
      app.core.invoke = async (command, values) => {
        const answer = await invoke(command, values);
        return window.bends[command]?.(answer, values) ?? answer;
      };
      real = app;
    },
  });
};
/** The microphone takes its time to open. `opens` says that it did. */
const isSlow = (page) =>
  page.evaluate(() => {
    window.__preview.holds.library_record = new Promise((done) => (window.opens = done));
  });
const opens = (page) => page.evaluate(() => window.opens());
const both = { kind: "both", before: bends };

test("a window that is closed while the microphone opens leaves none open", { skip }, async () => {
  const page = await open("model=ready&silent=1");
  await isSlow(page);
  await page.click(does("record"));
  await phase(page, "starting");
  await emit(page, "window-hidden", null);
  await opens(page);
  await page.waitForFunction(() => window.__preview.with.library_record.action === "pause");
  await emit(page, "window-shown", null);
  await phase(page, "paused");
  assert.equal(await recorder(page, "(one) => one.phase"), "paused");
  // The same when it goes on after a pause.
  await isSlow(page);
  await recorder(page, "(one) => one.resume()");
  await emit(page, "window-hidden", null);
  await opens(page);
  await page.waitForFunction(() => window.__preview.with.library_record.action === "pause");
  assert.equal(await recorder(page, "(one) => one.phase"), "paused");
});

test("a microphone that is unplugged pauses the recording and says so", { skip }, async () => {
  const page = await record("silent=1");
  const gone = (isPaused) => emit(page, "microphone-lost", { isPaused, problem: { id: "take.noMicrophone" } });
  await gone(true);
  await phase(page, "paused");
  assert.equal(await text(page, ".record-note.is-problem span"), "No microphone");
  assert.equal((await sent(page, "library_record")).action, "pause", "the app hears nothing more either");
  await recorder(page, "(one) => one.stop()");
  await isOn(page, "dictation");

  // The other side of a call is still recorded.
  const call = await record("silent=1", { kind: "both" });
  await emit(call, "microphone-lost", { isPaused: false, problem: { id: "take.noMicrophone" } });
  await call.waitForSelector(".record-note.is-problem");
  await phase(call, "live");
  await emit(call, "microphone-lost", { isPaused: true, problem: { id: "take.noMicrophone" } });
  await phase(call, "paused");
});

test("a recording that is gone after a failed Stop does not go on", { skip }, async () => {
  const page = await record("silent=1", both);
  const isIdle = () => page.waitForSelector('.record[data-phase="idle"]');
  // Its file could not be put in its place: the app has none that runs any more.
  await page.evaluate(() => {
    window.bends.stop_meeting = () => {
      throw { id: "error.meeting", with: { detail: "There is not enough space on the disk." } };
    };
    window.bends.list_meetings = (rows) => rows.filter(({ id }) => !id.startsWith("AAAAAAAA"));
  });
  await recorder(page, "(one) => one.stop()");
  await isIdle();
  await isOn(page, "home");
  assert.match(await text(page, ".record-note.is-problem"), /not enough space/);
});

test("Go on finds no recording where the tray has ended it", { skip }, async () => {
  const page = await record("silent=1", both);
  await recorder(page, "(one) => one.pause()");
  await phase(page, "paused");
  await page.evaluate(() => {
    const none = { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false, transcribingCount: 0 };
    window.bends.resume_meeting = window.bends.meeting_status = () => none;
  });
  await recorder(page, "(one) => one.resume()");
  await page.waitForSelector('.record[data-phase="idle"]');
  await page.waitForSelector(".record-note.is-problem");
  // The newest of the list is another one, and does not open in its place.
  await isOn(page, "home");
});

test("a pause says nothing about this computer’s sound", { skip }, async () => {
  const page = await record("silent=1", both);
  // While it is paused the app hears neither side.
  await page.evaluate(() => (window.bends.meeting_status = (status) => ({ ...status, systemAudioActive: status.state === "recording" && status.systemAudioActive })));
  await recorder(page, "(one) => one.pause()");
  await phase(page, "paused");
  await emit(page, "meetings-changed", null);
  await page.waitForTimeout(150);
  assert.equal(await count(page, ".live-warnings .note"), 0);
  // One that was paused before the window opened: it is not known yet.
  const seen = await page.evaluate(async () => {
    const { recorder, followTheTray } = await import("/window/recorder.js");
    Object.assign(recorder, { phase: "idle", hearsComputer: null });
    await followTheTray();
    return [recorder.phase, recorder.hearsComputer];
  });
  assert.deepEqual(seen, ["paused", null]);
  // It goes on without the sound of the computer: that is said.
  await page.evaluate(() => (window.bends.resume_meeting = window.bends.meeting_status = (status) => ({ ...status, systemAudioActive: false })));
  await recorder(page, "(one) => one.resume()");
  await shows(page, ".live-warnings .note", "Only your microphone is being recorded");
});

test("a recording that the tray began meanwhile is seen once the one of the window ends", { skip }, async () => {
  for (const end of ["stop", "discard"]) {
    const page = await record("silent=1");
    await page.evaluate(() => window.__TAURI__.core.invoke("start_meeting", {}));
    await page.waitForTimeout(100);
    assert.equal(await recorder(page, "(one) => one.kind"), "voice");
    await recorder(page, `(one) => one.${end}()`);
    await page.waitForFunction(() => import("/window/recorder.js").then(({ recorder }) => recorder.kind === "both" && recorder.phase === "live"));
    await phase(page, "live");
  }
});

test("words that are kept nowhere outlast a recording that the tray began", { skip }, async () => {
  const page = await record("silent=1&never=1");
  await page.evaluate(() => window.__TAURI__.core.invoke("start_meeting", {}));
  await recorder(page, "(one) => one.stop()");
  await page.waitForFunction(() => import("/window/recorder.js").then(({ recorder }) => recorder.kind === "both" && recorder.phase === "live"));
  await recorder(page, "(one) => one.stop()");
  await isOn(page, "recording");
  await page.click("#row-live");
  await page.waitForSelector(".live-left");
});

test("the microphone that is named is the one that hears this recording", { skip }, async () => {
  const page = await record("silent=1");
  await page.evaluate(() => import("/window/app.js").then(({ setMicrophone }) => setMicrophone("headset")));
  await page.waitForFunction(() => import("/window/app.js").then(({ app }) => app.microphones.inUse === "Headset of Nora"));
  await page.waitForTimeout(50);
  assert.equal(await text(page, ".live-over"), "USB-C Microphone");
  await recorder(page, "(one) => one.pause()");
  await recorder(page, "(one) => one.resume()");
  await shows(page, ".live-over", "Headset of Nora");
});

test("a microphone that became the system's own since the list was read is named", { skip }, async () => {
  const page = await open("model=ready&silent=1", { before: bends });
  await page.evaluate(() => (window.bends.microphones = (now) => ({ ...now, inUse: "Studio Microphone" })));
  await page.click(does("record"));
  await shows(page, ".live-over", "Studio Microphone");
});

test("a recording that was cut at ten minutes says so", { skip }, async () => {
  const page = await record("silent=1", { before: bends });
  await page.evaluate(() => (window.bends.library_record = (taken, { action }) => ({ ...taken, truncated: action === "finish" })));
  await recorder(page, "(one) => one.stop()");
  await isOn(page, "dictation");
  await shows(page, ".record-note", "Stopped at 10 minutes. Typed what you said.");
});

test("at the time limit, Never still tells you to copy the words", { skip }, async () => {
  const page = await record("silent=1&never=1", { before: bends });
  await page.evaluate(() => (window.bends.library_record = (taken, { action }) => ({ ...taken, truncated: action === "finish" })));
  const copyHint = await page.evaluate(async () => (await import("/window/app.js")).app.say.say("live.unkept"));
  await recorder(page, "(one) => one.stop()");
  await page.waitForSelector(".live-left .live-said");
  assert.ok((await text(page, ".live-left")).includes(copyHint));
});

test("a page that fails does not keep the others from hearing the news", { skip }, async () => {
  const page = await open("model=ready");
  // It is said all the same, and here on purpose.
  page.removeAllListeners("pageerror");
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  const heard = await page.evaluate(async () => {
    const { on, tell } = await import("/window/app.js");
    const heard = [];
    on(() => {
      throw new Error("broken on purpose");
    });
    on((changed) => heard.push(...changed));
    tell("history");
    await new Promise((done) => setTimeout(done, 50));
    return heard;
  });
  assert.deepEqual(heard, ["history"]);
  assert.deepEqual(errors, ["broken on purpose"]);
});

test("delete all clears an earlier window result and keeps a delivery still in progress", { skip }, async () => {
  // With Never and a held failed take, an earlier window result is cleared on Delete all.
  const page = await record("never=1&failed=1&silent=1");
  await recorder(page, "(one) => one.stop()");
  await page.waitForSelector(".live-left");
  assert.equal(await count(page, "#row-live"), 1);
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  await page.click(does("everything"));
  await page.click(does("yes"));
  await isGone(page, "#row-live");
  assert.equal(await recorder(page, "(one) => one.left"), null);

  // A failed Delete all leaves the earlier window result intact.
  const refused = await record("never=1&failed=1&silent=1");
  await recorder(refused, "(one) => one.stop()");
  await refused.waitForSelector(".live-left");
  await refuses(refused, "clear_history");
  await refused.click(does("place-settings"));
  await isOn(refused, "settings");
  await refused.click(does("everything"));
  await refused.click(does("yes"));
  await refused.waitForSelector(".record-note.is-problem");
  assert.equal(await count(refused, "#row-live"), 1);
  assert.ok(await recorder(refused, "(one) => Boolean(one.left?.words)"));

  // A finished recording still transcribing when Delete all runs keeps its permitted delivery.
  const inFlight = await record("never=1&failed=1&silent=1");
  await inFlight.evaluate(() => {
    window.__preview.holds.library_record = new Promise((done) => (window.finishTake = done));
    window.__preview.holds.clear_history = new Promise((done) => (window.finishClear = done));
  });
  await recorder(inFlight, "(one) => one.stop()");
  await phase(inFlight, "saving");
  await inFlight.click(does("place-settings"));
  await isOn(inFlight, "settings");
  await inFlight.click(does("everything"));
  await inFlight.click(does("yes"));
  await inFlight.waitForFunction(() => (window.__preview.asked.clear_history ?? 0) === 1);
  await inFlight.evaluate(() => window.finishTake());
  await inFlight.waitForFunction(() => import("/window/recorder.js").then(({ recorder }) => Boolean(recorder.left?.words)));
  await inFlight.evaluate(() => window.finishClear());
  await inFlight.waitForFunction(() => document.querySelector('[data-setting="everything"]')?.textContent.includes("Nothing yet"));
  assert.equal(await count(inFlight, "#row-live"), 1);
  assert.equal(await recorder(inFlight, "(one) => one.left?.words"), "Let’s meet on Wednesday at ten.");

  // Confirming Keep dictations: Never clears an earlier window result too.
  const nevered = await record("emptied=1&silent=1");
  await recorder(nevered, "(one) => one.stop()");
  await nevered.waitForSelector(".live-left");
  await nevered.click(does("place-settings"));
  await isOn(nevered, "settings");
  await nevered.click(does("keep"));
  await nevered.click('.menu-item:has-text("Never")');
  await nevered.click(does("yes"));
  await isGone(nevered, "#row-live");
  assert.equal(await recorder(nevered, "(one) => one.left"), null);
});
