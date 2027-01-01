// The page of a dictation, several that are chosen, and covered words.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-dictation.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
/** The part of the page, and not of the list or the Record button, that `data-does` names. */
const at = (name) => `.sheet ${does(name)}`;
const text = (page, selector) => page.$eval(selector, (node) => node.textContent);
const shows = (page, selector, wanted) => page.waitForFunction(([where, what]) => document.querySelector(where)?.textContent === what, [selector, wanted]);
const played = (page) => page.evaluate(() => window.__preview.played);
const invoke = (page, command, values) => page.evaluate(([name, more]) => window.__TAURI__.core.invoke(name, more), [command, values]);
/** The text that was copied last, once there is some. */
const copied = async (page) => {
  await page.waitForFunction(() => window.__preview.copied);
  return page.evaluate(() => {
    const { copied } = window.__preview;
    window.__preview.copied = null;
    return copied;
  });
};
/** Where a word of the open dictation stands on the screen. */
const wordPlace = (page, word) =>
  page.evaluate((wanted) => {
    const walk = document.createTreeWalker(document.querySelector(".said"), NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      const from = walk.currentNode.data.indexOf(wanted);
      if (from < 0) continue;
      const range = document.createRange();
      range.setStart(walk.currentNode, from);
      range.setEnd(walk.currentNode, from + wanted.length);
      const { left, right, top, height, width } = range.getBoundingClientRect();
      return { x: left + width / 2, y: top + height / 2, right };
    }
    return null;
  }, word);
const press = async (page, word) => {
  const { x, y } = await wordPlace(page, word);
  await page.mouse.click(x, y);
};
const said = (page) => text(page, ".said");
const hasKeyboard = (page, selector) => page.$eval(selector, (node) => node === document.activeElement);

test("a dictation shows when it was said, its words and its voice", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  assert.match(await text(page, ".said-when"), /^Today, .+ · \d+ s$/);
  assert.equal(await said(page), "Let’s meet on Wednesday at ten, and bring the printed contract.");
  assert.ok(await page.$(".said.is-large"));
  assert.equal(await page.$(".sheet .tabs"), null, "a short one has no tabs");
  await page.waitForSelector(".foot-line:not([hidden]) canvas");
  // Copy says that it did, and copies through the app.
  await page.click(at("copy"));
  await shows(page, at("copy"), "Copied");
  assert.equal(await copied(page), "Let’s meet on Wednesday at ten, and bring the printed contract.");
  await shows(page, at("copy"), "Copy");
  // Another one is another page.
  await openRow(page, "take-2");
  assert.match(await said(page), /^Поезд/);
});

test("words that are marked are copied by the app too", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.evaluate(() => getSelection().selectAllChildren(document.querySelector(".said p")));
  await page.keyboard.press("Control+c");
  assert.match(await copied(page), /^Let’s meet.*contract\.$/);
  // A press that ends a selection opens no word.
  await page.evaluate(() => getSelection().removeAllRanges());
  const { x, y } = await wordPlace(page, "Wednesday");
  await page.mouse.move(x - 20, y);
  await page.mouse.down();
  await page.mouse.move(x + 200, y);
  await page.mouse.up();
  assert.notEqual(await page.evaluate(() => String(getSelection())), "");
  assert.equal(await page.locator(".fix").count(), 0);
});

test("a copy that fails is said", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await openRow(page, "take-3");
  await page.click(at("copy"));
  await page.waitForSelector(".record-note.is-problem");
  assert.equal(await text(page, at("copy")), "Copy");
});

