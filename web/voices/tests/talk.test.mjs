// The clock is the sound itself. Nothing in these walks opens a device.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import { lay } from "../lay.mjs";
import { farewell, pack } from "../parcel.js";

const at = (path) => fileURLToPath(new URL(path, import.meta.url));
const words = async () => JSON.parse(await readFile(at("../talk/words.json"), "utf8"));
const place = { who: "Test, 1 Street", name: "Test", contact: "a@b.example", country: "in Nowhere" };

async function folder(t) {
  const work = await mkdtemp(join(tmpdir(), "talks-"));
  t.after(() => rm(work, { recursive: true, force: true }));
  return work;
}

function tool(work, ...args) {
  const { status, stdout, stderr } = spawnSync("python3", ["-B", at("../mac/voices.py"), "--folder", join(work, "box"), ...args], { encoding: "utf8" });
  assert.equal(stderr, "");
  return { status, stdout };
}

test("forty seconds, the next pause, and at most ten seconds more", async () => {
  const { ends } = await import("../talk/steps.js");
  const voice = Array(800).fill(-23);
  const pause = [...voice.slice(0, -10), ...Array(10).fill(-52)];
  assert.equal(ends({ seconds: 39.99, levels: pause }), false);
  assert.equal(ends({ seconds: 40, levels: pause }), true);
  assert.equal(ends({ seconds: 40, levels: voice }), false);
  assert.equal(ends({ seconds: 49.99, levels: voice }), false);
  assert.equal(ends({ seconds: 50, levels: voice }), true);
});

test("only the talk shelf accepts a talk, counts all 25 different films and removes their labels", async (t) => {
  const work = await folder(t);
  const { stepsOf } = await import("../talk/steps.js");
  const person = crypto.randomUUID();
  const steps = stepsOf(await words(), "ru");
  const takes = steps.map((step) => {
    const seconds = step.kind === "talk" ? 40 : 2;
    return { ...step, round: "talk", id: crypto.randomUUID(), time: new Date().toISOString(), language: "ru",
      channels: 1, bits: 24, rate: 8000, seconds, film: { began: 0, seconds, pictures: seconds * 30, width: 640, height: 480, faces: 1 } };
  });
  const signed = { name: "Anna Example", language: "ru", documents: [{ id: "talk", text: "Yes." }] };
  const save = async (file) => {
    const path = join(work, file.name);
    await writeFile(path, new Uint8Array(await file.arrayBuffer()));
    return path;
  };
  const file = (takes) => pack({ person, number: 1, signed, takes, round: "talk", before: [],
    soundOf: (id) => [new Uint8Array(takes.find((one) => one.id === id).seconds * 8000 * 3)],
    filmOf: () => new Uint8Array([1, 2]) });
  const talks = (...args) => tool(work, "--talks", ...args);
  for (const round of [undefined, "whisper"]) {
    const other = await pack({ person, number: 1, signed, takes: [], round, before: [] });
    assert.equal(talks("receive", await save(other)).status, 1);
    assert.equal(talks("receive", await save(farewell(person, round))).status, 1);
  }
  // A take whose letter lost its film must not leave even the sound behind.
  assert.equal(talks("receive", await save(await file([{ ...takes[0], film: undefined }]))).status, 1);
  assert.deepEqual(await readdir(join(work, "box/recordings")), []);
  const path = await save(await file(takes));
  assert.equal(tool(work, "receive", path).status, 1);
  assert.equal(tool(work, "--whispers", "receive", path).status, 1);
  assert.equal(talks("receive", "--downloads", work).status, 0);
  assert.match(talks("list").stdout, /25 recordings, .*, complete/);
  const recordings = join(work, "box/recordings/001");
  assert.equal((await readdir(recordings)).length, 75);
  await rm(join(recordings, takes[0].id + ".mp4"));
  assert.match(talks("list").stdout, /1 missing[\s\S]*Complete: 0/);
  assert.equal(talks("receive", await save(await file(takes))).status, 0);
  assert.match(talks("list").stdout, /Complete: 1/);
  const labels = join(work, "box/labels");
  await mkdir(labels, { recursive: true });
  const other = "002\tother\t0\t3\n";
  for (const name of ["A", "B"]) await writeFile(join(labels, name + ".tsv"), `001\t${takes[0].id}\t0\t1\n` + other);
  assert.equal(talks("forget", "001").status, 0);
  assert.deepEqual(await readdir(join(work, "box/recordings")), []);
  for (const name of ["A", "B"]) assert.equal(await readFile(join(labels, name + ".tsv"), "utf8"), other);
  assert.match(talks("receive", await save(await file(takes))).stdout, /deleted and not taken in/);
});

