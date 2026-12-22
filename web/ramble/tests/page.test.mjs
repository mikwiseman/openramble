// The browser version in a real browser: the built page, the real engine and
// the real model, with a clip in place of a microphone.
//
//   ./scripts/build-web.sh
//   RAMBLE_VOICE=/path/to/model.gguf node --test web/ramble/tests/page.test.mjs
//
// Playwright is found through NODE_PATH, and CHROMIUM names another browser.

import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";

import { serve } from "./serve.mjs";

const { chromium } = createRequire(import.meta.url)("playwright");
const VOICE = process.env.RAMBLE_VOICE;
const CLIP = fileURLToPath(new URL("./inaugural.wav", import.meta.url));
const SAID = /ask not what your country can do for you/i;
const languages = Object.keys(JSON.parse(await readFile(new URL("../words.json", import.meta.url), "utf8")));

let server, home, folder, context, page;
const outside = [];
const troubles = [];

before(async () => {
  assert.ok(VOICE, "RAMBLE_VOICE names the speech model");
  // Every connection is lost after 80 MB, so the download has to go on seven times.
  server = await serve(0, { voice: VOICE, patience: 80_000_000 });
  home = `http://localhost:${server.address().port}/`;
  folder = await mkdtemp(join(tmpdir(), "ramble-web-"));
  context = await chromium.launchPersistentContext(folder, {
    executablePath: process.env.CHROMIUM,
    permissions: ["microphone", "clipboard-read", "clipboard-write"],
    viewport: { width: 1200, height: 800 },
    args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream", `--use-file-for-fake-audio-capture=${CLIP}%noloop`],
  });
  context.on("request", (request) => { if (!request.url().startsWith(home) && !request.url().startsWith("blob:")) outside.push(request.url()); });
  await context.route("https://huggingface.co/**", (route) =>
    route.fulfill({ status: 302, headers: { Location: `${home}voice.gguf`, "Access-Control-Allow-Origin": "*" } }));
  page = context.pages()[0];
  page.setDefaultTimeout(15_000);
  page.on("pageerror", (error) => troubles.push(error.message));
  page.on("console", (line) => { if (line.type() === "error" && !/ERR_CONTENT_LENGTH_MISMATCH|ERR_CONNECTION/.test(line.text())) troubles.push(line.text()); });
});

after(async () => {
  await context?.close();
  server?.close();
  await rm(folder, { recursive: true, force: true });
});

const stage = (name, timeout = 60_000) => page.waitForFunction((name) => document.body.dataset.stage === name, name, { timeout });
const words = async () => {
  await page.waitForFunction(() => document.getElementById("paper").value && !document.body.classList.contains("busy"), null, { timeout: 60_000 });
  return page.inputValue("#paper");
};

test("a first visit asks before it downloads anything", async () => {
  await page.goto(`${home}?lang=en`);
  await stage("away");
  assert.equal(await page.textContent("#headline"), "Think out loud in a loud room.");
  assert.equal(await page.textContent("#small"), "The speech model is 489 MB, downloaded once and kept in this browser. No account.");
  assert.equal(await page.isVisible("#record"), false);
  assert.deepEqual(outside, []);
});

test("a browser that keeps memory from threads says so and downloads nothing", async () => {
  const other = await context.newPage();
  await other.addInitScript(() => { delete globalThis.SharedArrayBuffer; });
  await other.goto(`${home}?lang=en`);
  await other.waitForFunction(() => document.body.dataset.stage !== "opening");
  assert.equal(await other.textContent("#headline"), "This browser can’t run Ramble. The app can.");
  assert.equal(await other.isVisible("#download"), false);
  await other.close();
});

test("a window that keeps no files says so before anything is downloaded", async () => {
  const other = await context.newPage();
  await other.addInitScript(() => { navigator.storage.getDirectory = async () => { throw new DOMException("", "SecurityError"); }; });
  await other.goto(`${home}?lang=en`);
  await other.waitForFunction(() => document.body.dataset.stage !== "opening");
  assert.match(await other.textContent("#lead"), /private window/);
  assert.equal(await other.isVisible("#download"), false);
  await other.close();
});

test("words said during the download come when the model is here", async () => {
  await page.click("#download");
  await stage("coming");
  // A second tab does not download, and tells how far the first one is.
  const other = await context.newPage();
  await other.goto(`${home}?lang=en`);
  const far = () => other.evaluate(() => parseInt(document.getElementById("small").textContent));
  await other.waitForFunction(() => document.body.dataset.stage === "coming");
  const seen = await far();
  await other.waitForFunction((seen) => parseInt(document.getElementById("small").textContent) > seen, seen, { timeout: 30_000 });
  await other.close();
  await page.click("#record");
  await page.waitForFunction(() => /0:0[5-9]/.test(document.getElementById("status").textContent));
  await page.click("#record");
  await stage("ready");
  assert.match(await words(), /^And so, my fellow Americans/);
  assert.equal(await page.textContent("#heard"), await page.inputValue("#paper"));
  // One address outside, and each connection went on where the last one stopped.
  assert.equal(new Set(outside).size, 1);
  assert.match(outside[0], /^https:\/\/huggingface\.co\/.*\.gguf$/);
  assert.deepEqual(server.manner.asked, ["all", ...Array.from({ length: 6 }, (_, at) => `bytes=${(at + 1) * 80_000_000}-`)]);
});

test("a second visit starts without the internet and with the words of the first", async () => {
  outside.length = 0;
  await page.reload();
  await stage("ready");
  assert.match(await page.inputValue("#paper"), /^And so, my fellow Americans/);
  assert.deepEqual(outside, []);
});

