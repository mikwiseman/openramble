// Home and the picture of the year: the sentence whose words are settings, what
// needs the person, and the days.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-home.test.mjs

import assert from "node:assert/strict";
import { readdirSync } from "node:fs";
import { afterEach, test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";

const { open: opened, skip } = theBrowser();
const pages = [];
const open = async (...how) => {
  const page = await opened(...how);
  page.setDefaultTimeout(8000);
  pages.push(page);
  return page;
};
// A page that stays open goes on being asked for.
afterEach(() => Promise.all(pages.splice(0).map((page) => page.context().close())));
const LANGUAGES = readdirSync(new URL("../src-tauri/l10n/", import.meta.url)).filter((name) => name.endsWith(".json") && name !== "notes.json").map((name) => name.slice(0, -5));

const says = (page, selector, text) => page.waitForFunction(([selector, text]) => document.querySelector(selector)?.innerText.replace(/\s+/g, " ").includes(text), [selector, text]);
const focused = (page) => page.evaluate(() => document.activeElement.dataset.does ?? null);
const isDown = (page, is) => page.waitForSelector(`.home-key${is ? "" : ":not("}.is-down${is ? "" : ")"}`);
const key = (page, type, code = "ControlRight") => page.evaluate(([type, code]) => dispatchEvent(new KeyboardEvent(type, { code, bubbles: true })), [type, code]);
const choices = (page) => page.$$eval('[role^="menuitem"]', (all) => all.map((one) => one.innerText.trim().replaceAll("\n", " | ")));
const chosen = (page) => page.$eval('[role^="menuitem"][aria-checked="true"]', (one) => one.innerText.trim());
const field = (page) => page.$eval(does("days"), (one) => one.getAttribute("aria-valuetext"));

// ---------- the sentence ----------

test("the first page says how it works in one sentence, and its words are settings", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  await says(page, ".sentence", "Hold right Ctrl and speak. USB-C Microphone hears only you.");
  await says(page, ".home-under", "Ramble types where your cursor is, in any app.");
  assert.equal(await page.getAttribute(does("key"), "aria-label"), "Dictation key: right Ctrl");
  assert.equal(await page.$(".home-need"), null);
});

test("another dictation key is chosen in the sentence, with the hand or the keyboard", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("key"));
  assert.deepEqual(await choices(page), ["Right Ctrl", "Right Alt", "Right Shift", "Left Ctrl"]);
  await page.click(does("key-rightAlt"));
  await says(page, ".sentence", "Hold right Alt and speak.");
  assert.equal(await focused(page), "key", "the keyboard is where it was");
  await page.keyboard.press("Enter");
  assert.equal(await chosen(page), "Right Alt");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("Enter");
  await says(page, ".sentence", "Hold right Shift and speak.");
  assert.equal(await asked(page, "set_dictation_hotkey"), 2);
});

test("the drawn key goes down with the real one, and the words appear while they are said", { skip }, async () => {
  const page = await open("model=ready");
  await key(page, "keydown");
  await isDown(page, true);
  await emit(page, "take-phase", "listening");
  await says(page, ".home-under", "Let go when you are done.");
  await emit(page, "live-words", { words: "One two three four five six seven eight nine ten eleven" });
  await says(page, ".home-said", "One two three");
  assert.equal(await page.textContent(".home-said .is-quiet"), "One two ", "the newest words are dark");
  assert.ok(await page.isHidden(".home-under"));
  assert.equal(await page.$eval(".home-foot", (foot) => getComputedStyle(foot).pointerEvents), "none");
  await emit(page, "take-phase", "writing");
  await key(page, "keyup");
  await isDown(page, false);
  await emit(page, "take-phase", "idle");
  await says(page, ".home-under", "Ramble types where your cursor is");
  assert.equal(await page.textContent(".home-said"), "", "and nothing of them stays on the page");
});

test("while it writes and before the first words it says so", { skip }, async () => {
  const page = await open("model=ready");
  await emit(page, "take-phase", "listening");
  await isDown(page, true);
  await emit(page, "take-phase", "writing");
  await says(page, ".home-under", "Writing");
});