test("a word is put right with a press, and taught where it is a name", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-2");
  // Beside the last word nothing is meant.
  const { right, y: line } = await wordPlace(page, "вагона.");
  await page.mouse.click(right + 60, line);
  assert.equal(await page.$(".fix"), null);

  // A double click means the same as one, and the hand stays in the field.
  const { x, y } = await wordPlace(page, "третьего");
  await page.mouse.dblclick(x, y);
  assert.ok(await hasKeyboard(page, at("fix")));
  assert.equal(await page.inputValue(at("fix")), "третьего");
  assert.match(await text(page, ".fix small"), /^Heard as “третьего”$/);
  assert.ok(await page.isDisabled(at("save-word")), "nothing has changed yet");
  assert.equal(await page.isChecked(at("always")), false);
  await page.keyboard.type("Третьякова");
  assert.ok(await page.isChecked(at("always")), "nobody says it otherwise");
  // A new dictation draws the list again, and what is typed stays.
  await emit(page, "history-changed", null);
  await page.waitForTimeout(100);
  assert.equal(await page.inputValue(at("fix")), "Третьякова");
  // A press beside the panel does not lose it either.
  await page.mouse.click(right + 60, line);
  assert.equal(await page.inputValue(at("fix")), "Третьякова");
  await page.focus(at("fix"));
  await page.keyboard.press("Enter");
  await page.waitForSelector(".fix", { state: "detached" });
  await shows(page, ".said", "Поезд уходит в шесть. Встретимся у Третьякова вагона.");
  assert.ok((await invoke(page, "dictionary")).some(({ written }) => written === "Третьякова"));

  // An ordinary word is a fix of this place, and Escape changes nothing.
  await press(page, "Встретимся");
  await page.keyboard.type("Увидимся");
  assert.equal(await page.isChecked(at("always")), false);
  await page.keyboard.press("Escape");
  assert.equal(await page.$(".fix"), null);
  assert.match(await said(page), /Встретимся/);
  // One where nothing was typed goes with a press beside it.
  await press(page, "Встретимся");
  await page.mouse.click(right + 60, line + 60);
  assert.equal(await page.$(".fix"), null);
});

test("a word can be put right with the keyboard alone, and a refusal is said", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await openRow(page, "take-3");
  await page.focus(".list");
  await page.keyboard.press("Enter");
  assert.ok(await hasKeyboard(page, ".said"));
  await page.keyboard.press("Enter");
  const heard = () => page.inputValue(at("fix"));
  assert.equal(await heard(), "Let’s");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowDown");
  assert.equal(await heard(), "on");
  await page.keyboard.press("ArrowUp");
  assert.equal(await heard(), "meet");
  await page.keyboard.type("greet");
  await page.keyboard.press("ArrowDown");
  assert.equal(await heard(), "greet", "what is typed is not lost to an arrow");
  await page.keyboard.press("Enter");
  await page.waitForSelector(".record-note.is-problem");
  assert.equal(await heard(), "greet");
  await page.keyboard.press("Escape");
  assert.ok(await hasKeyboard(page, ".said"));
  // The arrows go on from the word that was open, and say where they are: the place, and never the word.
  await page.keyboard.press("ArrowRight");
  await shows(page, "#spoken", "3 of 11");
  await page.keyboard.press("Enter");
  assert.equal(await heard(), "on");
});

test("the voice plays from its beginning, from a word and from its line", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-2");
  const play = at("play");
  const is = (name) => page.waitForFunction(([button, wanted]) => document.querySelector(button).title === wanted, [play, name]);
  await page.click(play);
  await is("Pause");
  assert.deepEqual(await played(page), { id: "take-2", from: 0, share: null });
  // What is still to be heard is paler, and the text is the same text.
  await page.waitForFunction(() => CSS.highlights.has("said-to-come"));
  assert.equal(await page.$$eval(".said p", (all) => all.length), 1);
  await page.waitForTimeout(300);
  await page.click(play);
  await is("Play");
  await page.click(play);
  assert.ok((await played(page)).from > 0.1, "it goes on from where it was");
  await press(page, "Встретимся");
  await page.waitForFunction(() => window.__preview.played.share > 0.3 && window.__preview.played.share < 0.6);
  await page.click(play);
  await is("Play");
  // The word can be heard while it is being put right.
  await press(page, "вагона.");
  await page.click(at("hear-word"));
  await page.waitForFunction(() => window.__preview.played.share > 0.8);
  await page.keyboard.press("Escape");
  // Space stops it wherever the keyboard is, and leaving the page does too.
  await page.keyboard.press("Space");
  await is("Play");
  await page.keyboard.press("Space");
  await is("Pause");
  await page.click(does("place-home"));
  await page.waitForFunction(() => window.__preview.sounds === false);
  assert.equal(await page.evaluate(() => CSS.highlights.has("said-to-come")), false);
});

