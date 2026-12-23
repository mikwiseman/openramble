// The window in a real browser, with preview.mjs in place of the app's own
// side. Each test file starts a server and a browser of its own:
//
//   const { open, skip } = theBrowser();
//   test("...", { skip }, async () => {
//     const page = await open("model=ready");
//     ...
//   });
//
// Playwright is found through NODE_PATH, and CHROMIUM names another browser.
// Without Playwright these tests are skipped. A page that says an error or a
// warning fails its file.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { after, before } from "node:test";
import { fileURLToPath } from "node:url";

let chromium;
try {
  ({ chromium } = createRequire(import.meta.url)("playwright"));
} catch {
  // no browser here
}

export function theBrowser() {
  const skip = chromium ? false : "Playwright is not installed";
  const troubles = [];
  let server, home, browser;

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
    assert.deepEqual(troubles, []);
  });

  return {
    skip,
    /** Opens the window as `query` says: see the list in preview.mjs. It is closed when its test ends. */
    async open(query, { width = 1080, height = 760, ...more } = {}) {
      const context = await browser.newContext({ viewport: { width, height }, ...more });
      const page = await context.newPage();
      page.on("pageerror", (error) => troubles.push(`${query}: ${error.message}`));
      page.on("console", (line) => {
        if (["error", "warning"].includes(line.type())) troubles.push(`${query}: ${line.text()}`);
      });
      await page.goto(`${home}?${/(^|&)platform=/.test(query) ? "" : "platform=linux&"}${query}`);
      await page.waitForSelector(".window");
      return page;
    },
  };
}

/** The control that `data-does` names. */
export const does = (name) => `[data-does="${name}"]`;
/** Clicks the row of something that was said. */
export const openRow = (page, id) => page.click(`.row[data-id="${id}"]`);
export const isOn = (page, name) => page.waitForSelector(`.sheet[data-page="${name}"]`);
export const asked = (page, command) => page.evaluate((name) => window.__preview.asked[name] ?? 0, command);
export const emit = (page, event, payload) => page.evaluate(([name, value]) => window.__preview.emit(name, value), [event, payload]);