test("the page's policy holds the workers, who have the sound and the words", async () => {
  const leak = () => fetch("https://example.com/", { mode: "no-cors" }).then(() => "sent", () => "refused");
  const workers = page.workers();
  assert.ok(workers.length >= 2, "the desk and the engine's threads");
  for (const worker of workers.slice(0, 2)) assert.equal(await worker.evaluate(leak), "refused");
  assert.deepEqual(outside, []);
  // The browser reports each refusal, and those are not troubles.
  troubles.length = 0;
});

test("two tabs show the same words, and neither writes over the other", async () => {
  const other = await context.newPage();
  await other.goto(`${home}?lang=en`);
  const first = await page.inputValue("#paper");
  await other.locator("#paper").press("ControlOrMeta+End");
  await other.keyboard.type(" And more.");
  await page.waitForFunction((words) => document.getElementById("paper").value === words, `${first} And more.`);
  await page.fill("#paper", first);
  await other.waitForFunction((words) => document.getElementById("paper").value === words, first);
  await other.close();
});

test("cleared words come back", async () => {
  const before = await page.inputValue("#paper");
  await page.click("#clear");
  assert.equal(await page.isVisible("#paper"), false);
  await page.click("#undo");
  assert.equal(await page.inputValue("#paper"), before);
  await page.click("#clear");
});

test("Space is held to talk, and only while it is held", async () => {
  await page.reload();
  await stage("ready");
  await page.keyboard.down("Space");
  await page.waitForFunction(() => /0:09/.test(document.getElementById("status").textContent));
  assert.equal(await page.getAttribute("body", "class"), "busy");
  await page.keyboard.up("Space");
  assert.match(await words(), SAID);
});

test("a shape is tried on, and the first words are kept", async () => {
  const before = await page.inputValue("#paper");
  await page.selectOption("#shape", "bullets");
  await page.waitForFunction(() => document.getElementById("paper").value.startsWith("- "));
  await page.click("#copy");
  assert.match(await page.evaluate(() => navigator.clipboard.readText()), /^- /);
  assert.equal(await page.textContent("#shape option"), "Original");
  await page.selectOption("#shape", "");
  await page.waitForFunction((before) => document.getElementById("paper").value === before, before);
});

test("silence is told, and changes nothing", async () => {
  const before = await page.inputValue("#paper");
  // Two seconds of nothing, behind the clip's own description of its sound.
  const silence = Buffer.concat([(await readFile(CLIP)).subarray(0, 36), Buffer.from("data1234"), Buffer.alloc(64_000)]);
  silence.writeUInt32LE(silence.length - 8, 4);
  silence.writeUInt32LE(64_000, 40);
  await page.setInputFiles("#file", { name: "silence.wav", mimeType: "audio/wav", buffer: silence });
  await page.waitForFunction(() => document.getElementById("status").textContent === "I heard no words.", null, { timeout: 60_000 });
  assert.equal(await page.inputValue("#paper"), before);
});

test("a file is read after what is already there", async () => {
  const before = await page.inputValue("#paper");
  await page.setInputFiles("#file", CLIP);
  await page.waitForFunction((before) => document.getElementById("paper").value.length > before.length + 40, before, { timeout: 60_000 });
  const [first, second] = (await words()).split("\n\n");
  assert.equal(first, before);
  assert.match(second, SAID);
  await page.setInputFiles("#file", { name: "notes.txt", mimeType: "text/plain", buffer: Buffer.from("no sound") });
  await page.waitForFunction(() => document.getElementById("status").textContent === "This file has no sound I can read.");
});

test("a damaged model is not used, and what was said meanwhile is not lost", async () => {
  await page.evaluate(async () => {
    localStorage.clear();
    const home = await navigator.storage.getDirectory();
    for await (const name of home.keys()) await home.removeEntry(name);
  });
  Object.assign(server.manner, { damaged: true, patience: 160_000_000 });
  await page.reload();
  await stage("away");
  await page.click("#download");
  await stage("coming");
  await page.click("#record");
  await page.waitForFunction(() => /0:0[2-9]/.test(document.getElementById("status").textContent));
  await page.click("#record");
  await stage("stopped");
  assert.match(await page.textContent("#small"), /^The speech model is damaged/);
  await page.waitForSelector("#failed li");
  assert.match(await page.textContent("#failed li"), /Your sound is still here/);

  Object.assign(server.manner, { damaged: false, patience: Infinity });
  await page.click("#again");
  await stage("ready");
  await page.click("#failed button");
  assert.match(await words(), /^And so/);
  assert.equal(await page.locator("#failed li").count(), 0);
});

test("a microphone that may not be used is named", async () => {
  await context.clearPermissions();
  await page.evaluate(() => { navigator.mediaDevices.getUserMedia = async () => { throw new DOMException("", "NotAllowedError"); }; });
  await page.click("#record");
  await page.waitForFunction(() => document.getElementById("status").textContent .startsWith("The browser blocks the microphone"));
  assert.equal(await page.isVisible("#paper"), true);
});

test("every language has room in a wide window and in a narrow one", async () => {
  for (const width of [1200, 390]) {
    await page.setViewportSize({ width, height: 800 });
    for (const language of languages) {
      await page.goto(`${home}?lang=${language}`);
      await page.waitForFunction((language) => document.documentElement.lang === language, language);
      const wide = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      assert.ok(wide <= 0, `${language} is ${wide} px too wide at ${width}`);
    }
  }
});

test("nothing went wrong on the way", () => assert.deepEqual(troubles, []));
