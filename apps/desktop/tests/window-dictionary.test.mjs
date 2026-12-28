// The page of the dictionary in a browser.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-dictionary.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const inDictionary = async (query, more) => {
  const page = await open(`model=ready&${query}`, more);
  await page.click(does("place-dictionary"));
  await isOn(page, "dictionary");
  return page;
};
const LIST = ".long-list .word-row";
const written = (page) => page.$$eval(`${LIST} .word-written`, (all) => all.map((one) => one.textContent));
const first = (page, word) => page.waitForFunction(([row, wanted]) => document.querySelector(`${row} .word-written`)?.textContent === wanted, [LIST, word]);
const focused = (page) => page.evaluate(() => document.activeElement.dataset.does ?? document.activeElement.localName);
const invoke = (page, command, values) => page.evaluate(([name, what]) => window.__TAURI__.core.invoke(name, what), [command, values]);
const add = async (page, said, text) => {
  await page.fill(does("said"), said);
  await page.fill(does("written"), text);
  await page.keyboard.press("Enter");
};

test("a word is added with the keyboard alone, one after another", { skip }, async () => {
  const page = await inDictionary("");
  await page.focus(does("said"));
  await page.keyboard.type("fig ma");
  await page.keyboard.press("Tab");
  await page.keyboard.type("Figma");
  await page.keyboard.press("Enter");
  await first(page, "Figma");
  assert.equal(await page.inputValue(does("said")), "");
  assert.equal(await focused(page), "said");
  // Only a spelling is enough for a name.
  await page.fill(does("written"), "Bauspiel");
  assert.match(await page.textContent(".word-hint"), /will listen for this word/);
  await page.click(does("add"));
  await first(page, "Bauspiel");
  assert.equal(await page.textContent(`${LIST} .word-said`), "Bauspiel");
});

test("what is wrong with an entry is said beside it, and Add changes a word that is there", { skip }, async () => {
  const page = await inDictionary("");
  const hint = () => page.textContent(".word-hint");
  const height = await page.$eval(".word-form", (form) => form.offsetHeight);
  assert.equal(await hint(), "");
  await page.click(does("add"));
  assert.match(await hint(), /what you say and what Ramble should write/);
  assert.equal(await focused(page), "said");
  await page.fill(does("said"), "Century");
  assert.equal(await hint(), "", "whoever writes is not told what is missing");
  await page.keyboard.press("Enter");
  assert.match(await hint(), /What should Ramble write/);
  assert.equal(await focused(page), "written");
  await page.fill(does("written"), "Sentry");
  assert.match(await hint(), /already in the dictionary/);
  await page.keyboard.press("Enter");
  assert.equal(await asked(page, "add_word"), 0);
  await page.fill(does("written"), "Centaury");
  assert.match(await hint(), /“Sentry” for it now/);
  assert.equal(await page.$eval(".word-form", (form) => form.offsetHeight), height, "nothing under it moved");
  const before = (await invoke(page, "dictionary")).length;
  await page.keyboard.press("Enter");
  await first(page, "Centaury");
  assert.equal((await invoke(page, "dictionary")).length, before);
});

test("a press on a word puts it up to be changed", { skip }, async () => {
  const page = await inDictionary("terms=30");
  await page.click(does("fix-Word 28"));
  assert.equal(await page.inputValue(does("said")), "heard 28");
  assert.equal(await focused(page), "written");
  assert.equal(await page.textContent(".word-hint"), "", "that it is there is no news");
  await page.keyboard.type("Wort 28");
  await page.keyboard.press("Enter");
  await first(page, "Wort 28");
  assert.ok(!(await written(page)).includes("Word 28"));
});

test("a removed word comes back to where it stood", { skip }, async () => {
  const page = await inDictionary("terms=12");
  const before = await written(page);
  await page.click(does(`remove-${before[2]}`));
  await page.waitForSelector(does("undo"));
  assert.match(await page.textContent(".word-back"), /^Removed “heard \d+”\./);
  assert.ok(!(await written(page)).includes(before[2]));
  // The keyboard goes on with the word that stands there now.
  assert.equal(await focused(page), `remove-${before[3]}`);
  await page.click(does("undo"));
  await page.waitForSelector(does("undo"), { state: "hidden" });
  assert.deepEqual(await written(page), before);
  assert.equal(await focused(page), `remove-${before[2]}`);
  // With the keys: gone and back.
  await page.keyboard.press("Enter");
  await page.waitForSelector(does("undo"));
  await page.keyboard.press("Control+z");
  await page.waitForSelector(does("undo"), { state: "hidden" });
  assert.deepEqual(await written(page), before);
});

