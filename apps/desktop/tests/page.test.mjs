// The app's pages in a real browser, with preview.mjs in place of the app's
// own side.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/page.test.mjs
//
// Playwright is found through NODE_PATH, and CHROMIUM names another browser.
// Without Playwright these tests are skipped.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readdirSync } from "node:fs";
import { createRequire } from "node:module";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";

let chromium;
try {
  ({ chromium } = createRequire(import.meta.url)("playwright"));
} catch {
  // no browser here
}
const skip = chromium ? false : "Playwright is not installed";
const tables = fileURLToPath(new URL("../src-tauri/l10n", import.meta.url));
const languages = readdirSync(tables).filter((name) => /^[a-z]{2}\.json$/.test(name)).map((name) => name.slice(0, 2));

let server, home, browser;
const troubles = [];

before(async () => {
  if (skip) return;
  const port = 20000 + (process.pid % 20000);
  server = spawn(process.execPath, [fileURLToPath(new URL("./preview.mjs", import.meta.url)), String(port)], { stdio: ["ignore", "pipe", "inherit"] });
  await new Promise((ready, failed) => {
    server.stdout.once("data", ready);
    server.once("exit", () => failed(new Error("preview.mjs did not start")));
  });
  home = `http://localhost:${port}/index.html`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
});

after(async () => {
  await browser?.close();
  server?.kill();
});

async function open(query, { width = 800, height = 590 } = {}) {
  const context = await browser.newContext({ viewport: { width, height } });
  const page = await context.newPage();
  page.on("pageerror", (error) => troubles.push(`${query}: ${error.message}`));
  page.on("console", (line) => { if (["error", "warning"].includes(line.type())) troubles.push(`${query}: ${line.text()}`); });
  await page.goto(`${home}?platform=win11&${query}&voicelock=on`);
  return page;
}

const phase = (page, name) => page.waitForSelector(`#take-record[data-phase="${name}"]`, { state: "attached" });
const middle = (page) => page.$eval("#take-record", (button) => {
  const box = button.getBoundingClientRect();
  return Math.round(box.top + box.height / 2);
});

test("the microphone does not stay open behind another page", { skip }, async () => {
  const page = await open("model=ready");
  await page.focus("#take-record");
  await page.keyboard.press("Enter");
  await phase(page, "live");
  await page.click("#nav-history");
  await phase(page, "paused");
  await page.context().close();
});

const voiceSettings = async (page) => {
  await page.click("#nav-settings");
  await page.click("#tab-settings-voiceLock");
};
const says = (page, node, text) => page.waitForFunction(([id, wanted]) => document.getElementById(id).textContent === wanted, [node, text]);

test("a known voice stays until the new one is whole", { skip }, async () => {
  const page = await open("model=ready");
  await voiceSettings(page);
  await says(page, "voice-lock-detail", "Knows your voice");
  await says(page, "voice-lock-teach", "Teach again");
  await page.click("#voice-lock-teach");
  await page.click("#teach-start");
  await says(page, "teach-counter", "0 of 12 s");
  await says(page, "teach-counter", "4 of 12 s");
  await page.click("#teach-skip");
  await says(page, "voice-lock-detail", "Knows your voice");
  await page.click("#nav-stage");
  await says(page, "stage-voice-lock-label", "Only me");
  await page.context().close();
});

test("a voice that cannot be read or saved is said, and can be taught", { skip }, async () => {
  const page = await open("model=ready&voicelock=unreadable&teach=fails");
  await says(page, "stage-voice-lock-label", "Everyone here");
  await voiceSettings(page);
  await says(page, "voice-lock-detail", "Ramble cannot read your voice profile. Teach it your voice again.");
  assert.ok(await page.isVisible("#voice-lock-reset"));
  await page.click("#nav-stage");
  await page.click("#stage-voice-lock");
  await page.click("#teach-start");
  await page.waitForSelector("#teach-feedback:not([hidden])");
  assert.match(await page.textContent("#teach-feedback"), /not enough space/);
  assert.ok(await page.isEnabled("#teach-start"));
  await page.context().close();
});

test("a voice that is not taught yet goes on where the last lesson stopped", { skip }, async () => {
  const page = await open("model=ready&voicelock=off");
  await voiceSettings(page);
  await says(page, "voice-lock-detail", "Teach your voice once. Voice Lock knows it on every microphone.");
  await page.click("#voice-lock-teach");
  await page.click("#teach-start");
  await says(page, "teach-counter", "4 of 12 s");
  await page.click("#teach-skip");
  await page.click("#voice-lock-teach");
  await page.click("#teach-start");
  await says(page, "teach-counter", "4 of 12 s");
  await page.waitForSelector("#settings-voiceLock:not([hidden])", { state: "visible" });
  await says(page, "voice-lock-detail", "Knows your voice");
  assert.ok(await page.isChecked("#voice-lock"));
  await page.context().close();
});

test("the red button stays where it is through a whole take", { skip }, async () => {
  for (const size of [{ width: 800, height: 590 }, { width: 520, height: 480 }]) {
    for (const language of ["en", "de"]) {
      const page = await open(`model=ready&language=${language}`, size);
      await phase(page, "idle");
      const places = [await middle(page)];
      await page.hover("#take-record");
      await page.mouse.down();
      await phase(page, "live");
      places.push(await middle(page));
      await page.waitForTimeout(600);
      await page.mouse.up();
      await phase(page, "paused");
      places.push(await middle(page));
      await page.click("#take-done");
      await phase(page, "idle");
      places.push(await middle(page));
      assert.ok(Math.max(...places) - Math.min(...places) <= 2, `${language} ${size.width}: ${places}`);
      await page.context().close();
    }
  }
});

test("Ctrl+N starts a recording from any page, and never ends one", { skip }, async () => {
  const page = await open("model=ready");
  for (const from of ["#nav-history", "#nav-settings"]) {
    await page.click(from);
    await page.keyboard.press("Control+n");
    await phase(page, "live");
    assert.ok(await page.isVisible("#view-stage"));
    await page.keyboard.press("Control+n");
    await page.waitForTimeout(100);
    assert.equal(await page.getAttribute("#take-record", "data-phase"), "live");
    await page.click("#take-record");
    await phase(page, "idle");
  }
  await page.context().close();
});

