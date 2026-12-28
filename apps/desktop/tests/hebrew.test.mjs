import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, theBrowser } from "./browser.mjs";

const { open, openBlock, skip } = theBrowser();

test("Hebrew dictation starts off and the choices are independent of the interface", { skip }, async () => {
  const page = await open("model=ready&hebrewFiles=both");
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  assert.match(await page.textContent(does("hebrew")), /Never/);
  for (const choice of ["Auto", "Always", "Never"]) {
    await page.click(does("hebrew"));
    await page.click(`.menu-item:has-text("${choice}")`);
    await page.waitForFunction(([selector, label]) => document.querySelector(selector)?.textContent.includes(label), [does("hebrew"), choice]);
  }
  assert.equal(await asked(page, "set_hebrew"), 3);
  assert.equal(await asked(page, "set_language"), 0);
  assert.equal(await asked(page, "install_model"), 0);
});

test("Hebrew is offered only with its files, and Auto only with the one that hears the language", { skip }, async () => {
  for (const [files, choices] of [["", null], ["&hebrewFiles=1", ["Never", "Always"]], ["&hebrewFiles=both", ["Never", "Auto", "Always"]]]) {
    const page = await open(`model=ready${files}`);
    await page.click(does("place-settings"));
    await isOn(page, "settings");
    assert.equal(await page.locator('[data-setting="hebrew"]').count(), choices ? 1 : 0);
    if (!choices) continue;
    await page.click(does("hebrew"));
    assert.deepEqual((await page.locator(".menu-item").allTextContents()).map((text) => text.trim()), choices);
  }
  // Whoever has it on without the files can turn it off, without being offered an unusable mode.
  for (const [mode, label, choices] of [["always", "Always", ["Never", "Always"]], ["automatic", "Auto", ["Never", "Auto"]]]) {
    const page = await open(`model=ready&hebrew=${mode}`);
    await page.click(does("place-settings"));
    await isOn(page, "settings");
    assert.match(await page.textContent(does("hebrew")), new RegExp(label));
    await page.click(does("hebrew"));
    assert.deepEqual((await page.locator(".menu-item").allTextContents()).map((text) => text.trim()), choices);
    await page.click('.menu-item:has-text("Never")');
    await page.locator('[data-setting="hebrew"]').waitFor({ state: "hidden" });
    assert.deepEqual(await page.evaluate(() => window.__preview.with.set_hebrew), { mode: "off" });
  }
  // When the Hebrew model arrives while Settings is open, the row redraws with Always available.
  const arriving = await open("model=ready&hebrew=automatic", {
    before: () => {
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
    },
  });
  await arriving.click(does("place-settings"));
  await isOn(arriving, "settings");
  await arriving.click(does("hebrew"));
  assert.deepEqual((await arriving.locator(".menu-item").allTextContents()).map((text) => text.trim()), ["Never", "Auto"]);
  await arriving.keyboard.press("Escape");
  await arriving.evaluate(() => {
    window.bends.model_report = (report) => ({ ...report, hebrewReady: true });
  });
  await emit(arriving, "hebrew-paused", null);
  await arriving.waitForFunction(() => import("/window/app.js").then(({ app }) => app.model.hebrewReady === true));
  await arriving.click(does("hebrew"));
  assert.deepEqual((await arriving.locator(".menu-item").allTextContents()).map((text) => text.trim()), ["Never", "Auto", "Always"]);
});

test("a paused automatic choice explains how long it will rest", { skip }, async () => {
  const page = await open("model=ready&hebrew=automatic&hebrewPaused=1");
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  assert.match(await page.textContent('[data-setting="hebrew"]'), /restart Ramble/);
});

test("Not Hebrew sends only the take number and offers recovered words covered", { skip }, async () => {
  const page = await openBlock("block=hebrew");
  assert.equal(await page.textContent("#undo-hebrew"), "Not Hebrew");
  await page.click("#undo-hebrew");
  await page.waitForSelector("#panel");
  assert.deepEqual(await page.evaluate(() => window.__preview.hebrewAction), { take: 8, dismiss: false });
  assert.equal(await page.isVisible("#words"), false);
  assert.equal(await page.isVisible("#waiting-hebrew"), false);
  assert.equal(await asked(page, "take_block_act"), 0);
});

test("a copy-only take can be corrected from the right-to-left panel", { skip }, async () => {
  const page = await openBlock("block=waitingHebrew&language=he");
  assert.equal(await page.getAttribute("html", "dir"), "rtl");
  assert.equal(await page.textContent("#waiting-hebrew"), "לא עברית");
  await page.click("#waiting-hebrew");
  assert.deepEqual(await page.evaluate(() => window.__preview.hebrewAction), { take: 9, dismiss: false });
});

test("a failed reread can be tried again or dismissed", { skip }, async () => {
  const page = await openBlock("block=hebrewRetry");
  assert.equal(await page.textContent("#undo-hebrew"), "Try again");
  await page.click("#keep-hebrew");
  assert.deepEqual(await page.evaluate(() => window.__preview.hebrewAction), { take: 8, dismiss: true });
});