test("a press on the line plays from there, in Hebrew from the right", { skip }, async () => {
  for (const language of ["en", "he"]) {
    const page = await open(`model=ready&language=${language}`);
    await openRow(page, "take-3");
    await page.waitForSelector(".foot-line:not([hidden])");
    await page.waitForTimeout(1000); // it has grown
    const ink = () =>
      page.$eval(".foot canvas", (canvas) => {
        const copy = new OffscreenCanvas(canvas.width, canvas.height).getContext("2d", { willReadFrequently: true });
        copy.drawImage(canvas, 0, 0);
        const { data } = copy.getImageData(0, 0, canvas.width, canvas.height);
        return data.reduce((sum, value, at) => (at % 4 === 3 ? sum + value : sum), 0);
      });
    const whole = await ink();
    assert.ok(whole > 0, "it is drawn");
    const { x, y, width } = await page.locator(at("seek")).boundingBox();
    const near = 0.25; // from where the line begins
    await page.mouse.click(language === "he" ? x + width * (1 - near) : x + width * near, y + 40);
    await page.waitForFunction(() => window.__preview.sounds);
    const { from, share } = await played(page);
    assert.ok(from > 0.9 && from < 1.6 && share === null, `${language}: a quarter of 4.4 seconds, not ${from}`);
    assert.ok((await ink()) < whole * 0.7, "what was not heard yet is pale");
    // Drawn along the line, a hand is silent until it lets go.
    const count = await asked(page, "play_dictation");
    await page.mouse.move(x + width * 0.4, y + 40); // clear of the marked moment, from either side
    await page.mouse.down();
    await page.mouse.move(x + width * 0.5, y + 40, { steps: 4 });
    assert.equal(await asked(page, "play_dictation"), count);
    await page.mouse.up();
    await page.waitForFunction(() => window.__preview.played.from > 2 && window.__preview.played.from < 2.5);
  }
});

test("the keyboard goes through the voice, and hears where it is", { skip }, async () => {
  const page = await open("model=ready&long=1");
  await openRow(page, "long");
  await page.waitForSelector(".foot-line:not([hidden])");
  await page.focus(at("seek"));
  const now = () => page.getAttribute(at("seek"), "aria-valuetext");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("ArrowRight");
  assert.equal(await now(), "0:10 of 0:24");
  assert.equal(await page.getAttribute(at("seek"), "aria-valuenow"), "10");
  await page.keyboard.press("ArrowLeft");
  assert.equal(await now(), "0:05 of 0:24");
  assert.equal(await asked(page, "play_dictation"), 0, "it does not play by itself");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.__preview.sounds);
  assert.equal((await played(page)).from, 5);
  // While it plays, an arrow plays on from there.
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => window.__preview.played.from > 9.9);
  await page.waitForFunction(() => window.__preview.sounds);
  await page.keyboard.press("Home");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.__preview.sounds === false);
  // A moment that was marked is a button in the line.
  await page.click(at("flag-f2"));
  await page.waitForFunction(() => window.__preview.played.from === 9);
  assert.equal(await page.getAttribute(at("flag-f2"), "aria-label"), "Go to the bookmark at 0:09");
});

test("a page at rest draws nothing and has no clock", { skip }, async () => {
  const page = await open("model=ready&long=1");
  await page.evaluate(() => {
    window.drawn = 0;
    for (const name of ["clearRect", "fill"]) {
      const real = CanvasRenderingContext2D.prototype[name];
      CanvasRenderingContext2D.prototype[name] = function (...values) {
        window.drawn += 1;
        return real.apply(this, values);
      };
    }
    const frame = window.requestAnimationFrame;
    window.requestAnimationFrame = (then) => ((window.frames_ = (window.frames_ ?? 0) + 1), frame(then));
  });
  await openRow(page, "long");
  await page.waitForTimeout(1600);
  assert.ok(await page.evaluate(() => window.drawn > 0));
  await page.evaluate(() => (window.drawn = window.frames_ = 0));
  await page.waitForTimeout(600);
  assert.deepEqual(await page.evaluate(() => [window.drawn, window.frames_]), [0, 0]);
});

