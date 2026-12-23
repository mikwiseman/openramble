// Times the real Windows app: its own window, WebView2 and files, with years of made-up History.
//
//   node scripts/speed/windows.mjs <openramble-desktop.exe> <model.gguf> [dictations] [slowdown]
//
// Prints lines that begin with SPEED. It keeps to a folder of its own, removes it afterwards, and touches neither
// the History nor the settings of a Ramble that is installed. `slowdown` 4 lets the pages run at a quarter of the
// processor. It needs playwright-core and Python; .github/workflows/speed.yml shows how it is run.
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { chromium } from "playwright-core";

const [app, model, dictations = "3000", slowdown = "1"] = process.argv.slice(2);
// Beside the model, which is linked into it: a link stays on its disk.
const support = mkdtempSync(join(dirname(resolve(model)), "ramble-speed-"));
const port = 9222;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const say = (name, result) => {
  const short = Object.fromEntries(Object.entries(result).map(([key, value]) => [key, Math.round(value * 10) / 10]));
  console.log(`SPEED ${dictations} at 1/${slowdown}: ${name.padEnd(44)} ${JSON.stringify(short)}`);
};

console.log(execFileSync("python", [join(import.meta.dirname, "library.py"), support, dictations, "20", model]).toString().trim());
const env = {
  ...process.env,
  OPENRAMBLE_SUPPORT_ROOT: support,
  WEBVIEW2_USER_DATA_FOLDER: join(support, "WebView"),
  WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: `--remote-debugging-port=${port}`,
};
const began = performance.now();
const running = spawn(app, [], { env, stdio: "inherit" });

async function connect() {
  for (;;) {
    try {
      return await chromium.connectOverCDP(`http://127.0.0.1:${port}`);
    } catch (problem) {
      if (performance.now() - began > 60_000) throw problem;
      await wait(20);
    }
  }
}

async function mainPage(browser) {
  while (performance.now() - began < 60_000) {
    const page = browser.contexts().flatMap((context) => context.pages()).find((one) => /index\.html|\/$/.test(one.url()));
    if (page) return page;
    await wait(20);
  }
  throw new Error("the window has no page");
}

try {
  const browser = await connect();
  const page = await mainPage(browser);
  await page.waitForFunction(() => document.getElementById("stage-voice-lock-label")?.textContent, null, { polling: 20, timeout: 60_000 });
  say("start, to a page that answers", { ms: performance.now() - began });
  // The app waits in the tray. Started once more, it shows its window.
  execFileSync(app, [], { env, timeout: 30_000 });
  await page.waitForFunction(() => document.visibilityState === "visible", null, { polling: 50, timeout: 30_000 });
  await wait(3000);

  await page.evaluate(() => {
    const blocks = [];
    new PerformanceObserver((list) => blocks.push(...list.getEntries())).observe({ entryTypes: ["longtask"] });
    const { invoke } = window.__TAURI__.core;

    /** What `deed` costs: the time to the next picture, and the longest stretch in which the page answers nobody. */
    window.timed = async (deed) => {
      blocks.length = 0;
      const from = performance.now();
      deed();
      const picture = await new Promise((done) => requestAnimationFrame(() => setTimeout(() => done(performance.now() - from))));
      for (let quietAt = performance.now(); performance.now() - quietAt < 600;) {
        await new Promise((done) => setTimeout(done, 100));
        const last = blocks.at(-1);
        if (last) quietAt = Math.max(quietAt, last.startTime + last.duration);
      }
      return { picture, longest: Math.max(0, ...blocks.map((one) => one.duration)), blocked: blocks.reduce((sum, one) => sum + one.duration, 0) };
    };

    window.pictures = (ms, each) => new Promise((done) => {
      const at = [];
      const turn = (now) => {
        at.push(now);
        each?.(now - at[0]);
        if (now - at[0] < ms) return requestAnimationFrame(turn);
        const gaps = at.slice(1).map((one, before) => one - at[before]).sort((a, b) => a - b);
        done({ perSecond: (gaps.length * 1000) / (now - at[0]), p95: gaps[Math.floor(gaps.length * 0.95)], worst: gaps.at(-1) });
      };
      requestAnimationFrame(turn);
    });

    /** How long the app's own side takes, and how long the thread of its windows is silent meanwhile. */
    window.asked = async (command, values) => {
      let isDone = false, silent = 0;
      const pulse = (async () => {
        while (!isDone) {
          const from = performance.now();
          await invoke("app_version");
          silent = Math.max(silent, performance.now() - from);
        }
      })();
      const from = performance.now();
      const answer = await invoke(command, values).catch(() => null); // a hosted machine has no microphone
      const ms = performance.now() - from;
      isDone = true;
      await pulse;
      return { ms, silent, kilobytes: JSON.stringify(answer ?? null).length / 1000 };
    };
  });
  const cdp = await page.context().newCDPSession(page);
  if (slowdown !== "1") await cdp.send("Emulation.setCPUThrottlingRate", { rate: Number(slowdown) });

  const timed = (name, deed, value) => page.evaluate(`window.timed(() => (${deed})(${JSON.stringify(value ?? null)}))`).then((result) => say(name, result));
  const click = (selector) => document.querySelector(selector).click();
  const type = (text) => {
    const field = document.getElementById("history-search");
    field.value = text;
    field.dispatchEvent(new Event("input", { bubbles: true }));
  };
  await timed("open History", click, "#nav-history");
  say("scroll History", await page.evaluate(() => {
    const box = document.getElementById("content-scroll");
    return window.pictures(3000, (at) => (box.scrollTop = at * 6));
  }));
  await timed("leave History", click, "#nav-stage");
  await timed("History again", click, "#nav-history");
  await timed("search, a common word", type, "ka");
  await timed("search, two words", type, "karan ter");
  await timed("end the search", type, "");
  await timed("open an hour's transcript", click, "#history .meeting-head");
  await timed("close it", click, "#history .meeting-head");
  await timed("open Settings", click, "#nav-settings");
  for (const [command, values] of [["dictation_history"], ["list_meetings"], ["search_everything", { query: "karan" }], ["numbers"], ["microphone_name"]]) {
    await page.evaluate(([command, values]) => window.asked(command, values), [command, values]);
    say(`the app's side: ${command}`, await page.evaluate(([command, values]) => window.asked(command, values), [command, values]));
  }
  await browser.close();
} finally {
  running.kill();
  await wait(1500);
  rmSync(support, { recursive: true, force: true, maxRetries: 10, retryDelay: 500 });
}