test("Ctrl+F and Ctrl+K search History, on a Russian keyboard too", { skip }, async () => {
  const page = await open("model=ready");
  const chord = (key, code) => page.evaluate(([key, code]) => !document.activeElement.dispatchEvent(
    new KeyboardEvent("keydown", { key, code, ctrlKey: true, bubbles: true, cancelable: true })), [key, code]);
  for (const press of [() => page.keyboard.press("Control+f"), () => page.keyboard.press("Control+k"), () => chord("а", "KeyF")]) {
    await page.click("#nav-stage");
    await press();
    await page.waitForFunction(() => document.activeElement.id === "history-search");
  }
  assert.ok(await chord("f", "KeyF"), "the browser's own search stays closed");
  assert.ok(!await chord("b", "KeyB"), "other chords are left alone");
  await page.context().close();
});

test("the web view's own keys and menu do not reach a recording", { skip }, async () => {
  const page = await open("model=ready");
  const refused = (kind, init, where = "body") => page.evaluate(([kind, init, where]) => {
    const Kind = kind === "contextmenu" ? MouseEvent : KeyboardEvent;
    return !document.querySelector(where).dispatchEvent(new Kind(kind, { bubbles: true, cancelable: true, ...init }));
  }, [kind, init, where]);
  for (const init of [
    { key: "F5", code: "F5" },
    { key: "r", code: "KeyR", ctrlKey: true },
    { key: "к", code: "KeyR", ctrlKey: true },
    { key: "R", code: "KeyR", ctrlKey: true, shiftKey: true },
    { key: "p", code: "KeyP", ctrlKey: true },
    { key: "ArrowLeft", code: "ArrowLeft", altKey: true },
  ]) assert.ok(await refused("keydown", init), JSON.stringify(init));
  for (const init of [
    { key: "r", code: "KeyR" },
    { key: "ArrowLeft", code: "ArrowLeft" },
    { key: "a", code: "KeyA", ctrlKey: true },
    { key: "v", code: "KeyV", ctrlKey: true, shiftKey: true },
    { key: "Control", code: "ControlLeft", ctrlKey: true },
  ]) assert.ok(!await refused("keydown", init), JSON.stringify(init));
  assert.ok(await refused("contextmenu", {}));
  assert.ok(!await refused("contextmenu", {}, "#history-search"), "a field keeps its menu");
  await page.context().close();
});

test("the keys wait while something else asks", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  await page.click("#open-numbers");
  await page.keyboard.press("Control+n");
  await page.waitForTimeout(100);
  assert.equal(await page.getAttribute("#take-record", "data-phase"), "idle");
  await page.context().close();
  const first = await open("first=1&model=ready");
  await first.keyboard.press("Control+n");
  await first.waitForTimeout(100);
  assert.ok(await first.isVisible("#view-onboarding"));
  assert.equal(await first.getAttribute("#take-record", "data-phase"), "idle");
  await first.context().close();
});

test("a row in History answers to Ctrl+C and Space", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  const row = page.locator("#history .history > li:has([data-does=play]):has([data-does=copy])").first();
  await row.focus();
  await page.keyboard.press("Control+c");
  await page.waitForFunction((node) => node.querySelector("[data-does=copy]").classList.contains("is-done"), await row.elementHandle());
  const name = () => row.locator("[data-does=play]").getAttribute("aria-label");
  const before = await name();
  await page.keyboard.press("Space");
  await page.waitForFunction(([node, was]) => node.querySelector("[data-does=play]").getAttribute("aria-label") !== was, [await row.elementHandle(), before]);
  await page.context().close();
});

test("nothing is deleted at the first press", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  const rows = page.locator("#view-history .history > li");
  const all = await rows.count();
  const remove = rows.first().locator("[data-does=delete]");
  await rows.first().hover();
  await remove.click();
  await page.waitForTimeout(500);
  assert.equal(await rows.count(), all);
  await page.keyboard.press("Escape");
  await remove.click();
  await page.waitForTimeout(500);
  assert.equal(await rows.count(), all, "Escape takes the question back");
  await remove.click();
  await page.waitForFunction((count) => document.querySelectorAll("#view-history .history > li").length === count, all - 1);
  await page.context().close();
});

test("a change in the dictionary leaves alone what came after the page was drawn", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-settings");
  await page.click("#tab-settings-dictionary");
  const rows = page.locator("#terms tr");
  await rows.first().waitFor();
  const all = await rows.count();
  const gone = (await rows.first().locator("td").first().innerText()).trim();
  await page.evaluate(() => window.__TAURI__.core.invoke("add_word", { spoken: "li", written: "Li" }));
  await rows.first().hover();
  await rows.first().locator("[data-does=delete]").click();
  await page.waitForFunction((word) => !document.querySelector("#terms").innerText.includes(word), gone);
  assert.equal(await rows.count(), all);
  await page.click("#open-add-term");
  await page.fill("#term-spoken", "LI");
  await page.fill("#term-written", "Lee");
  await page.click("#add-term");
  await page.waitForFunction(() => document.querySelector("#terms").innerText.includes("Lee"));
  assert.equal(await rows.count(), all, "a word that is there is written in another way");
  await page.context().close();
});

test("a dictation that failed can be tried again until it has words", { skip }, async () => {
  const page = await open("model=ready&failed=again");
  await page.click("#nav-history");
  const row = page.locator("#view-history .history > li").first();
  assert.equal(await row.locator(".said").textContent(), "Nothing recognized");
  assert.equal(await row.locator("[data-does=copy], [data-does=shape]").count(), 0, "there are no words to copy or shape");
  await row.locator("[data-does=again]").click();
  await page.waitForSelector("#history-problem:not([hidden])");
  assert.equal((await page.textContent("#history-problem")).trim(), "Still nothing recognized.");
  assert.equal(await row.locator("[data-does=again]").count(), 1, "its sound is still there");
  await page.context().close();

  const never = await open("model=ready&failed=1&never=1");
  await never.click("#nav-history");
  const held = never.locator("#view-history .history > li").first();
  assert.equal(await held.locator(".until").textContent(), "Here only until you quit Ramble.");
  await held.locator("[data-does=again]").click();
  await never.waitForFunction(() => !document.querySelector("#view-history .is-wordless"));
  assert.match(await held.locator(".said").textContent(), /Thursday/);
  await never.context().close();
});

test("a copy that fails is said", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await page.click("#nav-history");
  await page.locator("#view-history .history > li").first().hover();
  await page.locator("#view-history .history [data-does=copy]").first().click();
  await page.waitForFunction(() => document.querySelector("#history-problem").innerText.trim() !== "");
  await page.context().close();
});

