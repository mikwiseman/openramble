// The frame of the window: the list, the search, Record, and the keys.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/frame.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const texts = (page, selector) => page.$$eval(selector, (all) => all.map((one) => one.textContent));
const phase = (page, name) => page.waitForSelector(`.record[data-phase="${name}"]`);

test("years of dictations are a screenful of rows", { skip }, async () => {
  const page = await open("model=ready&many=3000&recordings=5");
  assert.ok((await page.$$(".row")).length < 30);
  await page.$eval(".list", (list) => (list.scrollTop = list.scrollHeight / 2));
  await page.waitForFunction(() => document.querySelectorAll(".row").length && ![...document.querySelectorAll(".row")].some((row) => row.dataset.id === "take-3"));
  assert.ok((await page.$$(".row")).length < 30);
  await page.focus(".list");
  await page.keyboard.press("End");
  await page.waitForSelector('.row[data-id="old-2999"][aria-selected="true"]');
  assert.equal(await page.getAttribute(".list", "aria-activedescendant"), "row-old-2999");
});

test("a click opens a row, and with Control or Shift several", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] });
  await isOn(page, "chosen");
  assert.equal((await page.$$('.row[aria-selected="true"]')).length, 3);
  await page.click('.row[data-id="take-2"]', { modifiers: ["Control"] });
  assert.equal((await page.$$('.row[aria-selected="true"]')).length, 2);
});

test("the arrows walk the list, and from its top they go to the search", { skip }, async () => {
  const page = await open("model=ready");
  await page.focus(".list");
  await page.keyboard.press("ArrowDown");
  await page.waitForSelector('.row[data-id="take-3"][aria-selected="true"]');
  await page.keyboard.press("ArrowDown");
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]');
  await page.keyboard.press("Shift+ArrowDown");
  await isOn(page, "chosen");
  await page.keyboard.press("Home");
  await page.keyboard.press("ArrowUp");
  assert.equal(await page.evaluate(() => document.activeElement.id), "search");
});

test("what was deleted can come back, and is chosen again", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Delete");
  // What stood after it takes its place.
  await page.waitForSelector('.row[data-id="take-1"][aria-selected="true"]');
  assert.equal(await page.$('.row[data-id="take-2"]'), null);
  assert.match(await page.textContent(".record-note"), /Deleted\./);
  await page.click(does("undo"));
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]');
  assert.equal(await page.$(".record-note"), null);
  await page.keyboard.press("Control+a");
  await page.focus(".list");
  await page.keyboard.press("Control+a");
  await page.keyboard.press("Delete");
  await isOn(page, "home");
  await page.waitForSelector(".nothing");
  await page.keyboard.press("Control+z");
  await isOn(page, "chosen");
});

test("a delete that fails says so, and the row stays", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Delete");
  await page.waitForSelector(".record-note.is-problem");
  assert.ok(await page.$('.row[data-id="take-2"]'));
});

test("a search finds words, settings and the dictionary, wherever one is", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("scope-recordings"));
  await page.keyboard.press("Control+f");
  await page.keyboard.type("contract");
  await page.waitForFunction(() => [...document.querySelectorAll(".row mark")].some((mark) => mark.textContent.toLowerCase() === "contract"));
  assert.equal(await page.getAttribute(does("scope-all"), "aria-pressed"), "true");
  await page.fill("#search", "sentry");
  await page.waitForFunction(() => document.querySelector(".find")?.textContent.includes("Sentry"));
  await page.fill("#search", "keep");
  await page.waitForFunction(() => document.querySelector(".find")?.textContent.includes("Keep my dictations"));
  await page.keyboard.press("Enter");
  await isOn(page, "settings");
  await page.focus("#search");
  await page.fill("#search", "zzzz");
  await page.waitForFunction(() => document.querySelector(".nothing")?.textContent === "Nothing found.");
  await page.keyboard.press("Escape");
  assert.equal(await page.inputValue("#search"), "");
});

test("Record starts, pauses, goes on and keeps what was said", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record"));
  await phase(page, "live");
  await isOn(page, "live");
  await page.waitForFunction(() => document.querySelector(".record-word").textContent === "0:01");
  await page.click(does("pause"));
  await phase(page, "paused");
  const stood = await page.textContent(".record-word");
  await page.waitForTimeout(600);
  assert.equal(await page.textContent(".record-word"), stood);
  await page.click(does("pause"));
  await phase(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");
  await isOn(page, "dictation");
  assert.equal((await page.$$('.row[data-id^="take-"]')).length, 4);
});

test("Record that is held records while it is held", { skip }, async () => {
  const page = await open("model=ready");
  await page.hover(does("record"));
  await page.mouse.down();
  await phase(page, "live");
  await page.waitForTimeout(500);
  await page.mouse.up();
  await phase(page, "paused");
});

test("the computer's sound is asked about once", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await page.waitForSelector(".asks");
  await page.keyboard.press("Escape");
  assert.equal(await page.$(".asks"), null);
  assert.equal(await asked(page, "start_meeting"), 0);
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await page.click(does("yes"));
  await phase(page, "live");
  await page.click(does("flag"));
  await page.click(does("stop"));
  await isOn(page, "recording");
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await phase(page, "live");
});

test("a recording that the tray starts is shown, and its end too", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => window.__TAURI__.core.invoke("start_meeting", { captureSystem: true }));
  await phase(page, "live");
  await isOn(page, "live");
  await page.evaluate(() => window.__TAURI__.core.invoke("stop_meeting"));
  await phase(page, "idle");
  await isOn(page, "recording");
  await emit(page, "tray-asks", "settings");
  await isOn(page, "settings");
});

test("a recording has a name that is written in its row", { skip }, async () => {
  const page = await open("model=ready&recordings=2");
  await page.click(does("scope-recordings"));
  await openRow(page, "recording-0");
  await page.focus(".list");
  await page.keyboard.press("F2");
  await page.keyboard.type("Plans for the shop");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.querySelector('.row[data-id="recording-0"] .row-head').textContent === "Plans for the shop");
});

test("the window lets go of the microphone when it is closed, and opens on Home", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record"));
  await phase(page, "live");
  await emit(page, "window-hidden", null);
  await emit(page, "window-shown", null);
  await phase(page, "paused");
  await isOn(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");
  await emit(page, "window-hidden", null);
  await emit(page, "window-shown", null);
  await isOn(page, "home");
});

test("in a narrow window the list comes over the page and goes when a row is chosen", { skip }, async () => {
  const page = await open("model=ready", { width: 700, height: 620 });
  assert.equal(await page.isVisible(".side"), false);
  await page.click(does("open-list"));
  await page.waitForSelector(".has-list");
  await openRow(page, "take-2");
  await page.waitForSelector(".window:not(.has-list)");
  await isOn(page, "dictation");
});

test("the keys of the web view do nothing", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => {
    window.isSame = true;
  });
  for (const key of ["F5", "Control+r", "Control+Shift+r", "F3", "Control+p", "Alt+ArrowLeft"]) await page.keyboard.press(key);
  assert.equal(await page.evaluate(() => window.isSame), true);
});

test("everything is said again in another language, and right to left", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.evaluate(() => window.__TAURI__.core.invoke("set_language", { code: "he" }));
  await page.waitForFunction(() => document.documentElement.dir === "rtl");
  await isOn(page, "dictation");
  const side = await page.$eval(".side", (node) => node.getBoundingClientRect().left);
  assert.ok(side > 700);
  assert.ok((await texts(page, ".place")).every((text) => text.length));
});