test("with the hands free it says how to stop", { skip }, async () => {
  const page = await open("model=ready");
  await key(page, "keydown");
  await key(page, "keyup");
  await key(page, "keydown");
  await emit(page, "take-phase", "listening");
  await key(page, "keyup");
  await emit(page, "take-phase", "handsFree");
  await says(page, ".home-under", "Press right Ctrl when you are done.");
  await isDown(page, false);
});

test("words that are covered in the list are not shown while they are said either", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(async () => (await import("/window/app.js")).setPreference("set_cover_history", { enabled: true }));
  await emit(page, "take-phase", "listening");
  await emit(page, "live-words", { words: "Something private" });
  await says(page, ".home-under", "Let go when you are done.");
  assert.ok(await page.isVisible(".home-under"));
  assert.equal(await page.textContent(".home-said"), "");
});

test("the key that is held with the mouse records, as Record does when it is held", { skip }, async () => {
  const page = await open("model=ready");
  await page.hover(does("key"));
  await page.mouse.down();
  await isDown(page, true);
  await page.waitForSelector('.record[data-phase="live"]');
  await page.waitForTimeout(400);
  await page.mouse.up();
  await page.waitForSelector('.record[data-phase="paused"]');
  assert.equal(await page.$('[role="menu"]'), null);
});

test("a short press on the key only opens its menu", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("key"));
  await page.waitForSelector('[role="menu"]');
  await page.waitForTimeout(300);
  assert.equal(await asked(page, "library_record"), 0);
});

test("the microphone is chosen in the sentence, and the list is read anew", { skip }, async () => {
  const page = await open("model=ready");
  const before = await asked(page, "microphones");
  await page.click(does("microphone"));
  assert.equal(await asked(page, "microphones"), before + 1);
  assert.deepEqual(await choices(page), ["System default | USB-C Microphone", "USB-C Microphone", "Internal Microphone", "Headset of Nora"]);
  await page.click(does("microphone-headset"));
  await says(page, ".sentence", "Headset of Nora hears everyone.");
  await page.click(does("microphone"));
  assert.equal(await chosen(page), "Headset of Nora");
  await page.click(does("microphone-default"));
  await says(page, ".sentence", "USB-C Microphone hears everyone.");
});

test("a chosen microphone that is gone is said", { skip }, async () => {
  const page = await open("model=ready&chosenMicrophone=podcast");
  await page.waitForSelector(".home-under .is-problem");
  await says(page, ".home-under", "isn’t connected");
  await page.click(does("microphone"));
  assert.equal(await chosen(page), "Podcast Microphone");
});

test("only a voice that was taught can be heard alone", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("who"));
  assert.deepEqual(await choices(page), ["Only me", "Everyone", "Add my voice…"]);
  await page.click(does("who-only"));
  await isOn(page, "voice");
  assert.equal(await asked(page, "set_voice_lock_enabled"), 0);

  const taught = await open("model=ready&voicelock=on");
  await taught.click(does("who"));
  await taught.click(does("who-everyone"));
  await says(taught, ".sentence", "hears everyone.");
  await taught.click(does("who"));
  await taught.click(does("who-only"));
  await says(taught, ".sentence", "hears only you.");
});

test("a voice that is being learned is heard with everyone's, and it says how far it is", { skip }, async () => {
  const page = await open("model=ready&voicelock=learning");
  await says(page, ".sentence", "hears everyone.");
  await says(page, ".home-under", "Learning your voice: 5 of 12 seconds.");
});

// ---------- what needs the person ----------

test("the model is asked for, comes, and can be called off", { skip }, async () => {
  const page = await open("model=missing");
  await says(page, ".home-need", "Download the speech model to start dictating.");
  assert.match(await page.textContent(".home-need"), /MB to download/);
  await page.focus(does("need"));
  await page.keyboard.press("Enter");
  await says(page, ".home-need", "Downloading the speech model.");
  assert.equal(await focused(page), "need", "the keyboard stays on the card");
  await page.waitForFunction(() => document.querySelector('.home-need [role="progressbar"]').ariaValueNow > 0);
  assert.match(await page.textContent(".need-far"), /MB/);
  // The card stands while the numbers in it move.
  const kept = await page.evaluate(async () => {
    const card = document.querySelector(".home-need");
    await new Promise((later) => setTimeout(later, 400));
    return card.isConnected;
  });
  assert.ok(kept);
  await page.keyboard.press("Enter");
  await says(page, ".home-need", "Download the speech model to start dictating.");
  await page.click(does("need"));
  await page.waitForSelector(".home-need", { state: "detached" });
});