// The hints are in the system's own font, and a wider one makes a line more of
// them. No system's font is wider than the one with letters of one width.
test("the first page has room to spare in the smallest window, in any language", { skip }, async () => {
  for (const language of languages) {
    const page = await open(`model=ready&language=${language}`, { width: 520, height: 480 });
    await phase(page, "idle");
    await page.evaluate(() => {
      document.documentElement.style.setProperty("--system", "monospace");
      return document.fonts.ready;
    });
    const over = await page.$eval("#content-scroll", (box) => [box.scrollHeight - box.clientHeight, box.scrollWidth - box.clientWidth]);
    assert.deepEqual(over, [0, 0], language);
    const spare = await page.$eval("#view-stage", (stage) => {
      const given = stage.getBoundingClientRect().height;
      stage.style.minHeight = 0;
      return given - stage.getBoundingClientRect().height;
    });
    assert.ok(spare >= 16, `${language}: ${spare} px to spare`);
    await page.context().close();
  }
});

test("a damaged file is said where its things are, until it is put away", { skip }, async () => {
  const places = [
    ["history", "meeting-toggle", ["#nav-history"]],
    ["numbers", "numbers-close", ["#nav-history", "#open-numbers"]],
    ["settings", "nav-settings", ["#nav-settings"]],
    ["dictionary", "open-add-term", ["#nav-settings", "#tab-settings-dictionary"]],
    ["devices", "add-device", ["#nav-settings", "#tab-settings-dictionary"]],
  ];
  const page = await open("model=ready");
  for (const [file, next, way] of places) {
    const id = `notice.${file}Damaged`;
    const block = page.locator(`[data-notice="${id}"]`);
    // Found while the window is open, and said when the person comes by.
    await page.evaluate((id) => window.__preview.notices.push(id), id);
    for (const press of way) await page.click(press);
    await block.waitFor();
    await block.getByRole("button", { name: "Close" }).press("Enter");
    await block.waitFor({ state: "hidden" });
    assert.equal(await page.evaluate(() => document.activeElement.id), next, `${file}: the keyboard goes on from here`);
    await page.keyboard.press("Escape");
    await page.click("#nav-stage");
    for (const press of way) await page.click(press);
    assert.ok(await block.isHidden(), `${file}: said once`);
    await page.keyboard.press("Escape");
  }
  await page.context().close();
});

test("a button under the pointer stays readable", { skip }, async () => {
  for (const platform of ["win11", "linux"]) {
    for (const colorScheme of ["light", "dark"]) {
      const page = await open(`first=1&model=ready&platform=${platform}`);
      await page.emulateMedia({ colorScheme, reducedMotion: "reduce" });
      await page.click("#welcome-start");
      for (const button of ["#wizard-back", "#teach-start"]) {
        const look = () => page.$eval(button, (node) => {
          const pen = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
          const { color, background, backgroundColor } = getComputedStyle(node);
          const light = [getComputedStyle(document.body).backgroundColor, backgroundColor, color].map((paint) => {
            pen.fillStyle = paint;
            pen.fillRect(0, 0, 1, 1);
            return [...pen.getImageData(0, 0, 1, 1).data].slice(0, 3).map((part) => part / 255)
              .map((part) => (part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4))
              .reduce((sum, part, i) => sum + part * [0.2126, 0.7152, 0.0722][i], 0);
          }).slice(1);
          return { background, contrast: (Math.max(...light) + 0.05) / (Math.min(...light) + 0.05) };
        });
        const still = await look();
        await page.hover(button);
        await page.$eval(button, (node) => Promise.all(node.getAnimations().map((change) => change.finished)));
        const under = await look();
        assert.notEqual(under.background, still.background, `${button} answers on ${platform}, ${colorScheme}`);
        assert.ok(under.contrast >= 4.5, `${button} on ${platform}, ${colorScheme}: ${under.contrast.toFixed(1)}`);
      }
      await page.context().close();
    }
  }
});

test("whatever Tab reaches has a name and shows that it is reached", { skip }, async () => {
  for (const view of [[], ["#nav-history"], ["#nav-settings"], ["#nav-settings", "#tab-settings-voiceLock"], ["#nav-settings", "#tab-settings-dictionary"], ["#nav-settings", "#tab-settings-history"], ["#nav-settings", "#tab-settings-about"]]) {
    const page = await open("model=ready&devices=known");
    for (const press of view) await page.click(press);
    await page.evaluate(() => document.activeElement.blur());
    const seen = new Set();
    for (let i = 0; i < 30; i += 1) {
      await page.keyboard.press("Tab");
      const at = await page.evaluate(() => {
        const node = document.activeElement;
        if (node === document.body) return null;
        const name = node.getAttribute("aria-label") || node.labels?.[0]?.innerText || node.innerText || node.title;
        return { what: node.id || node.className || node.tagName, name: Boolean(name?.trim()), ring: getComputedStyle(node).outlineStyle !== "none" };
      });
      if (!at) break;
      seen.add(at.what);
      assert.ok(at.name, `${view.at(-1) ?? "first page"}: ${at.what} has no name`);
      assert.ok(at.ring, `${view.at(-1) ?? "first page"}: ${at.what} shows no focus`);
    }
    assert.ok(seen.size >= 2, `${view.at(-1) ?? "first page"}: Tab reaches the page`);
    await page.context().close();
  }
});

// The window is hidden and not closed, so this page lives as long as Ramble.
test("a page at rest has no clock and draws nothing", { skip }, async () => {
  const context = await browser.newContext({ viewport: { width: 800, height: 590 } });
  const page = await context.newPage();
  // The preview's own clocks are faster than a second.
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
  await page.goto(`${home}?platform=win11&model=ready&voicelock=on`);
  await says(page, "stage-voice-lock-label", "Only me");
  const clocks = () => page.evaluate(() => window.clocks.size);
  await page.click("#nav-history");
  await page.waitForTimeout(500);
  assert.equal(await clocks(), 0);
  const drawn = await page.evaluate(() => window.drawings);
  await page.waitForTimeout(700);
  assert.equal(await page.evaluate(() => window.drawings), drawn);

  await page.click("#meeting-toggle");
  await page.waitForSelector("#meeting-toggle.is-recording");
  assert.equal(await clocks(), 1, "a recording has its second hand");
  await page.click("#meeting-toggle");
  await page.waitForSelector("#meeting-toggle:not(.is-recording)");
  await page.waitForFunction(() => window.clocks.size === 0);
  await context.close();
});

test("nothing went wrong on the way", { skip }, () => {
  assert.deepEqual(troubles, []);
});

