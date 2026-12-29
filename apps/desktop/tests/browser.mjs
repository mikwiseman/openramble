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

/**
 * What was said two minutes ago was said yesterday, when the machine's day has
 * just begun. In its first two hours the page lives three hours further west.
 */
export function eveningZone(now = new Date()) {
  if (now.getHours() >= 2) return undefined;
  const west = Math.round(now.getTimezoneOffset() / 60) + 3;
  return `Etc/GMT${west < 0 ? "-" : "+"}${Math.abs(west)}`;
}

export function theBrowser() {
  const skip = chromium ? false : "Playwright is not installed";
  const troubles = [];
  let server, home, browser;

  before(async () => {
    if (skip) return;
    server = spawn(process.execPath, [fileURLToPath(new URL("./preview.mjs", import.meta.url)), "0"], { stdio: ["ignore", "pipe", "inherit"] });
    const said = await new Promise((ready, failed) => {
      server.stdout.once("data", ready);
      server.once("exit", () => failed(new Error("preview.mjs did not start")));
    });
    home = new URL(String(said)).origin;
    browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  });
  after(async () => {
    await browser?.close();
    server?.kill();
    assert.deepEqual(troubles, []);
  });

  async function go(name, query, isThere, { width = 1080, height = 760, before, ...more }) {
    const context = await browser.newContext({ viewport: { width, height }, timezoneId: eveningZone(), ...more });
    const page = await context.newPage();
    page.on("pageerror", (error) => troubles.push(`${query}: ${error.message}`));
    page.on("console", (line) => {
      if (["error", "warning"].includes(line.type())) troubles.push(`${query}: ${line.text()}`);
    });
    if (before) await page.addInitScript(before);
    await page.goto(`${home}/${name}?${/(^|&)platform=/.test(query) ? "" : "platform=linux&"}${query}`);
    await page.waitForSelector(isThere);
    return page;
  }

  return {
    skip,
    /**
     * Opens the window as `query` says: see the list in preview.mjs. `before` runs in the page before its own
     * scripts, and the rest is how large it is and what the system prefers. All are closed at the end of the file.
     */
    open: (query, how = {}) => go("index.html", query, ".window", how),
    /** The same for the block beside the text, which has a page of its own. */
    openBlock: (query, how = {}) => go("take.html", query, "#stage > :not([hidden])", { width: 520, height: 480, ...how }),
  };
}

/** The control that `data-does` names. */
export const does = (name) => `[data-does="${name}"]`;
/** Clicks the row of something that was said. */
export const openRow = (page, id) => page.click(`.row[data-id="${id}"]`);
export const isOn = (page, name) => page.waitForSelector(`.sheet[data-page="${name}"]`);
export const asked = (page, command) => page.evaluate((name) => window.__preview.asked[name] ?? 0, command);
export const emit = (page, event, payload) => page.evaluate(([name, value]) => window.__preview.emit(name, value), [event, payload]);