test("a long dictation is read another way, and Copy copies what is shown", { skip }, async () => {
  const page = await open("model=ready&long=1");
  await openRow(page, "long");
  const tabs = () => page.$$eval(".sheet .tab", (all) => all.map((one) => `${one.textContent}${one.getAttribute("aria-pressed") === "true" ? "*" : ""}`));
  assert.deepEqual(await tabs(), ["Original*", "List", "Tasks", "Email"]);
  await page.click(at("shape-bullets"));
  await page.waitForSelector(".shaped .is-point > li");
  assert.deepEqual(await tabs(), ["Original", "List*", "Tasks", "Email"]);
  await page.click(at("copy"));
  assert.match(await copied(page), /^- So, the first screen: I want it calmer\.\n- One sentence/);
  // Its words are not the ones that were said, so none is put right.
  await press(page, "calmer");
  assert.equal(await page.$(".fix"), null);
  await page.click(at("more-shapes"));
  await page.click(".menu [data-does=shape-post]");
  await page.waitForFunction(() => document.querySelectorAll(".sheet .tab").length === 5);
  assert.deepEqual(await tabs(), ["Original", "List", "Tasks", "Email", "Post*"]);
  await page.click(at("shape-said"));
  await page.waitForSelector(".said.is-open");
  // It keeps its shape while another page is open.
  await page.click(at("shape-action_items"));
  await page.waitForSelector(".is-task");
  await openRow(page, "take-3");
  await openRow(page, "long");
  await page.waitForSelector(".is-task");
});

test("the menu of a short dictation has its shapes, and a way back", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.click(at("more"));
  await page.click(".menu [data-does=shape]");
  await page.click(".menu [data-does=shape-action_items]");
  await page.waitForSelector(".is-task");
  await page.click(at("shape-said"));
  await page.waitForSelector(".said.is-open");
  assert.equal(await page.$(".sheet .tab"), null);
});

test("Continue is there while its time runs, and the longer voice is measured again", { skip }, async () => {
  const page = await open("model=ready&window=3");
  await openRow(page, "take-3");
  assert.ok(await page.$(at("continue")));
  await page.waitForSelector(at("continue"), { state: "detached", timeout: 5000 });

  const longer = await open("model=ready");
  await openRow(longer, "take-3");
  await longer.waitForSelector(".foot-line:not([hidden])");
  assert.equal(await text(longer, ".foot-time"), "0:05");
  await longer.click(at("continue"));
  await isOn(longer, "live");
  await longer.waitForSelector('.record[data-phase="live"]');
  await longer.click(does("stop"));
  await isOn(longer, "dictation");
  assert.match(await said(longer), /printed contract\.Let’s meet on Wednesday at ten\.$/);
  assert.equal(await longer.$$eval('.row[data-id^="take-"]', (all) => all.length), 3, "it is the same dictation");
  await longer.waitForSelector(".foot-line:not([hidden])");
  assert.equal(await text(longer, ".foot-time"), "0:07");
  const seconds = await longer.evaluate(async () => {
    const { voiceOf } = await import("./window/sound.js");
    const { app } = await import("./window/app.js");
    return (await voiceOf(app.history.find(({ id }) => id === "take-3"))).seconds;
  });
  assert.ok(seconds > 6, `${seconds}`);
});

