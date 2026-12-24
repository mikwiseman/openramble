// Probe, not to be merged: the first minute of Ramble out of a Store package on a real Windows.
import { execFile, spawn } from "node:child_process";
import { mkdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { promisify } from "node:util";
import { chromium } from "playwright-core";
const [name, sentence, pictures, ...lesson] = process.argv.slice(2);
mkdirSync(pictures, { recursive: true });
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const shell = async (...rest) => (await promisify(execFile)("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", ...rest])).stdout.trim();
const windows = (deed, ...rest) => shell("-File", "scripts/desktop-window/windows.ps1", deed, ...rest);
const begun = Date.now();
const at = (what) => console.log(`${((Date.now() - begun) / 1000).toFixed(1).padStart(6)} s  ${what}`);
let count = 10;
const photo = async (what) => { const file = join(resolve(pictures), `${count++}-${what}.png`); await windows("photo", file).catch((e) => at(`no photo: ${e.message.slice(0, 200)}`)); at(`photo ${what}`); };
const step = async (what, deed) => { try { await deed(); at(`good   ${what}`); } catch (e) { at(`FAULT  ${what}: ${e.message.split("\n").slice(0, 3).join(" ")}`); await photo("fault"); } };
spawn("explorer.exe", [`shell:AppsFolder\\${name}`], { detached: true, stdio: "ignore" }).unref();
let page;
for (let left = 300; left > 0 && !page; left -= 1, await wait(200)) {
  const browser = await chromium.connectOverCDP("http://127.0.0.1:9222").catch(() => null);
  page = browser?.contexts().flatMap((c) => c.pages()).find((one) => /index\.html|\/$/.test(one.url()));
  if (!page) await browser?.close();
}
if (!page) { await photo("nothing"); throw new Error("the window has no page"); }
page.setDefaultTimeout(20_000);
await page.emulateMedia({ colorScheme: null, reducedMotion: null, forcedColors: null, contrast: null });
page.on("pageerror", (e) => at(`FAULT in the page: ${e.message}`));
const press = (does) => page.locator(`[data-does="${does}"]:visible`).first().click();
const button = (label) => page.getByRole("button", { name: label, exact: true }).first().click();
const says = async () => (await page.locator("body").innerText()).replaceAll(/\s+/g, " ").slice(0, 700);
await page.waitForFunction(() => document.visibilityState === "visible");
await page.locator('[data-does="download"]:visible').first().waitFor();
at("the first page is there"); await photo("first-page"); at(await says());
let asked;
await step("download", async () => { await press("download"); asked = Date.now(); await wait(1500); });
await step("the lesson is offered", async () => { await page.locator('[data-does="teach"]:visible:not([disabled]):not([aria-disabled="true"])').first().waitFor({ timeout: 120_000 }); await photo("lesson-offered"); });
await step("the lesson", async () => {
  await press("teach"); await wait(700); await button("Start"); await wait(2500); await photo("windows-asks");
  await shell("-File", "probe/answer.ps1", "846", "558"); await wait(1500); await photo("answered-yes"); at(await says());
  if (await page.getByRole("button", { name: "Start", exact: true }).first().isVisible().catch(() => false)) { at("Start has to be pressed again"); await button("Start"); }
  const start = Date.now();
  const said = (async () => { for (const line of lesson) { await windows("say", resolve(line)); if (await page.getByText("Ramble knows your voice").first().isVisible().catch(() => false)) break; } })();
  await wait(6000); await photo("reading");
  await page.getByText("Ramble knows your voice").first().waitFor({ timeout: 60_000 }); at(`the voice is known, ${((Date.now() - start) / 1000).toFixed(1)} s after Start`);
  await said; await photo("known");
});
await step("back to the first page", async () => {
  if (await page.locator(".cafe-with").first().isVisible().catch(() => false)) return;
  await button("Done"); await wait(500); await photo("after-the-lesson");
});
await step("the café is offered", async () => {
  if (await page.locator(".cafe-with").first().isVisible().catch(() => false)) return;
  await page.locator('[data-does="visit-cafe"]:visible').first().waitFor({ timeout: 90_000 }); at(`the model is here, ${((Date.now() - asked) / 1000).toFixed(1)} s after the press`);
  await photo("cafe-offered"); await press("visit-cafe");
});
await step("the café", async () => {
  const from = Date.now(); await page.locator(".cafe-with").first().waitFor({ timeout: 120_000 }); at(`written after ${((Date.now() - from) / 1000).toFixed(1)} s`);
  await wait(500); at(await says()); await photo("cafe"); await press("play-cafe"); await wait(2000); await photo("cafe-plays"); await wait(12_000); await button("Done"); await wait(600); await photo("ready");
});
await step("a first dictation on the page", async () => {
  await windows("front"); await windows("dictate", resolve(sentence)); await wait(5000); await photo("first-dictation");
  at(await page.locator('[data-does="practice"]').first().inputValue());
});
await step("Start", async () => { await press("leave"); await wait(1500); await photo("home"); });
await step("a dictation into Notepad", async () => {
  spawn("notepad.exe", [], { detached: true, stdio: "ignore" }).unref(); await wait(4000);
  await windows("front", "", "notepad"); await windows("dictate", resolve(sentence)); await wait(6000); await photo("notepad");
  const typed = await windows("typed", "", "notepad"); at(`Notepad has: ${typed}`); if (!/your country/i.test(typed)) throw new Error("the words are not there");
});
await step("start with the computer", async () => {
  const invoke = (what, more) => page.evaluate(([w, m]) => window.__TAURI__?.core?.invoke(w, m) ?? window.__TAURI_INTERNALS__.invoke(w, m), [what, more]);
  await invoke("set_start_at_login", { enabled: true }); at(`the app believes: ${await invoke("start_at_login")}`);
  at(`Windows has: ${await shell("-Command", "(Get-ItemProperty 'HKCU:/Software/Microsoft/Windows/CurrentVersion/Run' | Select-Object * -ExcludeProperty PS* | Out-String).Trim()")}`);
});
await step("somebody who answers No", async () => {
  const key = `HKCU:/Software/Microsoft/Windows/CurrentVersion/CapabilityAccessManager/ConsentStore/microphone/${name.split("!")[0]}`;
  at(`Windows keeps: ${await shell("-Command", `(Get-ItemProperty '${key}').Value; Set-ItemProperty '${key}' Value Deny`)}`); await wait(1500);
  await windows("front"); await windows("dictate", resolve(sentence)); await wait(4000); await photo("answered-no"); at(await says());
});
process.exit(0);
