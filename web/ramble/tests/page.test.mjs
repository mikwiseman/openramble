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
/**
 * One connection after another, each going on where the last one stopped: how
 * many times 80 MB were there. A busy browser drops the end of a lost one.
 */
const asked = () => server.manner.asked.map((range) => Math.round((parseInt(range.slice(6)) || 0) / 80_000_000));
/** Has every connection from now on wait at its beginning, except the first, until what this gives is called. */
const hold = () => {
  let release;
  server.manner.held = new Promise((done) => { release = done; });
  return release;
};
/** Only a page that hangs needs longer than this, on a busy computer too. */
const LONG = 180_000;
const RANGES = [0, 1, 2, 3, 4, 5, 6];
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
  await redirect();
  page = context.pages()[0];
  page.setDefaultTimeout(15_000);
  page.on("pageerror", (error) => troubles.push(error.message));
  page.on("console", (line) => { if (line.type() === "error" && !/ERR_CONTENT_LENGTH_MISMATCH|ERR_CONNECTION/.test(line.text())) troubles.push(line.text()); });
});

/** Hugging Face, which sends the browser on to a file on this computer. */
const redirect = () => context.route("https://huggingface.co/**", (route) =>
  route.fulfill({ status: 302, headers: { Location: `${home}voice.gguf`, "Access-Control-Allow-Origin": "*" } }));

after(async () => {
  await context?.close();
  server?.close();
  await rm(folder, { recursive: true, force: true });
});

const stage = (name, on = page) => on.waitForFunction((name) => document.body.dataset.stage === name, name, { timeout: LONG });
/** Opens the page in another tab, where the files that `changes` names are changed on their way. */
async function another(changes = {}) {
  const other = await context.newPage();
  for (const [name, change] of Object.entries(changes)) {
    await context.route(`${home}${name}`, async (route) => {
      const answer = await route.fetch();
      const body = change && change(await answer.text());
      return body ? route.fulfill({ response: answer, body }) : route.abort();
    });
  }
  await other.goto(`${home}?lang=en`);
  return Object.assign(other, {
    async done() {
      for (const name of Object.keys(changes)) await context.unroute(`${home}${name}`);
      await other.close();
      troubles.length = 0;
    },
  });
}
const words = async () => {
  await page.waitForFunction(() => document.getElementById("paper").value && !document.body.classList.contains("busy"), null, { timeout: LONG });
  return page.inputValue("#paper");
};

/** The line under the button. */
const says = (line, on = page) => on.waitForFunction((line) => document.getElementById("status").textContent === line, line);
/** The microphone is open, and has been for as long as `clock` says. */
const listens = (clock) => page.waitForFunction((clock) =>
  document.getElementById("record").dataset.phase === "live" && document.getElementById("far").textContent === clock, clock);
/** The microphone is closed, and what it heard is written. */
async function rests() {
  await page.waitForFunction(() => document.getElementById("record").dataset.phase === "idle");
  await page.waitForFunction(() => !document.body.classList.contains("busy"), null, { timeout: LONG });
}

/** The page as it opens, with the focus nowhere. Gives the words that are on it. */
async function fresh() {
  await page.reload();
  await stage("ready");
  return page.inputValue("#paper");
}

test("a first visit asks before it downloads anything", async () => {
  await page.goto(`${home}?lang=en`);
  await stage("away");
  assert.equal(await page.textContent("#headline"), "Talk instead of typing.");
  assert.equal(await page.textContent("#small"), "The speech model is 489 MB, downloaded once and kept in this browser. No account.");
  assert.equal(await page.isVisible("#record"), false);
  assert.deepEqual(outside, []);
  // On a phone that lies on its side the words end above the reeds, whose
  // highest one takes 84 % of their picture.
  await page.setViewportSize({ width: 844, height: 390 });
  const room = await page.evaluate(() => {
    const reeds = document.getElementById("meadow").getBoundingClientRect();
    return reeds.bottom - reeds.height * 0.84 - document.getElementById("small").getBoundingClientRect().bottom;
  });
  assert.ok(room >= 0, `the words lie ${-room} px deep in the reeds`);
  await page.setViewportSize({ width: 1200, height: 800 });
});

