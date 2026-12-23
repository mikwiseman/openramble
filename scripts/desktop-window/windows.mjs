// Goes through the real Windows app on a made-up library, speaks to it, and photographs the screen.
//
//   node scripts/desktop-window/windows.mjs <openramble-desktop.exe> <model.gguf> <sentence.wav> <pictures>
//
// For a machine nobody sits at: it holds keys, opens Notepad and changes the colours of Windows. It keeps to a
// folder of its own and touches neither the History nor the settings of a Ramble that is installed. The sentence is
// played on the default speakers, so the default microphone has to hear them; .github/workflows/window-on-screen.yml
// has a cable for that. Needs playwright-core, and Python with numpy.
import { execFile, execFileSync, spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { promisify } from "node:util";
import { chromium } from "playwright-core";

const [app, model, sentence, pictures] = process.argv.slice(2).map((path) => resolve(path));
mkdirSync(pictures, { recursive: true });
// Beside the model, which is linked into it: a link stays on its disk.
const world = mkdtempSync(join(dirname(model), "ramble-window-"));
const support = join(world, "Ramble");
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const windows = (deed, what) =>
  promisify(execFile)("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", join(import.meta.dirname, "windows.ps1"), deed, what]);
const photo = (name) => windows("photo", join(pictures, `${name}.png`));

execFileSync("python", [join(import.meta.dirname, "world.py"), support, model], { stdio: "inherit" });
const env = { ...process.env, OPENRAMBLE_SUPPORT_ROOT: support, WEBVIEW2_USER_DATA_FOLDER: join(world, "WebView") };
const running = spawn(app, [], { env, stdio: "inherit" });
const faults = [];

async function mainPage() {
  for (let left = 300; left > 0; left -= 1, await wait(200)) {
    const browser = await chromium.connectOverCDP("http://127.0.0.1:9222").catch(() => null);
    const pages = browser?.contexts().flatMap((context) => context.pages()) ?? [];
    const page = pages.find((one) => /index\.html|\/$/.test(one.url()));
    if (page) return page;
    await browser?.close();
  }
  throw new Error("the window has no page");
}

/** One step. What goes wrong is said, and the next step is still taken. */
async function step(name, deed) {
  try {
    await deed();
    console.log(`good   ${name}`);
  } catch (problem) {
    faults.push(name);
    console.log(`FAULT  ${name}: ${problem.message.split("\n")[0]}`);
    await photo(`fault-${faults.length}`).catch(() => {});
  }
}

try {
  const page = await mainPage();
  page.setDefaultTimeout(15_000);
  page.on("pageerror", (error) => faults.push(error.message) && console.log(`FAULT  in the page: ${error.message}`));
  const press = (does) => page.locator(`[data-does="${does}"]:visible`).first().click();
  const row = (words) => page.locator(".row[data-id]", { hasText: words }).first().click();
  /** Waits until the sentence stands on the sheet. */
  const isWritten = async (within) => {
    await page.locator(".sheet", { hasText: /ask what you can do for your country/i }).waitFor({ timeout: within });
    console.log(`       it wrote: ${(await page.locator(".sheet").innerText()).replaceAll(/\s+/g, " ").slice(0, 300)}`);
  };

  await wait(4000);
  await photo("0-only-the-tray");
  // The app waits in the tray. Started once more, it shows its window.
  execFileSync(app, [], { env, timeout: 30_000 });
  await page.waitForFunction(() => document.visibilityState === "visible");
  await windows("place", "60,40,1096,799");
  await wait(2500);

  await step("Home", async () => {
    console.log(`       it says: ${(await page.locator(".sheet").innerText()).replaceAll(/\s+/g, " ")}`);
    await photo("1-home");
  });
  await step("a recording", async () => (await row("Spring market"), await wait(1200), await photo("2-recording")));
  await step("a dictation", async () => (await row("I walked along"), await wait(1200), await photo("3-dictation")));
  await step("settings", async () => (await press("place-settings"), await wait(1200), await photo("4-settings")));
  await step("dictionary", async () => (await press("place-dictionary"), await wait(1200), await photo("5-dictionary")));
  await step("search", async () => {
    await page.locator("#search").fill("plan");
    await wait(1200);
    await photo("6-search");
    await page.locator("#search").fill("");
  });

  await step("a recording made in the window", async () => {
    await press("place-home");
    await press("record");
    await wait(1200);
    const said = windows("say", sentence);
    await wait(8500);
    await photo("7-recording-now");
    await said;
    await wait(1500);
    await press("stop");
    await isWritten(60_000);
    await photo("8-recorded");
  });
  await step("a recording with this computer's sound", async () => {
    await press("record-menu");
    await wait(500);
    await photo("9-record-menu");
    await press("record-both");
    await wait(1500);
    await photo("10-first-the-law");
    const goOn = page.getByRole("button", { name: "Continue", exact: true }).last();
    if (await goOn.isVisible()) await goOn.click();
    await wait(1500);
    await windows("say", sentence);
    await photo("11-with-this-computers-sound");
    await wait(1500);
    await press("stop");
    await isWritten(90_000);
    await wait(1000);
    await photo("12-both-sides");
  });
  await step("a dictation into Notepad", async () => {
    spawn("notepad.exe", [], { detached: true, stdio: "ignore" }).unref();
    await wait(4000);
    await photo("13-notepad");
    const said = windows("dictate", sentence);
    await wait(7000);
    await photo("14-dictating");
    await said;
    await wait(6000);
    await photo("15-dictated");
    // The words are the newest in the list.
    await windows("front", "Ramble");
    const newest = await page.locator(".row[data-id]").first().innerText();
    if (!/fellow Americans/i.test(newest)) throw new Error(`the newest in the list is ${JSON.stringify(newest)}`);
  });
  await step("dark", async () => {
    await windows("dark", "on");
    await windows("front", "Ramble");
    await press("place-home");
    await wait(2500);
    await photo("16-dark");
    await row("Spring market");
    await wait(1200);
    await photo("17-dark-recording");
  });
  await step("a small window", async () => {
    await windows("place", "60,40,640,600");
    await press("place-home").catch(() => {});
    await wait(1500);
    await photo("18-small");
  });
} finally {
  running.kill();
  await wait(1500);
  rmSync(world, { recursive: true, force: true, maxRetries: 10, retryDelay: 500 });
}
console.log(faults.length ? `${faults.length} faults` : "everything answered");
process.exit(faults.length ? 1 : 0);