test("a dictation without words can be tried again until it has some", { skip }, async () => {
  const page = await open("model=ready&failed=again");
  await openRow(page, "take-4");
  assert.equal(await said(page), "Nothing recognized");
  assert.equal(await page.$(at("copy")), null, "there are no words to copy or shape");
  assert.ok(await page.$(at("play")), "its sound can be heard");
  await page.click(at("again"));
  await shows(page, ".said", "Writing");
  await page.waitForFunction(() => document.querySelector(".record-note.is-problem span")?.textContent === "Still nothing recognized.");
  await shows(page, ".said", "Nothing recognized");
  assert.ok(await page.isEnabled(at("again")), "its sound is still there");

  const never = await open("model=ready&failed=1&never=1");
  await openRow(never, "take-4");
  assert.equal(await text(never, ".said-until"), "Here only until you quit Ramble.");
  await never.click(at("again"));
  await shows(never, ".said", "Let’s move the call to Thursday.");
  assert.ok(await never.$(at("copy")));
});

test("a locked recording has only sound until Transcribe anyway", { skip }, async () => {
  const page = await open("model=ready&failed=locked");
  await openRow(page, "take-4");
  assert.equal(await said(page), "Another voice");
  assert.equal(await page.$(at("show-text")), null);
  assert.equal(await page.$(at("copy")), null);
  assert.equal(await text(page, at("again")), "Transcribe anyway");
  await page.click(at("again"));
  await shows(page, ".said", "Let’s move the call to Thursday.");
  assert.ok(await page.$(at("copy")));
});

test("what another voice said is covered until it is asked for", { skip }, async () => {
  const page = await open("model=ready&othervoice=1");
  await page.click(does("record"));
  await page.waitForSelector('.record[data-phase="live"]');
  await page.click(does("stop"));
  await isOn(page, "dictation");
  assert.equal(await said(page), "Another voice");
  assert.equal(await page.$(at("copy")), null);
  assert.equal(await page.$(at("continue")), null);
  await page.click(at("show-text"));
  await shows(page, ".said", "Let’s meet on Wednesday at ten.");
  await press(page, "Wednesday");
  assert.equal(await page.$(".fix"), null, "it is only to be read");
  await page.click(at("more"));
  await page.click(".menu [data-does=cover]");
  await shows(page, ".said", "Another voice");
});

test("covered words are shown again where they were", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.click(at("play"));
  await page.waitForFunction(() => window.__preview.sounds);
  await page.click(at("more"));
  await page.click(".menu [data-does=cover]");
  await isOn(page, "covered");
  assert.equal(await text(page, ".sheet .title"), "Your text is hidden");
  assert.equal(await page.$(".said"), null);
  await page.waitForFunction(() => window.__preview.sounds === false);
  await page.click(at("show-text"));
  await isOn(page, "dictation");
  assert.match(await said(page), /^Let’s meet/);
  // A page that was opened covered becomes the page of what was said: a recording too.
  await page.click(at("more"));
  await page.click(".menu [data-does=cover]");
  await openRow(page, "6F9619FF-8B86-4011-B42D-00C04FC964FF");
  await isOn(page, "covered");
  await page.click(at("show-text"));
  await isOn(page, "recording");
});

/** The middle of a control on the screen. */
const middle = async (page, selector) => {
  const { x, y, width, height } = await page.locator(selector).boundingBox();
  return [x + width / 2, y + height / 2];
};
const cover = (page) => page.evaluate(() => import("/window/app.js").then(({ setPreference }) => setPreference("set_cover_history", { enabled: true })));

test("the lines of the voices stay in the list while the words are covered and shown again", { skip }, async () => {
  const page = await open("model=ready");
  // A line that is painted has its width.
  await page.waitForFunction(() => {
    const lines = [...document.querySelectorAll(".row .row-line")];
    return lines.length > 1 && lines.every((line) => line.style.width);
  });
  const stay = (isCovered) =>
    page.evaluate(async (enabled) => {
      const lines = [...document.querySelectorAll(".row .row-line")];
      const { setPreference } = await import("/window/app.js");
      setPreference("set_cover_history", { enabled });
      while (Boolean(document.querySelector(".row .cover")) !== enabled) await new Promise(requestAnimationFrame);
      return [lines.length, lines.filter((line) => line.isConnected).length];
    }, isCovered);
  for (const isCovered of [true, false]) {
    const [before, after] = await stay(isCovered);
    assert.equal(after, before, isCovered ? "covered" : "shown again");
  }
});