test("Space says why nobody can talk yet", async () => {
  await page.keyboard.press("Space");
  await says("The speech model is not installed yet.");
  assert.equal(await page.getAttribute("body", "data-stage"), "away");
});

test("a browser that keeps memory from threads says so and downloads nothing", async () => {
  const other = await context.newPage();
  await other.addInitScript(() => { delete globalThis.SharedArrayBuffer; });
  await other.goto(`${home}?lang=en`);
  await other.waitForFunction(() => document.body.dataset.stage !== "opening");
  assert.equal(await other.textContent("#headline"), "This browser can’t run Ramble. The app can.");
  assert.equal(await other.isVisible("#download"), false);
  assert.equal(await other.getAttribute("#the-app:visible", "href"), "https://ramble.is/");
  await other.close();
});

test("a window that keeps no files says so, and has the model in memory", async () => {
  // As Safari and Firefox answer in a private window, to the page and to its worker.
  const other = await another({ "model.js": (text) => text.replace("navigator.storage.getDirectory()", 'Promise.reject(new DOMException("", "UnknownError"))') });
  await stage("away", other);
  assert.match(await other.textContent("#small"), /^The speech model is 489 MB\. This window can’t keep it/);
  await other.click("#download");
  await stage("ready", other);
  await other.setInputFiles("#file", CLIP);
  await other.waitForFunction(() => document.getElementById("paper").value, null, { timeout: LONG });
  assert.match(await other.inputValue("#paper"), SAID);
  assert.deepEqual(asked(), RANGES);
  assert.deepEqual(await other.evaluate(async () => Array.fromAsync((await navigator.storage.getDirectory()).keys())), []);
  await other.evaluate(() => localStorage.clear());
  await other.done();
  server.manner.asked.length = outside.length = 0;
});

test("a page that lost one of its files says so", async () => {
  const other = await another({ "worker.js": null });
  await stage("away", other);
  await other.click("#download");
  await stage("stopped", other);
  assert.equal(await other.textContent("#small"), "Something went wrong. Try again.");
  await context.unroute(`${home}worker.js`);
  await context.route("https://huggingface.co/**", (route) => route.abort());
  await other.click("#again");
  await stage("coming", other);
  await context.unroute("https://huggingface.co/**");
  await redirect();
  await other.done();

  const none = await another({ "l10n.mjs": null });
  assert.equal(await none.isVisible("#lost"), false);
  await none.evaluate(() => document.getAnimations().forEach((it) => it.finish()));
  assert.equal(await none.isVisible("#lost"), true);
  await none.done();
  outside.length = 0;
});

test("a server that does not work is not a lost connection", async () => {
  const other = await another({ "model.js": (text) => text.replace(/TRIES = \[.*?\]/, "TRIES = [0]") });
  await stage("away", other);
  await context.unroute("https://huggingface.co/**");
  await context.route("https://huggingface.co/**", (route) => route.fulfill({ status: 503, headers: { "Access-Control-Allow-Origin": "*" } }));
  await other.click("#download");
  await stage("stopped", other);
  assert.equal(await other.textContent("#small"), "The server with the speech model is not working right now. Try again later.");
  await other.keyboard.press("Space");
  await says("The server with the speech model is not working right now. Try again later.", other);
  await context.unroute("https://huggingface.co/**");
  await context.route("https://huggingface.co/**", (route) => route.abort());
  await other.click("#again");
  await other.waitForFunction(() => document.getElementById("small").textContent === "Download failed. Check your connection and try again.");
  await context.unroute("https://huggingface.co/**");
  await redirect();
  await other.done();
  outside.length = 0;
});

test("a page that is older than the site starts again before it asks for the engine", async () => {
  const other = await another();
  await stage("away", other);
  await context.route(`${home}page.json`, async (route) => {
    const answer = await route.fetch();
    return route.fulfill({ response: answer, json: { ...(await answer.json()), build: "newer" } });
  });
  await Promise.all([other.waitForEvent("load"), other.click("#download")]);
  await stage("away", other);
  await context.unroute(`${home}page.json`);
  await other.done();
  assert.deepEqual(outside, []);
});