test("a download that stops arriving says so", { skip }, async () => {
  const page = await open("model=missing&stall=1");
  await page.click(does("need"));
  await page.waitForFunction(() => document.querySelector('.home-need [role="progressbar"]')?.ariaValueNow >= 45);
  await page.waitForTimeout(400);
  await page.evaluate(() => {
    const now = performance.now.bind(performance);
    performance.now = () => now() + 11_000;
  });
  await page.waitForSelector(".home-need .is-stalled");
  await says(page, ".need-far", "MB, waiting for the network");
});

test("a damaged model says so and offers the download", { skip }, async () => {
  const page = await open("model=damaged");
  await says(page, ".home-need", "The speech model is damaged. Download it again.");
  assert.equal(await page.textContent(".home-need button"), "Download");
});

test("a newer model can wait", { skip }, async () => {
  const page = await open("model=previous");
  await says(page, ".home-need", "New speech model");
  await page.click(does("not-now"));
  await page.waitForSelector(".home-need", { state: "detached" });
  await page.reload();
  await page.waitForSelector(".home");
  await page.waitForTimeout(300);
  assert.equal(await page.$(".home-need"), null, "it is not asked again");
});

test("a dictation key without a model shows where to get it", { skip }, async () => {
  const page = await open("model=missing");
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await emit(page, "tray-problem", { id: "voice.missing" });
  await isOn(page, "home");
  await page.waitForSelector(does("need"));
});

test("a microphone that is off leads to the switch, and is found again when the person comes back", { skip }, async () => {
  const page = await open("model=ready&microphone=off");
  await says(page, ".home-need", "The microphone is off for Ramble.");
  await emit(page, "window-focus", false);
  await page.click(does("need"));
  assert.equal(await asked(page, "open_microphone_settings"), 1);
  await emit(page, "window-focus", true);
  await page.waitForSelector(".home-need", { state: "detached" });
});

test("without a microphone it says so, and looks again when it is asked", { skip }, async () => {
  const page = await open("model=ready&microphone=missing");
  await says(page, ".home-need", "Ramble cannot find a microphone.");
  const before = await asked(page, "microphones");
  await page.click(does("need"));
  await page.waitForFunction((before) => window.__preview.asked.microphones > before, before);
});

test("a key that falls silent is said on the open page", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => {
    window.__preview.notices.push("notice.keyStopped");
    window.__preview.emit("notices-changed");
  });
  await says(page, ".home-need", "Ramble doesn’t notice the dictation key. Quit Ramble and open it again.");
  assert.equal(await page.textContent(does("need")), "Quit Ramble");
  await page.click(does("need"));
  assert.equal(await page.evaluate(() => window.__preview.quit), true);
});

test("where no key can be watched the page says how to get one", { skip }, async () => {
  const page = await open("model=ready&nokey=1");
  await page.waitForSelector(".need-steps li:nth-child(4)");
  assert.equal(await page.$(does("key")), null);
  await says(page, ".home-under", "X11");
  await says(page, ".sentence", "USB-C Microphone hears everyone.");
});

test("a desktop that can do less is not promised more", { skip }, async () => {
  const page = await open("model=ready&notices=notice.toggleOnly,notice.clipboardOnly");
  await says(page, ".home-under", "press the dictation key once to start and again to stop");
  await says(page, ".home-under", "press Ctrl+V to paste");
  assert.doesNotMatch(await page.textContent(".home-under"), /Your words land/);
});