test("an opened recording plays, from a word and from the field, and stops when it closes", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  await page.click(".meeting-head");
  const button = page.locator(".player [data-does=play]");
  const time = () => page.$eval(".player-time", (node) => node.textContent);
  const until = (text) => page.waitForFunction((text) => document.querySelector(".player-time").textContent === text, text);
  await page.waitForSelector(".player-field:not([hidden])");
  assert.equal(await time(), "00:00");
  assert.equal(await page.$$eval(".is-now", (all) => all.length), 0, "nothing is being said before it plays");

  // A word: the second line runs from 12 to 21 seconds, and "disk" is its last.
  const text = page.locator(".utterance-text").nth(1);
  await text.scrollIntoViewIfNeeded();
  const word = await text.evaluate((node) => {
    const range = document.createRange();
    range.setStart(node.firstChild, node.textContent.indexOf("disk") + 1);
    range.setEnd(node.firstChild, node.textContent.indexOf("disk") + 2);
    const box = range.getBoundingClientRect();
    return { x: box.left + box.width / 2, y: box.top + box.height / 2 };
  });
  await page.mouse.click(word.x, word.y);
  await until("00:20");
  assert.equal(await button.getAttribute("aria-label"), "Pause");
  assert.match(await page.$eval(".is-now", (node) => node.textContent), /Sounds great/);

  // Another list drawn over it leaves the sound alone.
  await page.evaluate(() => window.__preview.emit("meetings-changed"));
  await until("00:21");
  await button.click();
  await page.waitForSelector(".player [aria-label=Play]");
  const at = await time();
  await page.waitForTimeout(200);
  assert.equal(await time(), at, "a pause stays where it is");

  await page.focus(".player-field");
  await page.keyboard.press("End");
  assert.equal(await time(), "03:04");
  assert.equal(await page.getAttribute(".player-field", "aria-valuetext"), "03:04");
  await page.keyboard.press("Home");
  await page.keyboard.press("Enter");
  await page.waitForSelector(".player [aria-label=Pause]");
  assert.equal(await time(), "00:00");

  await page.click(".meeting-head");
  await page.waitForFunction(() => !document.querySelector(".player") && !window.__preview.sounds);
  await page.context().close();
});

test("a recording that cannot be played says why", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await page.click("#nav-history");
  await page.click(".meeting-head");
  await page.click(".player [data-does=play]");
  await page.waitForFunction(() => document.body.innerText.includes("Couldn’t play the recording: no speakers"));
  assert.equal(await page.getAttribute(".player [data-does=play]", "aria-label"), "Play");
  await page.context().close();
});

test("a key that falls silent is said on the open page", { skip }, async () => {
  const page = await open("model=ready");
  const says = "Ramble doesn’t notice the dictation key. Quit Ramble and open it again.";
  await page.evaluate(() => {
    window.__preview.notices.push("notice.keyStopped");
    window.__preview.emit("notices-changed");
  });
  await page.waitForFunction((says) => document.querySelector("#view-stage").innerText.includes(says), says);
  assert.equal(await page.$eval("#limits", (list) => list.textContent), says, "and it stands among the limits in Settings");
  await page.context().close();
});

test("where there is no tray, Quit is in Settings", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-settings");
  assert.equal(await page.isVisible("#quit"), false, "the tray has it");
  await page.context().close();

  const bare = await open("model=ready&notray=1");
  await bare.click("#nav-settings");
  assert.equal(await bare.isVisible("#login-note"), false, "nothing waits in a tray that is not there");
  await bare.click("#quit");
  assert.equal(await bare.evaluate(() => window.__preview.quit), true);
  await bare.context().close();
});

test("About says which version runs and leads to new ones", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await page.click("#nav-settings");
  await page.click("#tab-settings-about");
  assert.match(await page.textContent("#settings-about .t-head"), /Ramble 0\.56\.1/);
  await page.click("#new-versions");
  await page.waitForSelector("#website-problem:not([hidden])");
  assert.equal((await page.textContent("#website-problem")).trim(), "Couldn’t open ramble.is: no browser");
  await page.context().close();
});

const wordPlace = (page, id, word) => page.$eval(`#history [data-id="${id}"] .said`, (node, wanted) => {
  const range = document.createRange();
  const at = node.firstChild.data.indexOf(wanted);
  range.setStart(node.firstChild, at);
  range.setEnd(node.firstChild, at + wanted.length);
  const box = range.getBoundingClientRect();
  return { x: box.left + box.width / 2, y: box.top + box.height / 2, right: box.right };
}, word);

test("a word of a dictation is put right with a press, and taught where it is a name", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  const row = '#history [data-id="take-2"]';
  const press = async (word, by = 0) => {
    const { x, y, right } = await wordPlace(page, "take-2", word);
    await page.mouse.click(by ? right + by : x, y);
  };
  // Beside the last word nothing is meant.
  await press("вагона", 60);
  assert.equal(await page.$(`${row} .word-fix`), null);

  // A double click means the same as one, and the hand stays in the field.
  const { x, y } = await wordPlace(page, "take-2", "третьего");
  await page.mouse.dblclick(x, y);
  assert.ok(await page.$eval(`${row} .word-fix .field`, (field) => field === document.activeElement));
  assert.equal(await page.inputValue(`${row} .word-fix .field`), "третьего");
  assert.equal(await page.textContent(`${row} .is-fixing`), "третьего");
  assert.ok(await page.isDisabled(`${row} .word-fix .btn.content`), "nothing has changed yet");
  assert.equal(await page.isChecked(`${row} .word-fix .tog`), false);
  await page.keyboard.type("Третьякова");
  assert.ok(await page.isChecked(`${row} .word-fix .tog`), "nobody says it otherwise");
  // A new dictation draws the list again, and what is typed stays.
  await page.evaluate(() => window.__preview.emit("history-changed", null));
  await page.waitForTimeout(100);
  assert.equal(await page.inputValue(`${row} .word-fix .field`), "Третьякова");
  await page.keyboard.press("Enter");
  await page.waitForSelector(`${row} .word-fix`, { state: "detached" });
  assert.equal(await page.textContent(`${row} .said`), "Поезд уходит в шесть. Встретимся у Третьякова вагона.");
  await page.waitForFunction(() => document.getElementById("terms").textContent.includes("Третьякова"));

  // An ordinary word is a fix of this place, and Escape changes nothing.
  await press("Встретимся");
  await page.keyboard.type("Увидимся");
  assert.equal(await page.isChecked(`${row} .word-fix .tog`), false);
  await page.keyboard.press("Escape");
  assert.equal(await page.$(`${row} .word-fix`), null);
  assert.match(await page.textContent(`${row} .said`), /Встретимся/);
  await page.context().close();
});

