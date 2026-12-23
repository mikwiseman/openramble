// What went wrong when the window ran in the real app, on Linux: each of these
// faults was seen there first.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/real-window.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { does, isOn, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();

/** So many points of the canvas `selector` are as red as the sun. */
const red = (page, selector) =>
  page.evaluate((name) => {
    const canvas = document.querySelector(name);
    const { data } = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height);
    let sum = 0;
    for (let at = 0; at < data.length; at += 4) {
      if (data[at + 3] > 200 && data[at] > 150 && data[at + 1] < 110) sum += 1;
    }
    return sum;
  }, selector);

test("a recording still has its red sun after another page was open", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record"));
  await isOn(page, "live");
  await page.waitForSelector('.record[data-phase="live"]');
  await page.click(does("place-home"));
  await isOn(page, "home");
  await page.click("#row-live");
  await isOn(page, "live");
  await page.waitForTimeout(1500);
  assert.ok((await red(page, ".live-reeds")) > 100);
});

test("Escape in the name of a recording leaves the name as it was", { skip }, async () => {
  const page = await open("model=ready&recordings=2");
  await page.click(does("scope-recordings"));
  const row = page.locator(".row").first();
  await row.click();
  await isOn(page, "recording");
  const before = await row.innerText();
  await page.focus(".list");
  await page.keyboard.press("F2");
  await page.waitForSelector(".list input");
  await page.keyboard.type("Half a na");
  await page.keyboard.press("Escape");
  await page.waitForSelector(".list input", { state: "detached" });
  assert.equal(await row.innerText(), before);
});

test("the window opens while the sound system does not answer", { skip }, async () => {
  const page = await open("model=ready", {
    before: () => {
      const silent = ["voice_lock_status", "microphones", "microphone"];
      let tauri;
      Object.defineProperty(window, "__TAURI__", {
        get: () => tauri,
        set(next) {
          const { invoke } = next.core;
          next.core.invoke = (command, ...more) => (silent.includes(command) ? new Promise(() => {}) : invoke(command, ...more));
          tauri = next;
        },
      });
    },
  });
  await isOn(page, "home");
  assert.match(await page.textContent(".sentence"), /Hold/);
  await page.waitForSelector(".row");
});