test("files that cannot be opened are said once", { skip }, async () => {
  const page = await open("model=ready&notices=notice.filesClosed,notice.historyDamaged,notice.numbersDamaged");
  await says(page, ".home-need", "Ramble can’t open some of its files right now.");
  await page.click(does("need"));
  await says(page, ".home-need", "The file with your dictations was damaged. Ramble brought back what it could.");
  await page.click(does("need"));
  await says(page, ".home-need", "The file with your numbers was damaged.");
  await page.click(does("need"));
  await page.waitForSelector(".home-need", { state: "detached" });
  assert.deepEqual(await page.evaluate(() => window.__preview.notices), []);
});

test("words that did not land wait here until they are copied or put away", { skip }, async () => {
  const page = await open("model=ready&block=waitingCopied");
  await emit(page, "take-phase", "waiting");
  await says(page, ".home-need", "Let’s meet on Wednesday at ten");
  await page.click(does("need"));
  await says(page, ".home-need", "Copied");
  await page.click(does("not-now"));
  assert.equal(await asked(page, "take_block_later"), 1);
  await emit(page, "take-phase", "idle");
  await page.waitForSelector(".home-need", { state: "detached" });

  const unkept = await open("model=ready&block=waitingUnkept");
  await emit(unkept, "take-phase", "waiting");
  await says(unkept, ".home-need", "Couldn’t save this dictation.");
  assert.equal(await unkept.$(does("not-now")), null, "nothing else has them, so they cannot be put away");
});

test("copying waiting words from Home uses the waiting-word command and keeps them pending on failure", { skip }, async () => {
  const page = await open("model=ready&block=waitingUnkept");
  await emit(page, "take-phase", "waiting");
  await says(page, ".home-need", "Let’s meet on Wednesday at ten");
  await page.click(does("need"));
  await says(page, ".home-need", "Copied");
  assert.equal(await asked(page, "take_block_copy"), 1);
  assert.equal(await asked(page, "copy_history_text"), 0);
  assert.deepEqual(await page.evaluate(() => window.__preview.with.take_block_copy), {
    words: "Let’s meet on Wednesday at ten, and bring the printed contract.",
  });
  await emit(page, "take-phase", "idle");
  await page.waitForSelector(".home-need", { state: "detached" });

  const broken = await open("model=ready&block=waitingUnkept&broken=1");
  await emit(broken, "take-phase", "waiting");
  await broken.click(does("need"));
  assert.equal(await asked(broken, "take_block_copy"), 1);
  await broken.waitForSelector(".record-note.is-problem");
  assert.equal(await broken.textContent(does("need")), "Copy");
  assert.ok(await broken.isVisible(".home-need"));
});

test("somebody who is not heard alone any more learns why", { skip }, async () => {
  const page = await open("model=ready&voicelock=gone");
  await says(page, ".sentence", "hears everyone.");
  await says(page, ".home-need", "“Only me” needs");
  await page.click(does("need"));
  await page.waitForSelector(".home-need", { state: "detached" });
  await says(page, ".sentence", "hears only you.");

  const unreadable = await open("model=ready&voicelock=unreadable");
  await says(unreadable, ".home-need", "Ramble can’t read your saved voice.");
  await unreadable.click(does("need"));
  await isOn(unreadable, "voice");
});

// ---------- the days ----------

test("before the first dictation there is bare ground and a sentence", { skip }, async () => {
  const page = await open("model=ready&numbers=none");
  await says(page, ".home-first", "Dictate something, and your numbers appear here.");
  assert.equal(await page.$(does("numbers")), null);
});

test("the numbers say what was saved, and the keys read out the days", { skip }, async () => {
  const page = await open("model=ready");
  await says(page, does("numbers"), "saved, compared with typing · 5 days in a row");
  await page.focus(does("days"));
  await page.keyboard.press("End");
  const today = await field(page);
  await page.keyboard.press("ArrowLeft");
  assert.notEqual(await field(page), today);
  await page.keyboard.press("PageDown");
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "75");
  // What a screen reader hears stands over the field.
  const [date, words] = (await field(page)).split(/, (?=[\d,]+ words?$)/);
  await says(page, does("numbers"), `${words} ${date}`);
  await page.keyboard.press("Home");
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "0");
  await page.keyboard.press("Tab");
  await says(page, does("numbers"), "saved, compared with typing");
});

