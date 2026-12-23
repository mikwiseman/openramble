// Times the real Windows app: its own window, WebView2 and files, with years of made-up History.
//
//   node scripts/speed/windows.mjs <openramble-desktop.exe> <model.gguf> [dictations] [slowdown]
//
// Prints lines that begin with SPEED. It keeps to a folder of its own, removes it afterwards, and touches neither
// the History nor the settings of a Ramble that is installed. `slowdown` 4 lets the pages run at a quarter of the
// processor. It needs playwright-core and Python; .github/workflows/speed.yml shows how it is run. The steps are in
// pages.mjs, which knows the page the app had before and the one window it has now.
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { chromium } from "playwright-core";
import { walk, watch, whichPage } from "./pages.mjs";

const [app, model, dictations = "3000", slowdown = "1"] = process.argv.slice(2);
// Beside the model, which is linked into it: a link stays on its disk.
const support = mkdtempSync(join(dirname(resolve(model)), "ramble-speed-"));
const port = 9222;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const say = (name, result) => {
  const short = result && JSON.stringify(Object.fromEntries(Object.entries(result).map(([key, value]) => [key, Math.round(value * 10) / 10])));
  console.log(`SPEED ${dictations} at 1/${slowdown}: ${name.padEnd(44)} ${short ?? "nothing to do, it stands there"}`);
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
  const name = await whichPage(page);
  say("start, to a page that answers", { ms: performance.now() - began });
  console.log(`SPEED ${dictations} at 1/${slowdown}: it is ${name}`);
  // The app waits in the tray. Started once more, it shows its window.
  execFileSync(app, [], { env, timeout: 30_000 });
  await page.waitForFunction(() => document.visibilityState === "visible", null, { polling: 50, timeout: 30_000 });
  await wait(3000);

  await watch(page);
  const cdp = await page.context().newCDPSession(page);
  if (slowdown !== "1") await cdp.send("Emulation.setCPUThrottlingRate", { rate: Number(slowdown) });

  await walk(page, name, say);
  await browser.close();
} finally {
  running.kill();
  await wait(1500);
  rmSync(support, { recursive: true, force: true, maxRetries: 10, retryDelay: 500 });
}