test("Ctrl+Z follows Russian, German and French layouts without firing on Strg+Y or Ctrl+W", { skip }, async () => {
  const page = await inDictionary("terms=12");
  const before = await written(page);
  const press = (init) => page.evaluate((what) => !document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ctrlKey: true, ...what })), init);
  for (const undoKey of [{ key: "я", code: "KeyZ" }, { key: "z", code: "KeyY" }, { key: "z", code: "KeyW" }]) {
    await page.click(does(`remove-${before[2]}`));
    await page.waitForSelector(does("undo"));
    for (const wrong of [{ key: "y", code: "KeyZ" }, { key: "w", code: "KeyZ" }, { key: "z", code: "KeyZ", altKey: true }]) {
      assert.equal(await press(wrong), false, JSON.stringify(wrong));
      assert.ok(await page.isVisible(does("undo")));
    }
    assert.equal(await press(undoKey), true, JSON.stringify(undoKey));
    await page.waitForSelector(does("undo"), { state: "hidden" });
    assert.deepEqual(await written(page), before);
  }
});

test("of a word that is said in several ways one can go", { skip }, async () => {
  const page = await inDictionary("");
  await page.click(does("remove-Sentry"));
  await page.waitForSelector(".menu");
  await page.click(does("remove-variant"));
  await page.waitForSelector(does("undo"));
  const entries = await invoke(page, "dictionary");
  assert.equal(entries.filter((entry) => entry.written === "Sentry").length, 1);
  await page.click(does("undo"));
  await page.waitForSelector(does("undo"), { state: "hidden" });
  await page.click(does("remove-Sentry"));
  await page.click(does("remove-word"));
  await page.waitForSelector(does("undo"));
  assert.ok(!(await invoke(page, "dictionary")).some((entry) => entry.written === "Sentry"));
  await page.click(does("undo"));
  await page.waitForSelector(does("fix-Sentry"));
  assert.equal((await invoke(page, "dictionary")).filter((entry) => entry.written === "Sentry").length, 2);
});

test("a word from another device takes neither the keyboard nor what is being typed", { skip }, async () => {
  const page = await inDictionary("");
  await page.focus(does("said"));
  await page.keyboard.type("li");
  await invoke(page, "add_word", { spoken: "LI", written: "Li" });
  await emit(page, "devices-changed");
  await page.waitForSelector(does("fix-Li"));
  await page.keyboard.type("sa");
  assert.equal(await page.inputValue(does("said")), "lisa");
  assert.equal(await focused(page), "said");
  // Removing one leaves alone what came after the page was drawn.
  await page.click(does("remove-OpenRamble"));
  await page.waitForSelector(does("undo"));
  assert.ok((await written(page)).includes("Li"));
  // And one that is there already is written in another way.
  const all = (await written(page)).length;
  await add(page, "li", "Lee");
  await first(page, "Lee");
  assert.equal((await written(page)).length, all);
});

test("a word that cannot be kept stays in the fields, and the window says why", { skip }, async () => {
  const page = await inDictionary("broken=1");
  await add(page, "fig ma", "Figma");
  await page.waitForFunction(() => /not enough space/.test(document.querySelector(".record").textContent));
  assert.equal(await page.inputValue(does("written")), "Figma");
  await page.click(does("remove-OpenRamble"));
  await page.waitForTimeout(100);
  assert.ok((await written(page)).includes("OpenRamble"));
  assert.ok(!(await page.isVisible(does("undo"))));
});

test("what was begun waits while another page is looked at, and in another language", { skip }, async () => {
  const page = await inDictionary("");
  await page.fill(does("written"), "Figm");
  await page.click(does("place-home"));
  await isOn(page, "home");
  await page.click(does("place-dictionary"));
  assert.equal(await page.inputValue(does("written")), "Figm");
  await page.click(does("remove-OpenRamble"));
  await page.waitForSelector(does("undo"));
  await page.focus(does("written"));
  await invoke(page, "set_language", { code: "de" });
  await page.waitForFunction(() => document.documentElement.lang === "de");
  assert.equal(await page.inputValue(does("written")), "Figm");
  assert.equal(await focused(page), "written");
  assert.ok(await page.isVisible(does("undo")), "the way back is still there");
  // Another visit has nothing to take back.
  await page.click(does("place-home"));
  await page.click(does("place-dictionary"));
  assert.ok(!(await page.isVisible(does("undo"))));
});