test("the hand reads the days out too, and a click opens what was said on one", { skip }, async () => {
  const page = await open("model=ready");
  const box = await (await page.waitForSelector(does("days"))).boundingBox();
  const side = await page.$eval(does("days"), (one) => parseFloat(getComputedStyle(one).paddingInlineStart));
  const step = (box.width - side * 2) / 84;
  const over = (day) => [box.x + side + step * (day + 0.5), box.y + box.height - 20];
  await page.mouse.move(...over(83));
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "83");
  await page.mouse.move(...over(10));
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "10");
  await page.mouse.click(...over(10));
  await isOn(page, "home"); // nothing of that day is kept
  await page.mouse.click(...over(83));
  await isOn(page, "dictation");
  await page.waitForSelector('.row[data-id="take-3"][aria-selected="true"]');
});

test("right to left the days run the other way", { skip }, async () => {
  const page = await open("model=ready&language=he");
  await page.focus(does("days"));
  await page.keyboard.press("ArrowRight");
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "82");
  await page.keyboard.press("ArrowLeft");
  assert.equal(await page.getAttribute(does("days"), "aria-valuenow"), "83");
});

// ---------- the picture of the year ----------

test("a year is a picture that can be saved, and Escape goes back to the numbers", { skip }, async () => {
  const page = await open("model=ready");
  await page.focus(does("numbers"));
  await page.keyboard.press("Enter");
  await isOn(page, "year");
  assert.equal(await focused(page), "save");
  await says(page, ".year-facts", "Words per minute 148");
  await says(page, ".year-facts", "Time saved");
  await says(page, ".year-facts", "Days in a row 5");
  await says(page, ".year-note", "typing 53 words a minute. Only numbers, kept on your own devices.");
  assert.match(await page.getAttribute(".year-paper", "aria-label"), /^[\d,]+ words, /);
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.__preview.picture);
  const [width, height] = await page.evaluate(() => {
    const picture = new DataView(window.__preview.picture);
    return [picture.getUint32(16), picture.getUint32(20)];
  });
  assert.deepEqual([width, height], [2160, 2700]);
  await says(page, ".year-news", "The picture is in Downloads.");
  assert.equal(await focused(page), "save", "the keyboard is not lost while it is saved");
  await page.keyboard.press("Escape");
  await isOn(page, "home");
  assert.equal(await focused(page), "numbers", "and it comes back to where it was");
  await page.click(does("year"));
  await isOn(page, "year");
  await page.click(does("done"));
  await isOn(page, "home");
  assert.equal(await focused(page), "year");
});

test("a picture that cannot be saved is said", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await page.click(does("year"));
  await page.click(does("save"));
  await page.waitForSelector(".record-note.is-problem");
  assert.equal(await page.textContent(".year-news"), "");
});

// ---------- the whole page ----------

/** Counts the pictures and the slow clocks of the page from its start on. */
async function counted(query, size) {
  const page = await open(query, size);
  await page.addInitScript(() => {
    window.clocks = new Set();
    window.drawings = 0;
    const { setInterval, clearInterval, requestAnimationFrame } = window;
    window.setInterval = (work, wait) => {
      const clock = setInterval(work, wait);
      if (wait >= 1000) window.clocks.add(clock);
      return clock;
    };
    window.clearInterval = (clock) => {
      window.clocks.delete(clock);
      clearInterval(clock);
    };
    window.requestAnimationFrame = (draw) => {
      window.drawings += 1;
      return requestAnimationFrame(draw);
    };
  });
  await page.reload();
  await page.waitForSelector(".window");
  return page;
}
const drawings = (page) => page.evaluate(() => window.drawings);
async function isAtRest(page, what) {
  const before = await drawings(page);
  await page.waitForTimeout(500);
  assert.equal(await drawings(page), before, `${what} draws nothing`);
  assert.equal(await page.evaluate(() => window.clocks.size), 0, `${what} has no clock`);
}