// The shell's three local answers, and a microphone we can advance by exactly a second.
function macbook() {
  let ear, at, began;
  const rate = 16_000;
  const fetch = window.fetch;
  const mac = window.mac = {
    open: false, seen: false, eyes: 0, film: {}, cuts: 0,
    say(seconds, level = 24) {
      const frames = new Uint8Array(Math.round(seconds * rate) * 3);
      for (let i = 2; i < frames.length; i += 3) frames[i] = level;
      at += frames.length / 3;
      ear.enqueue(frames);
    },
  };
  window.fetch = async (url, ...rest) => {
    if (url.pathname === "/ear") return new Response(new ReadableStream({ start(controller) {
      ear = controller;
      setTimeout(() => mac.say(0.1), 0);
    } }));
    if (url.pathname === "/film") return new Response("film " + mac.cuts);
    if (url.pathname === "/eye") {
      mac.eyes++;
      const png = atob("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAGCAAAAADbboAnAAAADklEQVR42mOYCQUMpDAABvMcsWfysxMAAAAASUVORK5CYII=");
      return new Response(Uint8Array.from(png, (c) => c.charCodeAt(0)), { headers: { "Content-Type": "image/png", Face: mac.seen ? "yes" : "no" } });
    }
    return fetch(url, ...rest);
  };
  window.webkit = { messageHandlers: { voices: { async postMessage({ ask, look }) {
    if (ask === "listen") { at = 0; mac.open = look; return { rate, channels: 1, lift: 0, model: "Mac" }; }
    if (ask === "stop") mac.open = false;
    if (ask === "now") return at / rate;
    if (ask === "film") began = at;
    if (ask === "cut") {
      mac.cuts++;
      const seconds = (at - began) / rate;
      return { began: began / rate, seconds, pictures: Math.round(30 * seconds), width: 640, height: 480, faces: 1, ...mac.film };
    }
    if (ask === "share") return "share";
  } } } };
}