test("thousands of words are a screenful of rows", { skip }, async () => {
  const page = await inDictionary("terms=5000");
  const rows = () => page.$$eval(LIST, (all) => all.length);
  await page.waitForTimeout(200);
  assert.ok((await rows()) <= 80, `${await rows()} rows`);
  const height = await page.$eval(".long-list", (list) => list.offsetHeight);
  await page.$eval(".dictionary", (node) => (node.scrollTop = node.scrollHeight / 2));
  await page.waitForFunction((row) => [...document.querySelectorAll(row)].some((one) => { const { top } = one.getBoundingClientRect(); return top > 0 && top < innerHeight; }), LIST);
  await page.waitForTimeout(200);
  assert.ok((await rows()) <= 120, `${await rows()} rows`);
  assert.ok(Math.abs((await page.$eval(".long-list", (list) => list.offsetHeight)) - height) < height * 0.05);
  // A search finds one among all of them.
  await page.$eval(".dictionary", (node) => (node.scrollTop = 0));
  await page.fill(does("find"), "word 4321");
  await page.waitForFunction((row) => document.querySelectorAll(row).length === 1, LIST);
  await page.fill(does("find"), "nowhere");
  assert.equal(await page.textContent(".words-nothing"), "Nothing found.");
  await page.keyboard.press("Escape");
  await page.waitForFunction((row) => document.querySelectorAll(row).length > 10, LIST);
});

test("an empty dictionary shows an example, and what can be said without teaching", { skip }, async () => {
  const page = await inDictionary("terms=0");
  assert.match(await page.textContent(".words-empty"), /century.*Sentry/);
  assert.ok(!(await page.isVisible(does("find"))));
  assert.equal(await page.$$eval(".spoken-commands .word-row", (all) => all.length), 2);
  await add(page, "fig ma", "Figma");
  await first(page, "Figma");
  assert.ok(!(await page.isVisible(".words-empty")));
});

test("the three dots lead to the devices and to the page that explains", { skip }, async () => {
  const page = await inDictionary("");
  await page.click(does("more") + ".is-quiet");
  await page.click(does("devices"));
  await isOn(page, "settings");
  await page.click(does("place-dictionary"));
  await page.click(does("more") + ".is-quiet");
  await page.click(does("how-it-works"));
  await isOn(page, "guide");
});

test("a damaged dictionary is said here until it is put away", { skip }, async () => {
  const page = await inDictionary("notices=notice.dictionaryDamaged");
  assert.match(await page.textContent(".word-notices"), /was damaged/);
  await page.click(does("put-away"));
  await page.waitForSelector(".word-notices", { state: "hidden" });
  assert.equal(await asked(page, "put_notice_away"), 1);
});

test("nothing is cut and nothing overlaps in the smallest window, in long languages", { skip }, async () => {
  for (const language of ["de", "ru", "he"]) {
    const page = await open(`model=ready&language=${language}&terms=0`, { width: 620, height: 560 });
    await invoke(page, "add_word", { spoken: "maya lindquist from the harbour office", written: "Maya Lindqvist, 12 Harbour Street, second door on the left behind the yard" });
    await invoke(page, "add_word", { spoken: "x".repeat(80), written: "Y".repeat(90) });
    await emit(page, "devices-changed");
    await page.click(does("open-list"));
    await page.click(does("place-dictionary"));
    await isOn(page, "dictionary");
    await page.waitForSelector(LIST);
    const wrong = await page.evaluate(() => {
      const host = document.querySelector(".dictionary");
      const out = [];
      if (host.scrollWidth > host.clientWidth) out.push("it scrolls sideways");
      for (const row of document.querySelectorAll(".word-columns")) {
        const boxes = [...row.children].filter((one) => !one.matches(".word-hint")).map((one) => one.getBoundingClientRect()).sort((one, two) => one.left - two.left);
        boxes.forEach((box, at) => at && box.left < boxes[at - 1].right - 0.5 && out.push(`${row.className} overlaps`));
      }
      return out;
    });
    assert.deepEqual(wrong, [], language);
    await page.context().close();
  }
});