test("a word can be put right with the keyboard alone, and a refusal is said", { skip }, async () => {
  const page = await open("model=ready&broken");
  await page.click("#nav-history");
  const row = '#history [data-id="take-3"]';
  await page.focus(row);
  await page.keyboard.press("Enter");
  const fixing = () => page.textContent(`${row} .is-fixing`);
  assert.equal(await fixing(), "Let’s");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowDown");
  assert.equal(await fixing(), "on");
  await page.keyboard.press("ArrowUp");
  assert.equal(await fixing(), "meet");
  await page.keyboard.type("greet");
  await page.keyboard.press("ArrowDown");
  assert.equal(await fixing(), "meet", "what is typed is not lost to an arrow");
  await page.keyboard.press("Enter");
  await page.waitForSelector("#history-problem:not([hidden])");
  assert.equal(await page.inputValue(`${row} .word-fix .field`), "greet");
  await page.keyboard.press("Escape");
  assert.ok(await page.$eval(row, (item) => item === document.activeElement));
  await page.context().close();
});

test("a dictation can be heard, from its beginning or from the word that is put right", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  const play = async (id) => {
    await page.hover(`#history [data-id="${id}"]`); // its tools show under the pointer
    await page.click(`#history [data-id="${id}"] [data-does="play"]`);
  };
  const label = (id, wanted) => page.waitForFunction(([take, text]) => document.querySelector(`#history [data-id="${take}"] [data-does="play"]`).title === text, [id, wanted]);
  const played = () => page.evaluate(() => window.__preview.played);
  await play("take-3");
  await label("take-3", "Pause");
  assert.deepEqual(await played(), { id: "take-3", from: 0, share: null });
  await page.waitForTimeout(300);
  await play("take-3");
  await label("take-3", "Play");
  await play("take-3");
  assert.ok((await played()).from > 0.1, "it goes on from where it was");
  // Another one takes over, and only one of them plays.
  await play("take-2");
  await label("take-2", "Pause");
  await label("take-3", "Play");
  const { x, y } = await wordPlace(page, "take-2", "Встретимся");
  await page.mouse.click(x, y);
  await page.waitForFunction(() => window.__preview.played.share > 0.3 && window.__preview.played.share < 0.6);
  await label("take-2", "Pause");
  await page.click("#nav-stage");
  await page.waitForFunction(() => window.__preview.sounds === false);
  await page.context().close();
});

test("a dictation leaves a line, and a press on it plays from there", { skip }, async () => {
  for (const language of ["en", "he"]) {
    const page = await open(`model=ready&language=${language}`);
    await page.click("#nav-history");
    const line = page.locator('#history [data-id="take-3"] .voice-line canvas');
    /** How much ink is on the line. */
    const ink = () => line.evaluate((canvas) => {
      const { data } = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height);
      return data.reduce((sum, value, at) => (at % 4 === 3 ? sum + value : sum), 0);
    });
    await line.waitFor();
    const whole = await ink();
    assert.ok(whole > 0, "it is drawn");
    const { x, y, width } = await line.boundingBox();
    const near = 0.25; // from where the line begins
    await page.mouse.click(language === "he" ? x + width * (1 - near) : x + width * near, y + 11);
    await page.waitForFunction(() => window.__preview.sounds);
    const { from, share } = await page.evaluate(() => window.__preview.played);
    assert.ok(from > 0.9 && from < 1.6 && share === null, `${language}: a quarter of 4.4 seconds, not ${from}`);
    assert.ok((await ink()) < whole * 0.7, "what was not heard yet is pale");
    // The other rows get theirs when the list has come to rest.
    await page.waitForFunction(() => document.querySelectorAll("#history .voice-line canvas").length === 3);
    // A list that is drawn again never stands there without its lines.
    const drawn = await page.evaluate(async () => {
      document.getElementById("toggle-history-cover").click();
      while (document.querySelector("#history .said")) await new Promise(requestAnimationFrame);
      // This is told of the same picture, just before it is painted.
      await new Promise((told) => new ResizeObserver(told).observe(document.body));
      return document.querySelectorAll("#history .voice-line canvas").length;
    });
    assert.equal(drawn, 3, "and covered words keep them");
    await page.context().close();
  }
});

test("a long History keeps no more lines than the screen shows", { skip }, async () => {
  const page = await open("model=ready&many=300");
  await page.click("#nav-history");
  const lines = page.locator("#history .voice-line canvas");
  await lines.first().waitFor();
  await page.evaluate(async () => {
    const list = document.getElementById("content-scroll");
    while (list.scrollTop + list.clientHeight < list.scrollHeight - 5) {
      list.scrollTop += list.clientHeight;
      await new Promise(requestAnimationFrame);
    }
  });
  await page.locator("#history li:last-child .voice-line canvas").last().waitFor();
  await page.waitForTimeout(200);
  assert.ok((await lines.count()) < 20, `${await lines.count()} lines`);
  await page.context().close();
});

test("a year is a picture that can be saved, and Escape goes back to the numbers", { skip }, async () => {
  const page = await open("model=ready");
  const focused = () => page.evaluate(() => document.activeElement.dataset.part ?? document.activeElement.id);
  await page.click("#nav-history");
  await page.focus("#open-numbers");
  await page.keyboard.press("Enter");
  assert.equal(await focused(), "field", "the keys read out the days at once");
  await page.keyboard.press("Escape");
  await page.click("#open-numbers");
  assert.equal(await focused(), "numbers", "a hand sees no ring");
  await page.click('[data-part="year"]');
  assert.equal(await focused(), "save");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.__preview.picture);
  const [width, height] = await page.evaluate(() => {
    const picture = new DataView(window.__preview.picture);
    return [picture.getUint32(16), picture.getUint32(20)];
  });
  assert.deepEqual([width, height], [2160, 2700]);
  await page.getByText("The picture is in Downloads.").waitFor();
  assert.equal(await focused(), "save", "the keyboard is not lost while it is saved");
  await page.keyboard.press("Escape");
  assert.equal(await focused(), "year");
  await page.keyboard.press("Escape");
  assert.ok(await page.locator("#numbers").isHidden());
  await page.context().close();
});

