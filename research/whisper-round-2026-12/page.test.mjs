// node page.test.mjs     walks through the page as a person would, in Chromium.
//
// The cable and the dictation apps are played by this file: whatever the page
// sends to the output comes back as its microphone, and a made-up app types into
// the field. PYTHON=... is the one with numpy, SHOTS=... a folder for pictures.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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

const again = take => ["played", "broken"].map(status => JSON.stringify({ app: "wispr-flow", version: "2", setup: "", take, text: "", status, why: "", late: false, heard_db: 0 }) + "\n").join("");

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
    const connect = AudioNode.prototype.connect, start = AudioBufferSourceNode.prototype.start;
    let cable;
    window.volume = 1;
    window.hole = 0;
    AudioNode.prototype.connect = function (to, ...rest) {
      if (to instanceof AudioDestinationNode) {
        const level = new GainNode(this.context, { gain: window.volume });
        connect.call(this, level);
        connect.call(level, cable);
        this.level = level;
      }
      return connect.call(this, to, ...rest);
    };
    // The last seconds of a recording don't arrive. Half a second of silence comes after it.
    AudioBufferSourceNode.prototype.start = function (at) {
      if (window.hole) this.level.gain.setValueAtTime(0, at + this.buffer.duration - 0.5 - window.hole);
      return start.call(this, at);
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
    // Nobody goes on before every line is ticked.
    await page.click("#who .is-ink");
    assert.ok(await page.isVisible("#setup"));
    for (const box of await page.locator("#before input").all()) await box.check();
    await shot("2-setup");
    await page.click("#who .is-ink");
    await until("heard", "unchanged and just as loud");
    await shot("3-check");
    await page.click("#begin");
    await until("tell", "practice");
  }
  const lastOf = (app, take) => rows(app).filter(row => row.take === take).at(-1);
  const written = async (app, take, text) => { while (lastOf(app, take)?.text !== text) await page.waitForTimeout(50); };
  /** One take: Return, it plays, the app is stopped and types, or doesn't, and Return says that this was all.
      `during` comes while the sound still plays. */
  async function take(words, { during = "" } = {}) {
    const before = await page.textContent("#count"), one = waiting;
    await page.keyboard.press("Enter");
    if (during) { await until("do", "Let it listen"); await type(during); }
    await until("do", "Stop");
    if (words) await type(words);
    await until("go", words || during && !words ? "Its text is complete" : "Nothing came");
    await page.keyboard.press("Enter");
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
  await page.fill("[name=more]", "Context Awareness on");
  for (const box of await page.locator("#before input").all()) await box.check();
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

  // A text that comes when the next take already waits, one that comes while the next one plays,
  // nothing at all, and a wrong key.
  const slow = await take("");
  await type(said[slow]);
  await written("typeless", slow, said[slow]);
  const slower = await take("");
  await take(said[waiting], { during: said[slower] });
  const empty = await take("");
  // An app that corrects itself after the person went on: nobody knows what is right, so it is heard once more.
  const twice = await take("a draft");
  await type("the final answer");
  await page.waitForFunction(take => now?.state === "ready" && now.take.take === take, twice);
  assert.equal(lastOf("typeless", twice).why, "a second text came");
  await take(said[twice]);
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
  await until("go", "Its text is complete");
  await page.keyboard.press("Enter");
  await until("heard", "Typeless made the sound 20 dB quieter");
  await shot("7-changed");
  await volume(1);
  await page.click("#check-again");
  await until("heard", "unchanged");
  await page.click("#begin");
  await until("tell", "practice");
  await take("The kettle is on");
  assert.equal(waiting, muted);
  // The last tenth of a second doesn't arrive: as loud as before, all in all, and still not the same sound.
  await page.evaluate(() => { window.hole = 0.1; });
  await page.keyboard.press("Enter");
  await until("do", "Stop Typeless");
  await type("cut off");
  await until("go", "Its text is complete");
  await page.keyboard.press("Enter");
  await until("heard", "A part of the sound was missing while Typeless listened.");
  await page.evaluate(() => { window.hole = 0; });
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
  assert.match(await page.textContent("#left"), /6 left/);
  await take(said[muted]);
  assert.match(await page.textContent("#left"), /5 left/);

  // Five people, a pause, the last one, the end.
  let taken = 0;
  while (!(await page.isVisible("#end"))) {
    if (await page.isVisible("#pause")) { await shot("8-pause"); assert.equal(taken, 48); await page.click("#go-on"); await until("do", "Start"); }
    else { await take(said[waiting] || "somebody talks"); taken++; }
    await page.waitForTimeout(80);
  }
  assert.equal(taken, 6 * 11 - 7);
  await shot("9-end");
  await page.click("#next");
  await until("apps", "Done");
  await page.locator("#apps button", { hasText: "Superwhisper" }).click();
  await page.click("#out");
  await until("apps", "Left out");
  await shot("10-later");

  // An app that writes while it listens: practice shows it, and then the words belong to the take that plays.
  await open("Apple Dictation", "26.4");
  await take(" on", { during: "The kettle is" });
  const live = await take(said[waiting].slice(8), { during: said[waiting].slice(0, 8) });
  assert.equal(lastOf("apple-dictation", live).text, said[live]);

  // The tenth time broke off in the middle. There is no eleventh, and a fault that comes now stops the sitting all the same.
  const counted = takes.filter(take => take.kind !== "practice");
  writeFileSync(join(round, "answers", "wispr-flow.jsonl"), again(counted[0].take).repeat(11).replace(/.*\n$/, ""));
  await page.reload();
  await open("Wispr Flow");
  await take("The kettle is on");
  assert.equal(waiting, counted[1].take);
  assert.deepEqual([lastOf("wispr-flow", counted[0].take).status, lastOf("wispr-flow", counted[0].take).why], ["empty", "it broke off, and nothing may be played once more"]);
  assert.equal(await page.isDisabled("#more button"), true);
  await volume(0.1);
  await page.keyboard.press("Enter");
  await until("do", "Stop Wispr Flow");
  await type("half of it");
  await until("go", "Its text is complete");
  await page.keyboard.press("Enter");
  await until("heard", "this take stays as it is");
  assert.deepEqual([lastOf("wispr-flow", counted[1].take).status, lastOf("wispr-flow", counted[1].take).text], ["ok", "half of it"]);
  await volume(1);

  // Whoever reads the practice sound took the consent back.
  await page.route("**/round", async route => {
    const reply = await route.fetch(), body = await reply.json();
    await route.fulfill({ response: reply, json: { ...body, takes: body.takes.filter(take => take.kind !== "practice") } });
  });
  await page.reload();
  await page.locator("#apps button", { hasText: "Wispr Flow" }).click();
  for (const box of await page.locator("#before input").all()) await box.check();
  await page.click("#who .is-ink");
  await until("heard", "There is no practice sound");
  assert.equal(await page.isVisible("#begin"), false);
  assert.deepEqual(faults, []);

  const mine = rows("typeless"), kept = mine.filter(row => ["ok", "empty"].includes(row.status));
  const last = Object.fromEntries(kept.map(row => [row.take, row]));
  assert.equal(Object.keys(last).length, 66);
  assert.ok(mine.every(row => row.version === "1.9" && said[row.take] !== undefined && row.take !== takes[0].take));
  assert.ok(mine.every(row => row.setup.includes("Cloud Sync") && row.setup.endsWith(" | Context Awareness on")), "what was ticked is what is written down");
  assert.equal(mine.filter(row => row.status === "played").length, 66 + 5);
  assert.deepEqual(mine.filter(row => row.status === "broken").map(row => [row.take, row.why]),
    [[twice, "a second text came"], [wrong, "a wrong key"], [muted, "the app changed the sound"], [muted, "a part of the sound was missing"]]);
  assert.ok(kept.every(row => Math.abs(row.heard_db) < 1.5), "a good cable is never doubted");
  assert.deepEqual([slow, slower].map(take => [last[take].late, last[take].text]), [[true, said[slow]], [true, said[slower]]]);
  assert.deepEqual([last[empty].status, last[twice].text, last[wrong].text], ["empty", said[twice], said[wrong]]);
  assert.equal(rows("superwhisper")[0].status, "out");
  console.log("The page works: check, practice, live text, late text, a second text, nothing, wrong key, turned down, a hole, closed window, pause, end, left out, ten times and no more.");
} finally {
  await browser.close();
  server.kill();
  rmSync(tmp, { recursive: true });
}