test("words said during the download come when the model is here", async () => {
  // The second tab has to see the model twice on its way, however quick this
  // computer is: the first connection brings 80 MB, and the next two wait.
  const second = hold();
  await page.click("#download");
  await stage("coming");
  while (server.manner.asked.length < 2) await new Promise((go) => setTimeout(go, 50));
  const rest = hold();
  // A second tab does not download, and tells how far the first one is.
  const other = await context.newPage();
  await other.goto(`${home}?lang=en`);
  const far = () => other.evaluate(() => parseInt(document.getElementById("small").textContent));
  await other.waitForFunction(() => document.body.dataset.stage === "coming");
  const seen = await far();
  second();
  await other.waitForFunction((seen) => parseInt(document.getElementById("small").textContent) > seen, seen, { timeout: 30_000 });
  rest();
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
  // One that waited for too long was asked for again.
  assert.deepEqual([...new Set(asked())], RANGES);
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
  // The page is loaded before it has started, and until then there is nothing to type in.
  await other.locator("#paper").waitFor();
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
  // Words that come after them take nothing away.
  await page.click("#clear");
  await page.setInputFiles("#file", CLIP);
  const later = await words();
  assert.match(later, SAID);
  await page.click("#restore");
  assert.equal(await page.inputValue("#paper"), `${before}\n\n${later}`);
  assert.equal(await page.isVisible("#restore"), false);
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

test("a tap starts a dictation that goes on, however late the page hears of it", async () => {
  await page.reload();
  await stage("ready");
  await page.evaluate(() => addEventListener("pointerdown", () => { for (const end = performance.now() + 900; performance.now() < end; ); }, { once: true, capture: true }));
  await page.hover("#record");
  await Promise.all([page.mouse.down(), new Promise((go) => setTimeout(go, 80)).then(() => page.mouse.up())]);
  await page.waitForFunction(() => /0:0[1-9]/.test(document.getElementById("status").textContent));
  const before = await page.inputValue("#paper");
  await page.click("#record");
  await page.waitForFunction(() => !document.body.classList.contains("busy"), null, { timeout: LONG });
  await page.fill("#paper", before);
});

test("a press right after the release begins as soon as the microphone has closed", async () => {
  const before = await page.inputValue("#paper");
  await page.reload();
  await stage("ready");
  await page.keyboard.down("Space");
  await listens("0:02");
  await page.keyboard.up("Space");
  await page.keyboard.down("Space");
  await listens("0:01");
  await page.keyboard.up("Space");
  await page.waitForFunction((before) => document.getElementById("paper").value.length > before.length, before, { timeout: LONG });
  // One that is over before the microphone has closed was a tap: it goes on until the next.
  await page.waitForFunction(() => !document.body.classList.contains("busy"), null, { timeout: LONG });
  await page.click("#record");
  await listens("0:02");
  await page.keyboard.press("Space");
  await page.keyboard.press("Space");
  await listens("0:01");
  await page.keyboard.press("Space");
  await page.waitForFunction(() => !document.body.classList.contains("busy"), null, { timeout: LONG });
  await page.fill("#paper", before);
});

test("the microphone closes with the key, wherever the focus is by then", async () => {
  const before = await fresh();
  await page.keyboard.down("Space");
  await listens("0:01");
  await page.keyboard.press("Tab");
  assert.equal(await page.evaluate(() => document.activeElement.localName), "a");
  await page.keyboard.up("Space");
  await rests();
  // The link has no use for the key, and it talks from there too.
  await page.keyboard.down("Space");
  await listens("0:01");
  await page.keyboard.up("Space");
  await rests();
  // The window is left right after the press. That is not a tap that goes on.
  await page.keyboard.down("Space");
  await page.evaluate(() => { dispatchEvent(new Event("blur")); });
  await rests();
  await page.waitForTimeout(500);
  await rests();
  await page.keyboard.up("Space");
  // A Mac does not tell that a key was let go while Cmd is down.
  await page.keyboard.down("Space");
  await listens("0:01");
  await page.keyboard.down("Meta");
  await page.keyboard.up("Meta");
  await rests();
  await page.keyboard.up("Space");
  await page.fill("#paper", before);
});

test("Space belongs to the voice, except where the keyboard has come to something else", async () => {
  const before = await fresh();
  const hint = "Hold Space and talk.";
  await says(hint);
  // A chooser that was opened with the mouse and closed again keeps the focus.
  await page.click("#shape");
  await page.keyboard.press("Escape");
  assert.equal(await page.evaluate(() => document.activeElement.id), "shape");
  await says(hint);
  await page.keyboard.down("Space");
  await listens("0:01");
  await page.keyboard.up("Space");
  await rests();
  // Some keyboards on a screen say what they type and not which key it was.
  const press = (kind) => page.evaluate((kind) => { document.body.dispatchEvent(new KeyboardEvent(kind, { key: " ", bubbles: true })); }, kind);
  await press("keydown");
  await listens("0:01");
  await press("keyup");
  await rests();
  for (const other of ["Control", "Alt", "Meta"]) {
    await page.keyboard.down(other);
    await page.keyboard.down("Space");
    assert.equal(await page.getAttribute("#record", "data-phase"), "idle", `${other}+Space`);
    await page.keyboard.up("Space");
    await page.keyboard.up(other);
  }
  // On a button Space presses the button, and the page does not say otherwise.
  await page.focus("#shape");
  await page.keyboard.press("Shift+Tab");
  await says("");
  await page.keyboard.press("Space");
  await page.waitForFunction(() => document.getElementById("copy").textContent === "Copied");
  assert.equal(await page.getAttribute("#record", "data-phase"), "idle");
  await page.keyboard.press("Escape");
  await says(hint);
  await page.fill("#paper", before);
});

test("Enter is held on the red button as Space is", async () => {
  const before = await fresh();
  await page.focus("#record");
  await page.keyboard.down("Enter");
  // A key that is held comes again and again.
  for (let at = 0; at < 40; at += 1) {
    await page.waitForTimeout(30);
    await page.keyboard.down("Enter");
  }
  await listens("0:01");
  await page.keyboard.up("Enter");
  await rests();
  // A tap goes on until the next one.
  await page.focus("#record");
  await page.keyboard.press("Enter");
  await listens("0:01");
  await page.keyboard.press("Enter");
  await rests();
  await page.fill("#paper", before);
});

test("Escape closes the microphone, and what was said is written", async () => {
  const before = await fresh();
  await page.click("#clear");
  await page.keyboard.press("Space");
  await listens("0:05");
  await page.keyboard.press("Escape");
  await rests();
  assert.match(await words(), /^And so/);
  await page.fill("#paper", before);
});

test("a page that is left while it listens asks first, and goes on", async () => {
  const before = await fresh();
  await page.keyboard.press("Space");
  await listens("0:01");
  const asks = page.waitForEvent("dialog");
  const left = page.evaluate(() => location.reload());
  const question = await asks;
  assert.equal(question.type(), "beforeunload");
  await question.dismiss();
  await left;
  await listens("0:02");
  await page.keyboard.press("Space");
  await rests();
  assert.ok((await page.inputValue("#paper")).startsWith(before));
  await page.fill("#paper", before);
});

test("the copy keys take all the words when nothing is selected, and no buttons when everything is", async () => {
  const before = await fresh();
  const copy = async () => {
    await page.evaluate(() => navigator.clipboard.writeText("something else"));
    await page.keyboard.press("ControlOrMeta+c");
    await page.waitForTimeout(100);
    return page.evaluate(() => navigator.clipboard.readText());
  };
  assert.equal(await copy(), before);
  assert.equal(await page.textContent("#copy"), "Copied");
  await page.keyboard.press("ControlOrMeta+a");
  assert.equal(await copy(), before);
  // Any other selection is the person's own, and so is the text field.
  await page.evaluate(() => getSelection().selectAllChildren(document.getElementById("doing")));
  assert.equal(await copy(), "Hold Space and talk.");
  await page.evaluate(() => {
    getSelection().removeAllRanges();
    document.getElementById("paper").focus();
    document.getElementById("paper").setSelectionRange(0, 3);
  });
  assert.equal(await copy(), before.slice(0, 3));
  await page.evaluate(() => document.getElementById("paper").setSelectionRange(3, 3));
  assert.equal(await copy(), "something else");
});

test("the undo keys bring back what was cleared, in every layout", async () => {
  const before = await fresh();
  await page.click("#clear");
  await page.keyboard.press("ControlOrMeta+z");
  assert.equal(await page.inputValue("#paper"), before);
  await page.click("#clear");
  // The key of Z on a Russian keyboard, and Z itself on a German one, where it is the key of Y.
  await page.evaluate(() => { document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "\u044f", code: "KeyZ", ctrlKey: true, bubbles: true })); });
  assert.equal(await page.inputValue("#paper"), before);
  await page.click("#clear");
  await page.evaluate(() => { document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "z", code: "KeyY", ctrlKey: true, bubbles: true })); });
  assert.equal(await page.inputValue("#paper"), before);
  // While somebody writes, the text field has an undo of its own.
  await page.click("#clear");
  await page.setInputFiles("#file", CLIP);
  const later = await words();
  await page.locator("#paper").press("ControlOrMeta+z");
  assert.equal(await page.inputValue("#paper"), later);
  await page.keyboard.press("Escape");
  await page.click("#clear");
  await page.click("#undo");
  await page.fill("#paper", before);
});