test("a copy from the tray that failed is said in the window", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => window.__preview.emit("tray-problem", { id: "error.copy", with: { detail: "no clipboard" } }));
  await page.waitForFunction(() => document.body.innerText.includes("Couldn’t copy the text: no clipboard"));
  await page.context().close();
});

test("a dictation key without a model shows where to get it", { skip }, async () => {
  const page = await open("model=ready");
  await page.click("#nav-history");
  await page.evaluate(() => window.__preview.emit("tray-problem", { id: "voice.missing" }));
  await page.waitForFunction(() => !document.querySelector("#view-stage").hidden);
  await page.context().close();
});

// ---------- a big library ----------
// What is counted here is work and not time: rows drawn, commands sent, words
// written. A slow machine gives the same numbers as a fast one.

const inHistory = async (query, size) => {
  const page = await open(`model=ready&${query}`, size);
  await page.click("#nav-history");
  await page.waitForFunction(() => document.querySelector("#history .meeting-head"));
  return page;
};
const rowsOf = (page) => page.$$eval("#history .history > li", (all) => all.map((row) => row.dataset.id));
/** Waits until the page has nothing to do. */
const rest = (page) => page.evaluate(() => new Promise((done) => setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(done)), 200)));
const pictures = (page) => page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
/** How many rows are put into the list while `act` runs, by their dictation. */
async function drawnBy(page, act) {
  await page.evaluate(() => {
    window.drawn = [];
    window.watcher?.disconnect();
    window.watcher = new MutationObserver((changes) => {
      for (const { addedNodes } of changes) for (const node of addedNodes) if (node.matches?.("li[data-id]")) window.drawn.push(node.dataset.id);
      for (const { addedNodes } of changes) for (const node of addedNodes) window.drawn.push(...[...(node.querySelectorAll?.("li[data-id]") ?? [])].map((row) => row.dataset.id));
    });
    window.watcher.observe(document.getElementById("view-history"), { childList: true, subtree: true });
  });
  await act();
  await rest(page);
  // One that is drawn light and then whole counts once.
  return page.evaluate(() => [...new Set(window.drawn)]);
}
const isInView = (page, id) => page.$eval(`#history [data-id="${id}"]`, (row) => {
  const [box, view] = [row.getBoundingClientRect(), document.getElementById("content-scroll").getBoundingClientRect()];
  return box.top >= view.top - 1 && box.bottom <= view.bottom + 1;
});

test("of thousands of dictations only those near the window are drawn whole", { skip }, async () => {
  const page = await inHistory("many=2000&recordings=50");
  await rest(page);
  const ids = await rowsOf(page);
  assert.equal(ids.length, 2054, "all of them are in the list");
  const whole = () => page.$$eval("#history .acts", (all) => all.length);
  assert.ok((await whole()) < 60, `${await whole()} rows with tools`);
  assert.match(await page.textContent('#history [data-id="old-1999"]'), /1999\. Bring the printed contract/, "the words of a far one are there to be found");

  const laidOut = await page.$$eval("#history .history > li > *", (all) => all.filter((one) => one.checkVisibility({ contentVisibilityAuto: true })).length);
  assert.ok(laidOut < 300, `${laidOut} parts of rows are laid out`);

  // While the list moves nothing is built, and where it comes to rest the rows get their tools.
  assert.deepEqual(await drawnBy(page, () => page.evaluate(async () => {
    const box = document.getElementById("content-scroll");
    for (let at = 0; at < 40_000; at += 800) {
      box.scrollTo(0, at);
      await new Promise(requestAnimationFrame);
    }
    window.watcher.disconnect();
  })), []);
  const seen = await page.$$eval("#history .history > li", (all) => {
    const view = document.getElementById("content-scroll").getBoundingClientRect();
    return all.filter((row) => row.getBoundingClientRect().bottom > view.top && row.getBoundingClientRect().top < view.bottom).map((row) => Boolean(row.querySelector(".acts")));
  });
  assert.ok(seen.length > 3 && seen.every(Boolean), String(seen));

  // Coming back does not cost what was read before.
  await page.click("#nav-stage");
  await page.click("#nav-history");
  await rest(page);
  assert.ok((await whole()) < 60, `${await whole()} rows with tools`);
  await page.context().close();
});

test("a row becomes whole without a jump", { skip }, async () => {
  for (const [query, isCovered] of [["many=300&recordings=20"], ["many=300&recordings=20&language=he"], ["many=300&recordings=20", true]]) {
    const page = await inHistory(query);
    if (isCovered) await page.evaluate(async () => {
      document.getElementById("cover-history").click();
      while (document.querySelector("#history .said")) await new Promise(requestAnimationFrame);
    });
    // Its box, and the bars over its words.
    const seenIn = (rows) => rows.map(({ id, top, bottom, bars }) => [id, top, bottom, bars]);
    const inView = () => page.$$eval("#history .history > li", (all) => {
      const view = document.getElementById("content-scroll").getBoundingClientRect();
      return all.map((row) => ({ id: row.dataset.id, isWhole: Boolean(row.querySelector(".acts")), top: row.getBoundingClientRect().top, bottom: row.getBoundingClientRect().bottom,
        bars: [...row.querySelectorAll(".cover-bars i")].map((bar) => [bar.getBoundingClientRect().left, bar.getBoundingClientRect().width].map(Math.round).join()) }))
        .filter(({ top, bottom }) => bottom > view.top && top < view.bottom);
    });
    for (let at = 1500; at < 16_000; at += 2500) {
      await page.$eval("#content-scroll", (box, at) => box.scrollTo(0, at), at);
      await pictures(page);
      const far = await inView();
      await rest(page);
      let whole = await inView();
      for (let again = 0; again < 50 && !whole.every(({ isWhole }) => isWhole); again += 1) {
        await rest(page); // a busy computer takes its time
        whole = await inView();
      }
      assert.ok(far.length > 3 && whole.every(({ isWhole }) => isWhole), `${query}, at ${at}`);
      assert.deepEqual(seenIn(whole), seenIn(far), `${query}, at ${at}`);
      assert.equal(whole.some(({ bars }) => bars.length > 0), Boolean(isCovered));
    }
    await page.context().close();
  }
});

test("the times of a day are equally wide, so that the lines beside them begin at one edge", { skip }, async () => {
  for (const [language, widest] of [["en", /^12:58\sAM$/], ["ru", /^00?:58$/]]) {
    const page = await inHistory(`many=60&language=${language}`);
    assert.match(await page.evaluate(() => JSON.parse(getComputedStyle(document.getElementById("history")).getPropertyValue("--widest-time"))), widest);
    await rest(page);
    const widths = await page.$$eval("#history .moment", (all) => all.map((one) => Math.round(one.getBoundingClientRect().width)));
    assert.ok(widths.length > 3);
    assert.equal(new Set(widths).size, 1, String(widths));
    await page.context().close();
  }
});

