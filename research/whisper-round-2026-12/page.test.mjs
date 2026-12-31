// node page.test.mjs     walks through the page as a person would, in Chromium.
//
// The cable and the dictation apps are played by this file: whatever the page
// sends to the output comes back as its microphone, and a made-up app types into
// the field. PYTHON=... is the one with numpy, SHOTS=... a folder for pictures.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const { chromium } = createRequire(import.meta.url)("playwright");
const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), "whispers-"));
const round = join(tmp, "round");
const python = process.env.PYTHON ?? "python3";
// Six people of the tests' own shelf.
execFileSync(python, ["-B", "-c", `
import sys, pathlib, test_kit, prepare
kit = test_kit.Kit()
kit.setUp()
for number in range(1, 7): kit.arrive(number)
prepare.prepare(kit.shelf, pathlib.Path(sys.argv[1]))
kit.doCleanups()`, round], { cwd: here });
const { takes } = JSON.parse(readFileSync(join(round, "takes.json")));
const said = Object.fromEntries(takes.map(take => [take.take, take.said]));
const rows = app => readFileSync(join(round, "answers", `${app}.jsonl`), "utf8").trim().split("\n").map(JSON.parse);

const server = spawn(python, ["-B", "-u", "serve.py", round], { cwd: here });
await new Promise(done => server.stdout.once("data", done));
const browser = await chromium.launch({ args: ["--autoplay-policy=no-user-gesture-required"] });
try {
  const page = await browser.newPage({ viewport: { width: 1200, height: 860 } });
  page.setDefaultTimeout(15_000);
  const faults = [];
  page.on("pageerror", error => faults.push(String(error)));
  page.on("console", message => message.type() === "error" && faults.push(message.text()));
  await page.addInitScript(() => {
    // The cable: everything for the output also goes to the microphone.
    const connect = AudioNode.prototype.connect;
    let cable;
    window.volume = 1;
    AudioNode.prototype.connect = function (to, ...rest) {
      if (to instanceof AudioDestinationNode) {
        const level = new GainNode(this.context, { gain: window.volume });
        connect.call(this, level);
        connect.call(level, cable);
      }
      return connect.call(this, to, ...rest);
    };
    const Context = window.AudioContext;
    window.AudioContext = class extends Context {
      constructor(options) { super(options); cable = new MediaStreamAudioDestinationNode(this, { channelCount: 1 }); }
    };
    navigator.mediaDevices.getUserMedia = async () => cable.stream;
  });
  // Which take waits: the page doesn't say it, so its sound file is the sign.
  let waiting;
  page.on("request", request => { waiting = takes.find(take => request.url().endsWith(take.sound))?.take ?? waiting; });
  await page.goto("http://127.0.0.1:8771");

  const until = (id, part) => page.waitForFunction(([id, part]) => document.getElementById(id).textContent.includes(part), [id, part]);
  const shot = name => process.env.SHOTS && page.waitForTimeout(250).then(() => page.screenshot({ path: join(process.env.SHOTS, `${name}.png`) }));
  const type = words => page.evaluate(words => { const box = document.getElementById("box"); box.value += words; box.dispatchEvent(new Event("input", { bubbles: true })); }, words);
  const volume = value => page.evaluate(value => { window.volume = value; }, value);
  const card = async name => (await page.locator("#apps button", { hasText: name }).textContent()).replace(name, "");
  async function open(name, version) {
    await page.locator("#apps button", { hasText: name }).click();
    if (version) await page.fill("[name=version]", version);
    await shot("2-setup");
    await page.click("#who .is-ink");
    await until("heard", "unchanged and just as loud");
    await shot("3-check");
    await page.click("#begin");
    await until("tell", "practice");
  }
  /** One take: Return, it plays, the app is stopped and types, or doesn't. */
  async function take(words, { live = false } = {}) {
    const before = await page.textContent("#count"), one = waiting;
    await page.keyboard.press("Enter");
    if (live) { await until("do", "Let it listen"); await type(words.slice(0, 8)); await until("tell", "stands still"); await type(words.slice(8)); await page.keyboard.press("Enter"); }
    else {
      await until("do", "Stop");
      if (words) await type(words);
      else { await until("go", "Nothing came"); await page.keyboard.press("Enter"); }
    }
    await page.waitForFunction(before => document.getElementById("count").textContent !== before, before);
    return one;
  }

  // The check finds a dead cable, a quiet one and a good one.
  await until("apps", "Typeless");
  await shot("1-start");
  assert.match(await card("Typeless"), /^0 of 6 people, \d+ minutes left$/);
  await volume(0);
  await page.locator("#apps button", { hasText: "Typeless" }).click();
  await page.fill("[name=version]", "1.9");
  await page.click("#who .is-ink");
  await until("heard", "Nothing came back");
  await volume(0.25);
  await page.click("#check-again");
  await until("heard", "12 dB too quiet");
  assert.equal(await page.isVisible("#begin"), false);
  await volume(1);
  await page.click("#check-again");
  await until("heard", "unchanged and just as loud");
  await page.click("#begin");

  // Practice can be read, a real text can't, and it isn't written down.
  await until("tell", "The kettle is on");
  await shot("4-practice");
  await take("The kettle is on");
  await until("count", "person 1 of 6, take 1 of 11");
  await shot("5-start-it");
  assert.equal(await page.evaluate(() => getComputedStyle(document.getElementById("box")).color), "rgba(0, 0, 0, 0)");

  // An app that writes while it listens, a text that comes too late, nothing at all, and a wrong key.
  const first = waiting;
  await take(said[first], { live: true });
  const slow = waiting;
  await take("");
  await type(said[slow]);
  await page.waitForFunction(() => document.getElementById("box").value === "");
  const empty = await take("");
  const wrong = waiting;
  await page.keyboard.press("Enter");
  await until("do", "Stop Typeless");
  await page.click("#more button");
  await until("do", "Start Typeless");
  assert.equal(waiting, wrong);
  // What the app still writes for the take that broke belongs to nobody, and least to the one before it.
  await type("half of it");
  await take(said[wrong]);
  // An app that turns the sound down goes back to the check, and the take comes again.
  const muted = waiting;
  await volume(0.1);
  await page.keyboard.press("Enter");
  await until("do", "Stop Typeless");
  await type(said[muted].slice(0, 20));
  await shot("6-stop-it");
  await until("heard", "Typeless made the sound 20 dB quieter");
  await shot("7-changed");
  await volume(1);
  await page.click("#check-again");
  await until("heard", "unchanged");
  await page.click("#begin");
  await until("tell", "practice");
  await take("The kettle is on");
  assert.equal(waiting, muted);

  // The window is closed while a take plays. Later it goes on there, with version and settings.
  await page.keyboard.press("Enter");
  await until("do", "Let it listen");
  await page.reload();
  await until("apps", "Typeless");
  assert.match(await card("Typeless"), /^0 of 6 people/);
  await open("Typeless");
  await take("The kettle is on");
  assert.equal(waiting, muted);
  assert.match(await page.textContent("#left"), /8 left/);
  await take(said[muted]);
  assert.match(await page.textContent("#left"), /7 left/);

  // Five people, a pause, the last one, the end.
  let taken = 0;
  while (!(await page.isVisible("#end"))) {
    if (await page.isVisible("#pause")) { await shot("8-pause"); assert.equal(taken, 50); await page.click("#go-on"); await until("do", "Start"); }
    else { await take(said[waiting] || "somebody talks"); taken++; }
    await page.waitForTimeout(80);
  }
  assert.equal(taken, 6 * 11 - 5);
  await shot("9-end");
  await page.click("#next");
  await until("apps", "Done");
  await page.locator("#apps button", { hasText: "Superwhisper" }).click();
  await page.click("#out");
  await until("apps", "Left out");
  await shot("10-later");
  assert.deepEqual(faults, []);

  const mine = rows("typeless"), kept = mine.filter(row => ["ok", "empty"].includes(row.status));
  const last = Object.fromEntries(kept.map(row => [row.take, row]));
  assert.equal(Object.keys(last).length, 66);
  assert.ok(mine.every(row => row.version === "1.9" && said[row.take] !== undefined && row.take !== takes[0].take));
  assert.equal(mine.filter(row => row.status === "played").length, 66 + 3);
  assert.deepEqual(mine.filter(row => row.status === "broken").map(row => [row.take, row.why]), [[wrong, "a wrong key"], [muted, "the app changed the sound"]]);
  assert.ok(kept.every(row => Math.abs(row.heard_db) < 1.5), "a good cable is never doubted");
  assert.deepEqual([last[slow].late, last[slow].text, last[empty].status, last[first].text, last[wrong].text], [true, said[slow], "empty", said[first], said[wrong]]);
  assert.equal(rows("superwhisper")[0].status, "out");
  console.log("The page works: check, practice, live text, late text, nothing, wrong key, turned down, closed window, pause, end, left out.");
} finally {
  await browser.close();
  server.kill();
  rmSync(tmp, { recursive: true });
}