test("Show text shows covered words for as long as it is held", { skip }, async () => {
  const page = await open("model=ready&othervoice=1");
  const hold = async () => {
    await page.mouse.move(...(await middle(page, at("show-text"))));
    await page.mouse.down();
    await page.waitForSelector(".said");
    await page.waitForTimeout(450);
    assert.ok(await page.$(".said"), "it is not over while it is held");
  };
  const isCovered = () => page.waitForSelector(".said", { state: "detached" });

  await openRow(page, "take-3");
  await cover(page);
  await isOn(page, "covered");
  await hold();
  assert.match(await said(page), /^Let’s meet/);
  await page.mouse.up();
  await isCovered();
  assert.equal(await text(page, ".sheet .title"), "Your text is hidden");
  // Nobody holds it any more: the pointer went out of the window, or another window came.
  await hold();
  await page.mouse.move(-20, 300);
  await isCovered();
  await page.mouse.up();
  assert.equal(await page.$(".said"), null);
  await hold();
  await page.evaluate(() => dispatchEvent(new Event("blur")));
  await isCovered();
  await page.mouse.up();
  assert.equal(await page.$(".said"), null);
  assert.equal(await page.evaluate(() => window.__TAURI__.core.invoke("preferences").then(({ coverHistory }) => coverHistory)), true);
  // Something else is opened under the hand.
  await hold();
  await page.evaluate(() => import("/window/app.js").then(({ tell }) => tell("hidden")));
  await isOn(page, "home");
  await page.mouse.up();
  // A click shows them for good, and so does a key.
  await openRow(page, "take-3");
  await page.click(at("show-text"));
  await isOn(page, "dictation");
  await page.waitForTimeout(100);
  assert.match(await said(page), /^Let’s meet/);
  assert.equal(await page.$$eval(".sheet .page", (all) => all.length), 1);
  await cover(page);
  await isOn(page, "covered");
  for (const key of ["Enter", "Space"]) {
    await page.focus(at("show-text"));
    await page.keyboard.press(key);
    await isOn(page, "dictation");
    await cover(page);
    await isOn(page, "covered");
  }
  await page.click(at("show-text"));
  await isOn(page, "dictation");

  // The words of another voice are covered on their own page, and shown the same way.
  await page.click(does("record"));
  await page.waitForSelector('.record[data-phase="live"]');
  await page.click(does("stop"));
  await shows(page, ".said", "Another voice");
  await page.mouse.move(...(await middle(page, at("show-text"))));
  await page.mouse.down();
  await shows(page, ".said", "Let’s meet on Wednesday at ten.");
  await page.waitForTimeout(450);
  await page.mouse.up();
  await shows(page, ".said", "Another voice");
  await page.focus(at("show-text"));
  await page.keyboard.press("Enter");
  await shows(page, ".said", "Let’s meet on Wednesday at ten.");
});

test("a recording is copied and covered with the same words as a dictation", { skip }, async () => {
  const page = await open("model=ready&moments=1", { reducedMotion: "reduce" });
  await openRow(page, "6F9619FF-8B86-4011-B42D-00C04FC964FF");
  assert.equal(await text(page, at("copy")), "Copy");
  await page.click(at("tab-moments"));
  assert.equal(await text(page, at("copy")), "Copy");
  await page.click(at("more"));
  assert.equal(await text(page, ".menu [data-does=cover]"), "Hide text");
  await page.click(".menu [data-does=cover]");
  await isOn(page, "covered");
  await page.mouse.move(...(await middle(page, at("show-text"))));
  await page.mouse.down();
  await page.waitForSelector(".sheet .recording");
  await page.waitForTimeout(450);
  await page.mouse.up();
  await page.waitForSelector(".sheet .recording", { state: "detached" });
  await page.click(at("show-text"));
  await isOn(page, "recording");
  // Its name is written in a field like every other one, and stays where it is.
  const nameAt = () => page.$eval(".recording-title :is(button, input)", (node) => {
    const { left, top, height } = node.getBoundingClientRect();
    const { paddingLeft, paddingTop, paddingBottom } = getComputedStyle(node);
    return [left + parseFloat(paddingLeft), top + parseFloat(paddingTop), height - parseFloat(paddingTop) - parseFloat(paddingBottom)].map(Math.round);
  });
  const before = await nameAt();
  await page.click(at("rename"));
  assert.ok(await page.$("input.well.recording-field"));
  assert.deepEqual(await nameAt(), before);
});