for (const lang of ["en", "ru"]) test(`Talk Round in ${lang} with a made-up Mac`, { timeout: 100_000 }, async (t) => {
  const work = await folder(t);
  const all = await words();
  const say = (id) => all[id][lang];
  await lay(join(work, "app"), { en: place, ru: place });
  const { chromium } = createRequire(import.meta.url)("playwright");
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  t.after(() => browser.close());
  const page = await browser.newPage({ locale: "ru-RU", viewport: lang === "ru" ? { width: 420, height: 560 } : { width: 1000, height: 760 } });
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  page.on("console", (line) => { if (line.type() === "error") errors.push(line.text()); });
  await page.route("**/*", (route) => {
    const url = new URL(route.request().url());
    if (url.origin !== "http://localhost") { errors.push(url.origin); return route.abort(); }
    return route.fulfill({ path: join(work, "app", url.pathname) });
  });
  await page.addInitScript(macbook);
  page.setDefaultTimeout(8_000);
  await page.goto("http://localhost/talk/index.html");
  const see = (text) => page.getByText(text, { exact: true }).first().waitFor();
  const button = (id) => page.getByRole("button", { name: say(id), exact: true });
  const press = (id) => button(id).click();
  const kept = () => page.evaluate(async () => (await (await import("../keep.js")).takes()).filter((one) => one.state === "ready").sort((a, b) => a.at - b.at));
  const prompt = async (text) => {
    await see(text);
    assert.equal(await page.locator("canvas").count(), 0);
    assert.equal(await page.locator(".ring").isVisible(), true);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  };
  await see(all.title.ru);
  assert.equal(await page.getByRole("button", { name: "Русский" }).getAttribute("aria-pressed"), "true");
  if (lang === "en") await page.getByRole("button", { name: "English" }).click();
  await see(say("front"));
  await press("begin");
  await see(say("paper").title);
  assert.equal(await page.getByRole("checkbox").count(), 1);
  await page.fill("input[name=name]", "Anna Example");
  await press("sign");
  await see(say("agreeMissing"));
  assert.equal(await page.evaluate(() => mac.open), false);
  await page.getByLabel(say("agree")).check();
  await press("sign");
  await see(say("noFace"));
  assert.ok(await button("ready").isDisabled());
  assert.ok(await page.locator(".mirror canvas").isVisible());
  await page.evaluate(() => { mac.seen = true; });
  await press("ready");
  const first = all.talks[0][lang];
  await prompt(first);
  assert.equal(await page.locator("footer button").count(), 0);
  await page.evaluate(() => mac.say(39));
  await page.keyboard.press("Space");
  await page.waitForFunction(() => Number(document.querySelector(".ring")?.getAttribute("aria-valuenow")) >= 97);
  assert.equal(await page.evaluate(() => mac.cuts), 0);
  await page.evaluate(() => mac.say(1));
  await page.waitForSelector('.ring[aria-valuenow="100"]');
  assert.equal(await page.evaluate(() => mac.cuts), 0);
  await page.evaluate(() => mac.say(0.5, 1));
  await prompt(all.talks[1][lang]);
  const [one] = await kept();
  assert.deepEqual([one.language, one.seconds, one.prompt, one.tone], [lang, 40.5, "day", "plain"]);
  if (lang === "ru") return assert.deepEqual(errors, []);

  await press("stop");
  await see(say("paused"));
  assert.equal(await page.evaluate(() => mac.open), false);
  await press("resume");
  await prompt(all.talks[1].en);
  await page.evaluate(() => mac.say(2));
  await page.reload();
  await press("goOn");
  await prompt(all.talks[1].en);
  for (const [film, id] of [[{ seconds: 1 }, "unfilmed"], [{ faces: 0 }, "unseen"]]) {
    await page.evaluate((film) => { mac.film = film; mac.say(50); }, film);
    await see(say(id));
    await prompt(all.talks[1].en);
    assert.equal((await kept()).length, 1);
  }
  await page.evaluate(() => { mac.film = {}; });
  for (const talk of all.talks.slice(1)) {
    await prompt(talk.en);
    await page.evaluate(() => mac.say(50.05));
  }
  await see(say("facesLead"));
  await press("goOn");
  for (const text of all.sentences.en) for (const face of all.faces) {
    await see(face.en);
    await prompt(text);
    await page.evaluate(() => mac.say(3));
    await press("next");
  }
  await see(say("doneTitle"));
  assert.deepEqual(await page.evaluate(() => [mac.open, mac.eyes]), [false, 0]);
  const takes = await kept();
  assert.equal(takes.length, 25);
  assert.ok(takes.slice(1, 9).every((take) => take.seconds === 50));
  assert.deepEqual(takes.slice(0, 9).map(({ prompt, tone }) => [prompt, tone]), all.talks.map(({ id, kind }) => [id, kind]));
  assert.deepEqual(takes.slice(9).map(({ text, face }) => [text, face]), all.sentences.en.flatMap((text) => all.faces.map(({ id }) => [text, id])));
  const give = async (id) => {
    const [file] = await Promise.all([page.waitForEvent("download"), press(id)]);
    const path = join(work, file.suggestedFilename());
    assert.match(path, /ramble-talk-.*\.zip$/);
    await file.saveAs(path);
    assert.equal(tool(work, "--talks", "receive", path).status, 0);
  };
  await give("send");
  assert.match(tool(work, "--talks", "list").stdout, /Complete: 1/);
  const [{ signed }] = JSON.parse(await readFile(join(work, "box/signed/001.json")));
  assert.equal(signed.documents[0].title, say("paper").title);
  assert.ok(signed.documents[0].text.includes(place.who));
  assert.ok(signed.documents[0].text.endsWith(say("agree")));
  await press("delete");
  await press("deleteYes");
  await see(say("noteTitle"));
  await page.reload();
  await see(say("noteTitle"));
  await give("noteSend");
  assert.deepEqual(await kept(), []);
  assert.deepEqual(await readdir(join(work, "box/recordings")), []);
  assert.deepEqual(errors, []);
});