test("Home and the year draw only while something moves", { skip }, async () => {
  const page = await counted("model=ready");
  await page.waitForTimeout(1500);
  await isAtRest(page, "Home");
  await emit(page, "take-phase", "listening");
  const before = await drawings(page);
  await page.waitForTimeout(300);
  assert.ok((await drawings(page)) > before + 5, "the reeds move with the voice");
  await emit(page, "take-phase", "idle");
  await page.waitForTimeout(2500);
  await isAtRest(page, "Home after a dictation");
  await page.click(does("year"));
  await page.waitForTimeout(2000);
  await isAtRest(page, "the year");
});

test("a window that nobody sees draws no reeds", { skip }, async () => {
  const page = await counted("model=ready");
  await page.waitForTimeout(1500);
  await emit(page, "window-hidden", null);
  await page.waitForTimeout(300);
  const before = await drawings(page);
  await emit(page, "take-phase", "listening");
  await emit(page, "live-words", { words: "Somewhere else" });
  await page.waitForTimeout(500);
  assert.equal(await drawings(page), before);
  await emit(page, "take-phase", "idle");
  await emit(page, "window-shown", null);
  await page.waitForFunction((before) => window.drawings > before, before);
  await says(page, does("numbers"), "words");
});

test("without motion the days stand at once", { skip }, async () => {
  const page = await counted("model=ready", { reducedMotion: "reduce" });
  await page.waitForSelector(does("days"));
  await page.waitForTimeout(150);
  await isAtRest(page, "Home");
});

test("whatever Tab reaches has a name and shows that it is reached", { skip }, async () => {
  for (const [query, press] of [["model=missing"], ["model=ready&notices=notice.filesClosed"], ["model=ready", "year"]]) {
    const page = await open(query);
    if (press) await page.click(does(press));
    await page.evaluate(() => document.activeElement.blur());
    const reached = [];
    for (let i = 0; i < 24; i += 1) {
      await page.keyboard.press("Tab");
      const at = await page.evaluate(() => {
        const node = document.activeElement;
        if (!node.closest(".page")) return null;
        const name = node.getAttribute("aria-label") || node.innerText || node.title;
        return { what: node.dataset.does, name: Boolean(name?.trim()), ring: getComputedStyle(node).outlineStyle !== "none" };
      });
      if (!at) continue;
      if (reached.includes(at.what)) break;
      reached.push(at.what);
      assert.ok(at.name, `${at.what} has no name`);
      assert.ok(at.ring, `${at.what} shows no focus`);
    }
    assert.deepEqual(press ? reached.sort().reverse() : reached, press ? ["save", "done"] : ["key", "microphone", "who", "need", "numbers", "year", "days"]);
  }
});

test("in the smallest window and in any language nothing is cut", { skip }, async () => {
  const page = await open("model=ready", { width: 620, height: 560 });
  for (const language of LANGUAGES) {
    await page.goto(page.url().replace(/(&language=\w+)?$/, `&language=${language}`));
    await page.waitForSelector(does("numbers"));
    await page.evaluate(() => Promise.all([document.fonts.ready, ...document.querySelector(".home-words").getAnimations().map((one) => one.finished)]));
    const over = await page.$eval(".home", (home) => [home.scrollHeight - home.clientHeight, home.scrollWidth - home.clientWidth]);
    assert.deepEqual(over, [0, 0], language);
    const crossed = await page.evaluate(() => {
      const box = (selector) => document.querySelector(selector).getBoundingClientRect();
      return box(".home-words").bottom > box(".home-over").top + 1;
    });
    assert.ok(!crossed, `${language}: the words stand over the numbers`);
  }
});

test("a card in a small window can be read to its end", { skip }, async () => {
  for (const query of ["model=ready&microphone=off&language=de", "model=ready&nokey=1&language=ru", "model=previous&language=fr"]) {
    const page = await open(query, { width: 620, height: 560 });
    await page.waitForSelector(".home-need");
    const [wide, card, numbers] = await page.evaluate(() => {
      const box = (selector) => document.querySelector(selector).getBoundingClientRect();
      const home = document.querySelector(".home");
      return [home.scrollWidth - home.clientWidth, box(".home-need").bottom, box(".home-over").top];
    });
    assert.equal(wide, 0, query);
    assert.ok(card <= numbers, `${query}: the numbers cover the card`);
  }
});