test("in the smallest window the words have the room, and the voice stands beside Record", { skip }, async () => {
  for (const [language, query] of [["en", "hour=1&moments=1"], ["de", "long=1"], ["he", "long=1"]]) {
    const page = await open(`model=ready&language=${language}&${query}`, { width: 620, height: 560 });
    const id = query.startsWith("hour") ? "hour" : "long";
    await page.click(does("open-list"));
    await openRow(page, id);
    await page.waitForSelector(".foot-line:not([hidden])");
    const isClear = async (when) => {
      await page.waitForTimeout(100);
      const room = await page.$eval(".has-foot > .page", (node) => node.clientHeight);
      assert.ok(room >= 420, `${language}, ${when}: ${room}`);
      const met = await page.evaluate(() => {
        const record = document.querySelector(".record").getBoundingClientRect();
        const isOver = (box) => box.left < record.right && box.right > record.left && box.top < record.bottom && box.bottom > record.top;
        return [".foot-play", ".foot-place", ".foot-time"].filter((one) => isOver(document.querySelector(one).getBoundingClientRect()));
      });
      assert.deepEqual(met, [], `${language}, ${when}`);
      assert.ok((await page.locator(".foot-place").boundingBox()).width > 90, `${language}, ${when}: there is a line to press`);
    };
    await isClear("at rest");
    // While it records the button is another one, and wider.
    await page.click(does("record"));
    await page.waitForSelector('.record[data-phase="live"]');
    await page.click(does("open-list"));
    await openRow(page, id);
    await isClear("while it records");
  }
});

test("several are copied and deleted together", { skip }, async () => {
  const page = await open("model=ready&failed=1");
  await openRow(page, "take-3");
  await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] });
  await isOn(page, "chosen");
  assert.equal(await text(page, ".sheet .title"), "3 selected");
  await page.click(at("copy"));
  assert.match(await copied(page), /^נפגש[^]+\n\nПоезд[^]+\n\nLet’s meet/);
  await page.click(at("delete"));
  await page.waitForFunction(() => document.querySelectorAll('.row[data-id^="take-"]').length === 1);
  assert.match(await text(page, ".record-note"), /Deleted 3 items\./);
  await page.click(does("undo"));
  await isOn(page, "chosen");
  assert.equal(await text(page, ".sheet .title"), "3 selected");

  // Where there is nothing to copy, there is no Copy.
  await openRow(page, "take-4");
  await page.click('.row[data-id="6F9619FF-8B86-4011-B42D-00C04FC964FF"]', { modifiers: ["Control"] });
  await isOn(page, "chosen");
  assert.equal(await page.$(at("copy")), null);
  assert.ok(await page.$(at("delete")));
});

test("in Hebrew, filtering a selection down to one row gives a singular title", { skip }, async () => {
  const page = await open("model=ready&language=he");
  await openRow(page, "take-3");
  await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] });
  await isOn(page, "chosen");
  assert.match(await text(page, ".sheet .title"), /^נבחרו:/);
  await page.fill("#search", "contract");
  await page.waitForFunction(() => document.querySelectorAll('.row[aria-selected="true"]').length === 1);
  assert.match(await text(page, ".sheet .title"), /^נבחר:/);
});

test("a dictation is deleted from its menu and can come back", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.click(at("more"));
  await page.click(".menu [data-does=delete]");
  await shows(page, ".row[aria-selected=true] .row-head", "Поезд уходит в шесть. Встретимся у третьего вагона.");
  await page.click(does("undo"));
  await shows(page, ".said", "Let’s meet on Wednesday at ten, and bring the printed contract.");
});