test("Settings offers to delete dictations only when there are any", { skip }, async () => {
  const page = await open("model=ready&empty=1");
  const isOffered = () => page.$eval("#history-delete", (row) => !row.hidden);
  assert.equal(await isOffered(), false);
  await page.context().close();
  // The page as it comes, before it has asked for anything.
  const still = await (await browser.newContext({ javaScriptEnabled: false })).newPage();
  await still.goto(home);
  assert.notEqual(await still.getAttribute("#history-delete", "hidden"), null);
  await still.context().close();
});

test("under the pointer a row has its tools at once", { skip }, async () => {
  const page = await inHistory("many=300&recordings=20");
  await page.$eval("#content-scroll", (box) => box.scrollTo(0, 5000));
  await pictures(page);
  const { x, y, id } = await page.evaluate(() => {
    const row = document.elementFromPoint(400, 400).closest(".is-far");
    const box = row.getBoundingClientRect();
    return { x: box.left + 40, y: box.top + box.height / 2, id: row.dataset.id };
  });
  await page.mouse.move(x, y);
  assert.ok(await page.$(`#history [data-id="${id}"] .acts`));
  await page.context().close();
});

test("only what has changed is drawn again", { skip }, async () => {
  const page = await inHistory("many=300&recordings=20");
  await rest(page);
  assert.deepEqual(await drawnBy(page, () => page.evaluate(() => window.dispatchEvent(new Event("focus")))), [], "the window is in front again");
  assert.deepEqual(await drawnBy(page, () => page.evaluate(() => window.__preview.emit("history-changed", null))), [], "nothing is new");
  assert.deepEqual(await drawnBy(page, () => page.evaluate(() => window.__preview.emit("meetings-changed", null))), []);

  // Someone marks words to copy them, and a dictation arrives.
  const marked = await page.evaluate(async () => {
    getSelection().selectAllChildren(document.querySelector('#history [data-id="take-2"] .said'));
    return getSelection().toString();
  });
  const drawn = await drawnBy(page, () => page.evaluate(async () => {
    await window.__TAURI__.core.invoke("library_record", { action: "finish", continuing: null });
    window.__preview.emit("history-changed", null);
  }));
  assert.equal(drawn.length, 1, String(drawn));
  assert.equal((await rowsOf(page))[0], drawn[0], "it stands first");
  assert.equal(await page.evaluate(() => getSelection().toString()), marked);
  await page.context().close();
});

test("the whole of History is reached with the keyboard", { skip }, async () => {
  const page = await inHistory("many=600&recordings=5");
  await rest(page);
  const ids = await rowsOf(page);
  const focused = () => page.evaluate(() => document.activeElement.closest("[data-id]")?.dataset.id);
  // End, and from the last row its tools.
  await page.focus(`#history [data-id="${ids[0]}"]`);
  await page.keyboard.press("End");
  await page.waitForFunction((id) => document.querySelector(`#history [data-id="${id}"] .acts`), ids.at(-1));
  await rest(page);
  assert.ok(await isInView(page, ids.at(-1)), "End leads to the last one");
  await page.focus(`#history [data-id="${ids.at(-1)}"]`);
  await page.keyboard.press("Tab");
  assert.equal(await focused(), ids.at(-1));
  assert.equal(await page.evaluate(() => document.activeElement.dataset.does), "shape");

  // A row far away takes the focus as any other, keeps it, and has its tools.
  const far = ids[300];
  await page.focus(`#history [data-id="${far}"]`);
  await rest(page);
  assert.equal(await focused(), far);
  assert.ok(await page.$(`#history [data-id="${far}"] .acts`));

  // Deleted, it hands the focus to the one after it.
  await page.keyboard.press("Delete");
  await page.waitForTimeout(450);
  await page.keyboard.press("Enter");
  await page.waitForFunction((id) => !document.querySelector(`#history [data-id="${id}"]`), far);
  await rest(page);
  assert.equal(await focused(), ids[301]);
  assert.ok(await isInView(page, ids[301]));

  // Home goes back.
  await page.keyboard.press("Home");
  await page.waitForFunction(() => document.getElementById("content-scroll").scrollTop === 0);
  await page.context().close();
});

test("a new dictation leaves the place where someone reads", { skip }, async () => {
  const page = await inHistory("many=600&recordings=5");
  const id = "old-300";
  await page.$eval(`#history [data-id="${id}"]`, (row) => row.scrollIntoView({ block: "center" }));
  await rest(page);
  const top = () => page.$eval(`#history [data-id="${id}"]`, (row) => row.getBoundingClientRect().top);
  const before = await top();
  await page.evaluate(() => window.__preview.emit("history-changed", null));
  await rest(page);
  assert.equal(await top(), before);
  await page.context().close();
});

test("a search is asked once at a time, and its answer is for what is written", { skip }, async () => {
  const page = await inHistory("many=600&recordings=5");
  await page.evaluate(() => {
    window.__preview.holds.search_everything = new Promise((done) => (window.release = done));
    window.__preview.asked.search_everything = 0;
  });
  // The app is slow to answer, and the person goes on writing.
  for (const text of ["1", "12", "12. bring"]) {
    await page.fill("#history-search", text);
    await page.waitForTimeout(200);
  }
  const asked = () => page.evaluate(() => window.__preview.asked.search_everything);
  assert.equal(await asked(), 1);
  await page.evaluate(() => window.release());
  await page.waitForFunction(() => document.querySelectorAll("#history .history > li").length < 60);
  assert.equal(await asked(), 2, "and after it what is written by then");
  assert.ok((await rowsOf(page)).includes("old-12"));
  // Cleared, the list is whole at once, whatever the app still looks for.
  await page.evaluate(() => void (window.__preview.holds.search_everything = new Promise(() => {})));
  await page.fill("#history-search", "contract");
  await page.waitForTimeout(200);
  await page.fill("#history-search", "");
  await page.waitForFunction(() => document.querySelectorAll("#history .history > li").length === 609);
  await page.context().close();
});