test("the reeds take the colours of the page when those change", async () => {
  const other = await another();
  await other.click("#clear");
  const ink = (dark) => other.waitForFunction((dark) => {
    const canvas = document.getElementById("meadow");
    const { data } = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height);
    let seen = 0;
    for (let at = 0; at < data.length; at += 4) if (data[at + 3] > 60) seen += data[at] > 128 === dark ? 1 : -1;
    return seen > 100;
  }, dark);
  await other.emulateMedia({ colorScheme: "light" });
  await ink(false);
  await other.emulateMedia({ colorScheme: "dark" });
  await ink(true);
  assert.equal(await other.evaluate(() => getComputedStyle(document.querySelector(".name path")).fill), "rgb(245, 245, 246)");
  await other.click("#undo");
  await other.done();
});

test("too little memory is named", async () => {
  const empty = () => 'export default async () => { throw new RangeError("Out of memory"); };';
  const other = await another({ "engine.js": empty, "engine-relaxed.js": empty });
  await stage("stopped", other);
  assert.match(await other.textContent("#small"), /too little memory/);
  assert.ok((await other.textContent("#small")).includes(await other.textContent("#again")));
  await other.done();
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

test("the words that a shape leaves out outlast a reload, a dictation and a change by hand", async () => {
  const before = await page.inputValue("#paper");
  const said = "We met on Monday. We need to call Anna. The weather was fine.";
  const tasks = "- [ ] We need to call Anna";
  await page.fill("#paper", said);
  await page.selectOption("#shape", "actionItems");
  await page.waitForFunction((tasks) => document.getElementById("paper").value === tasks, tasks);

  await page.reload();
  await stage("ready");
  assert.equal(await page.inputValue("#paper"), tasks);
  assert.equal(await page.inputValue("#shape"), "actionItems");
  await page.selectOption("#shape", "");
  assert.equal(await page.inputValue("#paper"), said);

  await page.selectOption("#shape", "actionItems");
  await page.waitForFunction((tasks) => document.getElementById("paper").value === tasks, tasks);
  await page.reload();
  await stage("ready");
  await page.setInputFiles("#file", CLIP);
  await page.waitForFunction((tasks) => document.getElementById("paper").value !== tasks, tasks, { timeout: LONG });
  const [first, second] = (await words()).split("\n\n");
  assert.equal(first, said);
  assert.match(second, SAID);
  assert.equal(await page.textContent("#shape option"), "Rewrite");
  assert.equal(await page.isVisible("#restore"), false);

  // Words that somebody has changed are that person's own. The first ones are one press away.
  await page.fill("#paper", said);
  await page.selectOption("#shape", "actionItems");
  await page.waitForFunction((tasks) => document.getElementById("paper").value === tasks, tasks);
  await page.locator("#paper").press("ControlOrMeta+End");
  await page.keyboard.type(" today");
  await page.reload();
  await stage("ready");
  assert.equal(await page.inputValue("#paper"), `${tasks} today`);
  await page.click("#restore");
  assert.equal(await page.inputValue("#paper"), `${said}\n\n${tasks} today`);
  assert.equal(await page.isVisible("#restore"), false);

  // What is cleared is gone from this browser, all of it.
  await page.selectOption("#shape", "actionItems");
  await page.waitForFunction(() => document.getElementById("paper").value.startsWith("- [ ] "));
  await page.click("#clear");
  assert.equal(await page.evaluate(() => localStorage.length), 0);
  await page.click("#undo");
  assert.equal(await page.inputValue("#paper"), `${said}\n\n${tasks} today`);
  await page.fill("#paper", before);
});

/** A file of 16-bit sound, behind the clip's own description of its sound. */
async function wave(sound) {
  const buffer = Buffer.concat([(await readFile(CLIP)).subarray(0, 36), Buffer.from("data1234"), sound]);
  buffer.writeUInt32LE(buffer.length - 8, 4);
  buffer.writeUInt32LE(sound.length, 40);
  return { name: "sound.wav", mimeType: "audio/wav", buffer };
}

test("silence is told, and changes nothing", async () => {
  const before = await page.inputValue("#paper");
  await page.setInputFiles("#file", await wave(Buffer.alloc(64_000)));
  await page.waitForFunction(() => document.getElementById("status").textContent === "No words were heard.", null, { timeout: LONG });
  assert.equal(await page.inputValue("#paper"), before);
});

test("a file is read after what is already there", async () => {
  const before = await page.inputValue("#paper");
  await page.setInputFiles("#file", CLIP);
  await page.waitForFunction((before) => document.getElementById("paper").value.length > before.length + 40, before, { timeout: LONG });
  const [first, second] = (await words()).split("\n\n");
  assert.equal(first, before);
  assert.match(second, SAID);
  await page.setInputFiles("#file", { name: "notes.txt", mimeType: "text/plain", buffer: Buffer.from("no sound") });
  await page.waitForFunction(() => document.getElementById("status").textContent === "This file has no sound Ramble can read.");
});

test("words that come while a shape is made, or while somebody writes, take nothing away", async () => {
  const before = await page.inputValue("#paper");
  const clip = (await readFile(CLIP)).subarray(44);
  // In the moment when the first piece is done, a shape is asked for and
  // somebody begins to write. The worker makes the shape when the file is
  // written, from the words of now.
  const writing = page.evaluate((limit) => new Promise((done, failed) => {
    setTimeout(failed, limit, new Error("no part of the file was told"));
    const [status, shape, paper] = ["status", "shape", "paper"].map((id) => document.getElementById(id));
    const watch = new MutationObserver(() => {
      if (!/^Writing.*%$/.test(status.textContent)) return;
      watch.disconnect();
      shape.value = "bullets";
      shape.dispatchEvent(new Event("change"));
      paper.focus();
      paper.setSelectionRange(0, 0);
      done();
    });
    watch.observe(status, { childList: true, characterData: true, subtree: true });
  }), LONG);
  await page.setInputFiles("#file", await wave(Buffer.concat(Array(3).fill(clip))));
  await writing;
  await page.waitForFunction((before) => document.getElementById("paper").value.length > before.length + 200, before, { timeout: LONG });
  await page.waitForTimeout(500);
  await page.keyboard.type("Well. ");
  const now = await page.inputValue("#paper");
  assert.equal(now.slice(0, before.length + 8), `Well. ${before}\n\n`);
  assert.match(now.slice(before.length + 8), SAID);
  assert.equal(await page.evaluate(() => localStorage.getItem("ramble-text")), now);
  assert.equal(await page.inputValue("#shape"), "");
  assert.equal(await page.textContent("#shape option"), "Rewrite");
  await page.fill("#paper", before);
});

test("what was said is kept when a file of the page is missing, and written when it is back", async () => {
  await page.click("#clear");
  for (const [name, status] of [[/^\/worker\.js$/, 404], [/^\/ramble_web\.wasm$/, 0], [/^\/engine.*\.js$/, 0], [/^\/engine.*\.wasm$/, 404]]) {
    const other = await context.newPage();
    other.setDefaultTimeout(30_000);
    let miss;
    const missed = new Promise((done) => { miss = done; });
    server.manner.instead = (path, answer) => name.test(path) && Boolean(missed.then(() => status ? answer.writeHead(status).end("Not found") : answer.destroy()));
    await other.goto(`${home}?lang=en`);
    await stage("coming", other);
    await other.click("#record");
    await other.waitForFunction(() => /0:0[3-9]/.test(document.getElementById("status").textContent));
    await other.click("#record");
    await other.waitForFunction(() => document.getElementById("status").textContent.startsWith("Waiting for the speech model"));
    miss();
    await stage("stopped", other);
    assert.equal(await other.textContent("#small"), "Something went wrong. Try again.");
    assert.match(await other.textContent("#failed li"), /Your recording is still here/);
    server.manner.instead = null;
    await other.click("#again");
    await stage("ready", other);
    await other.waitForFunction(() => document.getElementById("paper").value, null, { timeout: LONG });
    assert.match(await other.inputValue("#paper"), /^And so/, `without ${name}`);
    assert.equal(await other.locator("#failed li").count(), 0);
    await other.click("#clear");
    await other.close();
  }
  troubles.length = 0;
});

test("an engine that broke on a dictation is let go, and another one hears the same sound", async () => {
  let desks = 0;
  const other = await another({ "worker.js": (text) => (desks += 1) === 1 ? text.replace("engine._ramble_hear(count)", "(engine = null)") : text });
  await stage("ready", other);
  await other.setInputFiles("#file", [CLIP, CLIP]);
  await other.waitForSelector("#failed li");
  // The next words come from another engine, without a hand.
  await other.waitForFunction(() => document.getElementById("paper").value, null, { timeout: LONG });
  assert.match(await other.textContent("#failed li"), /Your recording is still here/);
  await other.click("#failed button");
  await other.waitForFunction(() => document.getElementById("paper").value.includes("\n\n"), null, { timeout: LONG });
  for (const part of (await other.inputValue("#paper")).split("\n\n")) assert.match(part, SAID);
  assert.equal(await other.locator("#failed li").count(), 0);
  assert.equal(desks, 2);
  await other.click("#clear");
  await other.done();
});

test("a file of the page that never comes is an end, not a wait", async () => {
  const soon = (text) => text.replace("gone, 60_000", "gone, 1_000");
  for (const [name, file] of [["app.js", "/worker.js"], ["worker.js", "/ramble_web.wasm"], ["worker.js", "/engine-relaxed.wasm"]]) {
    const left = [];
    server.manner.instead = (path, answer) => path === file && left.push(answer);
    const other = await another({ [name]: soon });
    await stage("stopped", other);
    assert.equal(await other.textContent("#small"), "Something went wrong. Try again.");
    server.manner.instead = null;
    for (const answer of left) answer.destroy();
    await other.click("#again");
    await stage("ready", other);
    await other.done();
  }
});

test("a page that was nearly left still hears", async () => {
  await page.evaluate(() => { dispatchEvent(new Event("beforeunload", { cancelable: true })); });
  await stage("coming");
  await stage("ready");
  await page.setInputFiles("#file", CLIP);
  assert.match(await words(), SAID);
  await page.click("#clear");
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
  assert.equal(await page.textContent("#small"), "The speech model is damaged. Download it again.");
  assert.equal(await page.textContent("#again"), "Download");
  await page.waitForSelector("#failed li");
  assert.match(await page.textContent("#failed li"), /Your recording is still here/);

  Object.assign(server.manner, { damaged: false, patience: Infinity });
  await page.click("#again");
  await stage("ready");
  assert.match(await words(), /^And so/);
  assert.equal(await page.locator("#failed li").count(), 0);

  // A browser that lost a part of the model later has it come again.
  await page.evaluate(async () => {
    const home = await navigator.storage.getDirectory();
    for await (const [name, file] of home.entries()) {
      if (!name.endsWith(".gguf")) continue;
      const out = await file.createWritable({ keepExistingData: true });
      await out.write(new Uint8Array(4096));
      await out.close();
    }
  });
  await page.reload();
  await stage("stopped");
  assert.equal(await page.textContent("#small"), "The speech model is damaged. Download it again.");
  await page.click("#again");
  await stage("ready");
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
      const [back, away] = await page.evaluate(() => ["restore", "clear"].map((id) => {
        const button = document.getElementById(id);
        button.hidden = false;
        return button.getBoundingClientRect().top;
      }));
      assert.equal(back, away, `Undo and Clear stand apart in ${language} at ${width}`);
    }
  }
});

test("nothing went wrong on the way", () => assert.deepEqual(troubles, []));