test("a dictation whose sound is gone says so", { skip }, async () => {
  const page = await open("model=ready&lecture=1");
  await openRow(page, "silent");
  assert.equal(await text(page, ".foot"), "Audio unavailable");
  assert.equal(await page.$(at("play")), null);
  await press(page, "sound");
  assert.equal(await page.$(at("hear-word")), null);
  assert.equal(await page.inputValue(at("fix")), "sound");
});

test("an hour of words opens at once, and any of them can be put right", { skip }, async () => {
  const page = await open("model=ready&lecture=1");
  for (const id of ["lecture", "lecture-parts"]) {
    const took = await page.evaluate((name) => {
      const from = performance.now();
      const row = document.querySelector(`.row[data-id="${name}"]`);
      for (const type of ["pointerdown", "pointerup", "click"]) row.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0 }));
      document.querySelector(".said").getBoundingClientRect();
      return performance.now() - from;
    }, id);
    assert.ok(took < 250, `${took} ms`);
    const nodes = await page.$$eval(".said *", (all) => all.length);
    assert.ok(nodes < 1000, `${nodes} elements for 9,000 words`);
    // The last word is reached, and the panel is on the screen.
    await page.$eval(".sheet .page", (node) => (node.scrollTop = node.scrollHeight));
    await page.waitForTimeout(100);
    await page.$eval(".sheet .page", (node) => (node.scrollTop = node.scrollHeight));
    const place = await page.evaluate(() => {
      const last = document.querySelector(".said > p:last-of-type").firstChild;
      const range = document.createRange();
      range.setStart(last, last.length - 3);
      range.setEnd(last, last.length - 1);
      const { left, top, height } = range.getBoundingClientRect();
      return [left + 3, top + height / 2];
    });
    await page.mouse.click(...place);
    assert.equal(await page.inputValue(at("fix")), "it");
    const [panel, foot] = await Promise.all([page.locator(".fix").boundingBox(), page.locator(".foot").boundingBox()]);
    assert.ok(panel.y + panel.height <= foot.y, "the panel is above the voice");
    await page.keyboard.press("Escape");
    // The first word is far away, and the arrows bring it back.
    await page.$eval(".sheet .page", (node) => (node.scrollTop = 0));
  }
});

test("nothing is cut or overlaps in a small window, with large text or long words", { skip }, async () => {
  for (const [query, size] of [["long=1&language=de", [620, 560]], ["long=1&language=ru", [700, 600]], ["long=1", [1080, 760]], ["long=1&language=he", [620, 560]]]) {
    const page = await open(`model=ready&${query}`, { width: size[0], height: size[1] });
    await page.evaluate((share) => (document.documentElement.style.fontSize = share), size[0] === 1080 ? "150%" : "100%");
    if (size[0] < 860) await page.click(does("open-list"));
    await openRow(page, "long");
    await page.waitForSelector(".foot-line:not([hidden])");
    await page.waitForTimeout(400); // the list has gone
    const [wide, foot, record, sheet] = await Promise.all([
      page.$eval(".sheet .page", (node) => node.scrollWidth - node.clientWidth), page.locator(".foot").boundingBox(), page.locator(".record-pill").boundingBox(), page.locator(".sheet").boundingBox(),
    ]);
    assert.ok(wide <= 0, `${query}: ${wide} too wide`);
    // In the lowest window it stands beside the button: see the test for the smallest one.
    if (size[0] < 860 && size[1] > 640) assert.ok(foot.y + foot.height <= record.y + 2, `${query}: the voice stands over Record`);
    assert.ok(foot.y + foot.height <= sheet.y + sheet.height + 1);
    await press(page, "calmer");
    const panel = await page.locator(".fix").boundingBox();
    assert.ok(panel.x >= sheet.x && panel.x + panel.width <= sheet.x + sheet.width, `${query}: the panel is on the sheet`);
  }
});
