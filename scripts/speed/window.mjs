// Times the page of the Windows and Linux app in Chromium, an earlier revision against this one, in half a minute.
//
//   mkdir /tmp/before && git archive <revision> apps/desktop | tar x -C /tmp/before
//   NODE_PATH=$(npm root -g) node scripts/speed/window.mjs /tmp/before . [dictations] [slowdown] [port]
//
// Each folder is a repository, or the part of one that apps/desktop is. Its own tests/preview.mjs stands in for the
// app's side, so this says nothing about files, the engine or WebView2: windows.mjs times those. `slowdown` 4 lets
// the page run at a quarter of the processor. It knows the old page and the one window (pages.mjs).
import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { PAGES, click, watch, whichPage } from "./pages.mjs";

const { chromium } = createRequire(import.meta.url)("playwright");
const [before, now, dictations = "3000", slowdown = "1", port = "8390"] = process.argv.slice(2);
if (!now) throw new Error("usage: window.mjs <folder before> <folder now> [dictations] [slowdown] [port]");
const TIMES = 5;
const STEPS = 60;
const middle = (all) => [...all].sort((one, two) => one - two)[all.length >> 1];
const middles = (all) => Object.fromEntries(Object.keys(all[0]).map((name) => [name, middle(all.map((one) => one[name]))]));

async function time(folder) {
  const server = spawn(process.execPath, [join(resolve(folder), "apps/desktop/tests/preview.mjs"), port], { stdio: ["ignore", "pipe", "inherit"] });
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  try {
    await new Promise((ready, failed) => {
      server.stdout.once("data", ready);
      server.once("exit", () => failed(new Error(`${folder}: preview.mjs did not start`)));
    });
    const address = `http://localhost:${port}/index.html?platform=linux&model=ready&recordings=50&hour=1&many=${dictations}`;
    const said = {};

    // ---------- until what was said stands there ----------
    const starts = [];
    let page, name, cdp;
    for (let turn = 0; turn < TIMES; turn++) {
      await page?.close();
      page = await browser.newPage({ viewport: { width: 1080, height: 760 } });
      page.on("pageerror", ({ message }) => console.error(`${folder}: ${message}`));
      cdp = await page.context().newCDPSession(page);
      if (slowdown !== "1") await cdp.send("Emulation.setCPUThrottlingRate", { rate: Number(slowdown) });
      await page.goto(address, { waitUntil: "commit" });
      name = await whichPage(page);
      starts.push(await page.evaluate(async ({ list, rows }) => {
        const picture = () => new Promise((done) => requestAnimationFrame(() => setTimeout(done)));
        await picture();
        const words = performance.now();
        if (list) document.querySelector(list).click();
        while (!document.querySelector(rows)) await picture();
        await picture();
        return { words, "the list": performance.now() };
      }, PAGES[name]));
      await page.waitForTimeout(500);
    }
    const at = PAGES[name];
    const { words, "the list": list } = middles(starts);
    said["start: ms until there are words"] = words;
    said["start: ms until the list, clicked for if need be"] = list;

    await watch(page);
    // The page that stands in for the app is slower or quicker from one revision to the next, and that is no news.
    said["the stand-in's list, ms of all that waits for it"] = await page.evaluate(async () => {
      const from = performance.now();
      for (let turn = 0; turn < 5; turn++) await window.__TAURI__.core.invoke("dictation_history");
      return (performance.now() - from) / 5;
    });
    await cdp.send("Performance.enable");
    const work = async () => Object.fromEntries((await cdp.send("Performance.getMetrics")).metrics.map((one) => [one.name, one.value]));
    const elements = () => page.evaluate(() => document.querySelectorAll("*").length);
    said["elements on the page"] = await elements();
    said["memory of its scripts, MB"] = (await work()).JSHeapUsedSize / 1e6;

    // ---------- one step of the wheel ----------
    const from = await work();
    const gaps = await page.evaluate(async ([selector, steps]) => {
      const box = document.querySelector(selector);
      const next = () => new Promise(requestAnimationFrame);
      const gaps = [];
      for (let last = await next(), step = 0; step < steps; step++) {
        box.scrollTop += 330;
        const now = await next();
        gaps.push(now - last);
        last = now;
      }
      return gaps;
    }, [at.scroller, STEPS]);
    await page.waitForTimeout(500); // rows that are made only once the list rests
    const to = await work();
    said["one step of scrolling: ms of work"] = ((to.TaskDuration - from.TaskDuration) * 1000) / STEPS;
    said["one step of scrolling: ms of that in scripts"] = ((to.ScriptDuration - from.ScriptDuration) * 1000) / STEPS;
    said["one step of scrolling: longest wait for a picture"] = Math.max(...gaps);
    said["elements after the scrolling"] = await elements();
    await page.evaluate((selector) => (document.querySelector(selector).scrollTop = 0), at.scroller);
    await page.waitForTimeout(300);

    // ---------- a row is opened ----------
    for (const [what, selector, back] of [["a dictation", at.dictation, at.first], ["an hour of a recording", at.hour, at.closesHour]]) {
      if (!selector) continue;
      const opened = [];
      for (let turn = 0; turn < 3; turn++) {
        opened.push(await click(page, selector));
        await click(page, back);
      }
      const { picture, stands, longest } = middles(opened);
      Object.assign(said, { [`open ${what}: ms to a picture`]: picture, [`open ${what}: ms until it stands`]: stands, [`open ${what}: longest silence`]: longest });
    }

    // ---------- a new dictation arrives ----------
    const arrivals = [];
    for (let turn = 0; turn < TIMES; turn++) {
      arrivals.push(await page.evaluate(async (rows) => {
        const before = new Set([...document.querySelectorAll(rows)].map((row) => row.dataset.id));
        await window.__TAURI__.core.invoke("library_record", { action: "finish" });
        let shown = null;
        const cost = await window.timed(() => {
          const from = performance.now();
          window.__preview.emit("history-changed", null);
          const look = () => {
            if ([...document.querySelectorAll(rows)].some((row) => row.dataset.id.startsWith("take-") && !before.has(row.dataset.id))) shown = performance.now() - from;
            else if (performance.now() - from < 5000) requestAnimationFrame(look);
          };
          look();
        });
        if (shown === null) throw new Error("the new dictation did not come");
        return { shown, longest: cost.longest };
      }, at.rows));
    }
    const { shown, longest } = middles(arrivals);
    said["a new dictation: ms until its row stands"] = shown;
    said["a new dictation: longest silence"] = longest;
    return { name, said };
  } finally {
    await browser.close();
    server.kill();
    await new Promise((done) => server.once("exit", done));
  }
}

const began = performance.now();
const [one, two] = [await time(before), await time(now)];
const print = (what, first, second) => console.log(`${what.padEnd(52)} ${String(first).padStart(16)} ${String(second).padStart(16)}`);
const short = (value) => (value === undefined ? "-" : value >= 100 ? Math.round(value) : Math.round(value * 10) / 10);
print(`${dictations} dictations, at 1/${slowdown} of the processor`, one.name, two.name);
for (const what of new Set([...Object.keys(two.said), ...Object.keys(one.said)])) print(what, short(one.said[what]), short(two.said[what]));
console.log(`${Math.round((performance.now() - began) / 1000)} seconds`);