test("a window that nobody sees asks for nothing and has no clock", { skip }, async () => {
  const page = await inHistory("many=30");
  await rest(page);
  await page.evaluate(() => window.__preview.emit("window-hidden", null));
  await rest(page);
  await page.evaluate(() => (window.__preview.asked = {}));
  assert.deepEqual(await drawnBy(page, () => page.evaluate(() => {
    for (const event of ["history-changed", "meetings-changed"]) window.__preview.emit(event, null);
  })), []);
  assert.deepEqual(await page.evaluate(() => window.__preview.asked), {});
  // Shown again, it has what came meanwhile.
  await page.evaluate(() => window.__TAURI__.core.invoke("library_record", { action: "finish", continuing: null }));
  await page.evaluate(() => window.__preview.emit("window-shown", null));
  await page.waitForFunction(() => document.querySelector("#history .said").textContent === "Let’s meet on Wednesday at ten.");
  await page.context().close();
});

test("the app is asked for everything once when it starts", { skip }, async () => {
  const page = await open("model=ready&many=300");
  await says(page, "stage-voice-lock-label", "Only me");
  await rest(page);
  const asked = await page.evaluate(() => window.__preview.asked);
  for (const command of ["dictation_history", "voice_lock_status", "microphone_name"]) assert.equal(asked[command], 1, command);
  await page.context().close();
});

test("while it records the page writes only what is new, and asks one loudness at a time", { skip }, async () => {
  const page = await open("model=ready");
  await page.focus("#take-record");
  await page.keyboard.press("Enter");
  await phase(page, "live");
  const written = await page.evaluate(async () => {
    let count = 0;
    const watcher = new MutationObserver((changes) => (count += changes.length));
    watcher.observe(document.getElementById("view-stage"), { subtree: true, childList: true, characterData: true, attributes: true });
    await new Promise((done) => setTimeout(done, 1500));
    watcher.disconnect();
    return count;
  });
  assert.ok(written <= 4, `${written} changes in a second and a half`);
  await page.evaluate(() => {
    window.__preview.holds.library_level = new Promise(() => {});
    window.__preview.asked.library_level = 0;
  });
  await page.waitForTimeout(500);
  assert.ok((await page.evaluate(() => window.__preview.asked.library_level)) <= 1);
  await page.context().close();
});

test("while a recording plays only its time and its reeds move", { skip }, async () => {
  const page = await inHistory("hour=1");
  await page.click('#history [data-id="hour"] .meeting-head');
  await page.waitForSelector(".player-field:not([hidden])");
  await page.click(".player [data-does=play]");
  await page.waitForSelector(".player [aria-label=Pause]");
  await rest(page);
  const written = await page.evaluate(async () => {
    let count = 0;
    const watcher = new MutationObserver((changes) => (count += changes.length));
    watcher.observe(document.getElementById("view-history"), { subtree: true, childList: true, characterData: true, attributes: true });
    await new Promise((done) => setTimeout(done, 1500));
    watcher.disconnect();
    return count;
  });
  assert.ok(written <= 8, `${written} changes in a second and a half`);
  await page.context().close();
});

test("where a picture of the reeds takes long it gets fewer pixels, and the page keeps time to answer", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => {
    // A computer that paints a picture of the whole window in 40 ms.
    window.pictures = [];
    const { clearRect } = CanvasRenderingContext2D.prototype;
    CanvasRenderingContext2D.prototype.clearRect = function (...box) {
      clearRect.apply(this, box);
      if (this.canvas.clientWidth < 400) return;
      const began = performance.now();
      const share = (this.canvas.width * this.canvas.height) / (this.canvas.clientWidth * this.canvas.clientHeight);
      while (performance.now() - began < Math.max(40 * share, window.asleep ?? 0));
      window.asleep = 0;
      window.pictures.push({ began, ended: performance.now(), sharp: this.canvas.width / this.canvas.clientWidth });
    };
  });
  await page.focus("#take-record");
  await page.keyboard.press("Enter");
  await phase(page, "live");
  await page.waitForFunction(() => window.pictures.at(-1)?.sharp < 0.6 && window.pictures.length > 24);
  const pictures = await page.evaluate(() => window.pictures);
  assert.ok(pictures.every(({ sharp }) => sharp >= 0.499), "never fewer than half the points");
  assert.equal(pictures[0].sharp, 1, "one late picture is no reason");
  assert.equal(pictures[4].sharp, 1, "nor are a few");
  const crowded = pictures.slice(1).filter(({ began }, at) => began - pictures[at].ended < 0.9 * (pictures[at].ended - pictures[at].began));
  assert.deepEqual(crowded, [], "as much time as a picture took is left to the page");

  // The computer sleeps, or does something else, for a second: the reeds do not stand still for another one.
  const waited = await page.evaluate(async () => {
    window.pictures.length = 0;
    window.asleep = 1000;
    const long = () => window.pictures.findIndex(({ began, ended }) => ended - began >= 1000);
    while (long() < 0 || !window.pictures[long() + 1]) await new Promise((done) => setTimeout(done, 5));
    return window.pictures[long() + 1].began - window.pictures[long()].ended;
  });
  assert.ok(waited < 500, `${waited} ms`);

  // The next recording tries a sharper picture: what kept the computer busy may be over.
  await page.keyboard.press("Enter");
  await phase(page, "idle");
  await page.waitForFunction(() => !window.pictures.length || performance.now() - window.pictures.at(-1).ended > 400);
  await page.evaluate(() => (window.pictures.length = 0));
  await page.focus("#take-record");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.pictures.length > 0);
  assert.ok(await page.evaluate(() => window.pictures[0].sharp > 0.55));
  await page.context().close();
});

test("an hour of words stays where it is read while the list around it changes", { skip }, async () => {
  const page = await inHistory("hour=1&many=30");
  await page.click('#history [data-id="hour"] .meeting-head');
  await page.waitForSelector(".utterances li");
  assert.equal(await page.$$eval(".utterances li", (all) => all.length), 450);
  await page.$eval(".utterances", (list) => (list.scrollTop = 5000));
  await rest(page);
  const kept = await page.evaluateHandle(() => document.querySelector(".utterances"));
  const drawn = await drawnBy(page, () => page.evaluate(async () => {
    await window.__TAURI__.core.invoke("library_record", { action: "finish", continuing: null });
    window.__preview.emit("history-changed", null);
    window.__preview.emit("meetings-changed", null);
  }));
  assert.equal(drawn.length, 1, String(drawn));
  assert.ok(await kept.evaluate((list) => list.isConnected && list.scrollTop === 5000));
  await page.context().close();
});

test("nothing went wrong in the big library", { skip }, () => {
  assert.deepEqual(troubles, []);
});
