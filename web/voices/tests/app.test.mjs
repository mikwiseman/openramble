// The app in a real browser, with a made-up room, and the Mac's own tool that
// takes in what the app made.
//
//   node --test web/voices/tests/app.test.mjs
//
// Playwright is found through NODE_PATH.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdir, mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { extname, join } from "node:path";
import { after, before, describe, test } from "node:test";
import { fileURLToPath } from "node:url";

import { lay } from "../lay.mjs";

const { chromium, devices } = createRequire(import.meta.url)("playwright");
const at = (path) => fileURLToPath(new URL(path, import.meta.url));
const messages = JSON.parse(await readFile(at("../texts/words.json")));
const MAC = at("../mac/voices.py");
const KINDS = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".woff2": "font/woff2", ".mp3": "audio/mpeg" };
const PLACE = { ru: { who: "Проба, Улица 1", name: "Проба", contact: "a@b.example", country: "в Нигдении" }, en: { who: "Test, 1 Street", name: "Test", contact: "a@b.example", country: "in Nowhere" } };

let work, home, server, browser;

before(async () => {
  work = await mkdtemp(join(tmpdir(), "voices-"));
  await lay(join(work, "app"), PLACE);
  await lay(join(work, "app/try"));
  server = createServer(async (request, answer) => {
    const path = new URL(request.url, "http://localhost").pathname.replace(/\/$/, "/index.html");
    if (path === "/ear") return ear(answer);
    if (path === "/preview") return answer.writeHead(200, { "Content-Type": "text/html" }).end('<iframe sandbox="allow-scripts" width="1000" height="640" src="/"></iframe>');
    if (/\/sounds\/[^/]+\.mp3$/.test(path)) return answer.writeHead(200, { "Content-Type": "audio/wav" }).end(noise(path));
    const body = await readFile(join(work, "app", path)).catch(() => null);
    answer.writeHead(body ? 200 : 404, { "Content-Type": KINDS[extname(path)] ?? "text/plain", "Access-Control-Allow-Origin": "*" }).end(body ?? "");
  });
  await new Promise((done) => server.listen(0, "127.0.0.1", done));
  home = `http://localhost:${server.address().port}/`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
});
after(async () => {
  await browser?.close();
  server?.close();
  await rm(work, { recursive: true, force: true });
});

/**
 * The noises aren't in the repository, so here everybody makes a made-up one,
 * also where the real ones are: a rush that swells and falls about as fast as
 * people talk. It has another speed for each file.
 */
const noises = new Map();
function noise(path) {
  if (noises.has(path)) return noises.get(path);
  const [rate, seconds] = [16_000, 20];
  const speed = 1 + ([...path].reduce((sum, letter) => sum + letter.charCodeAt(0), 0) % 20) / 10;
  const samples = new Int16Array(rate * seconds);
  let [chance, low] = [1, 0];
  for (let at = 0; at < samples.length; at += 1) {
    chance = (chance * 48_271) % 2_147_483_647;
    low += (chance / 1_073_741_824 - 1 - low) * 0.3;
    samples[at] = low * 25_000 * (0.7 + 0.3 * Math.sin((2 * Math.PI * speed * at) / rate));
  }
  const head = Buffer.alloc(44);
  head.write("RIFF"); head.writeUInt32LE(36 + samples.byteLength, 4); head.write("WAVEfmt ", 8);
  head.writeUInt32LE(16, 16); head.writeUInt16LE(1, 20); head.writeUInt16LE(1, 22); head.writeUInt32LE(rate, 24);
  head.writeUInt32LE(rate * 2, 28); head.writeUInt16LE(2, 32); head.writeUInt16LE(16, 34);
  head.write("data", 36); head.writeUInt32LE(samples.byteLength, 40);
  noises.set(path, Buffer.concat([head, Buffer.from(samples.buffer)]));
  return noises.get(path);
}

/** What the Mac app's ear gives: three quiet microphones side by side, 24 bit, in crooked pieces. */
function ear(answer) {
  answer.writeHead(200, { "Content-Type": "application/octet-stream" });
  let at = 0;
  const every = setInterval(() => {
    const frames = Buffer.alloc(4_800 * 9);
    for (let frame = 0; frame < 4_800; frame += 1, at += 1) {
      const isWord = at % 24_000 < 18_000;
      for (let channel = 0; channel < 3; channel += 1) frames.writeIntLE(Math.round((isWord ? 80_000 : 80) * Math.sin(at / 20 + channel)), (frame * 3 + channel) * 3, 3);
    }
    answer.write(frames.subarray(0, 10_000));
    answer.write(frames.subarray(10_000));
  }, 100);
  answer.on("close", () => clearInterval(every));
}

let people = 0;
/**
 * A person in front of the app, with a Mac of their own that takes in what they
 * send. With `pages` the first story ends after so many: a whole one takes two minutes.
 * With `forgets` the browser lets the page keep nothing, as Chrome does in a page inside another in a private window.
 */
async function visit({ path = "", pages = null, forgets = false, ...traits } = {}) {
  const mac = join(work, `mac-${people += 1}`);
  await mkdir(join(mac, "Downloads"), { recursive: true });
  const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1100, height: 800 }, ...traits });
  await context.addInitScript({ path: at("./room.js") });
  await context.route("**/speech.wav", async (route) => route.fulfill({ body: await readFile(at("../../ramble/tests/inaugural.wav")), contentType: "audio/wav" }));
  if (pages) await context.route("**/game/stories-en.json", async (route) => {
    const [first, ...rest] = JSON.parse(await readFile(at("../game/stories-en.json"), "utf8"));
    await route.fulfill({ json: [{ ...first, pages: first.pages.slice(0, pages) }, ...rest] });
  });
  if (forgets) await context.addInitScript(() => {
    IDBFactory.prototype.open = () => {
      const request = new EventTarget();
      setTimeout(() => request.onerror(Object.assign(request, { error: new DOMException("The user denied permission to access the database.", "UnknownError") })));
      return request;
    };
    LockManager.prototype.request = LockManager.prototype.query = async () => { throw new DOMException("", "SecurityError"); };
  });
  const page = await context.newPage();
  page.setDefaultTimeout(15_000);
  const [troubles, asked] = [[], []];
  page.on("request", (request) => { if (new URL(request.url()).origin !== new URL(home).origin && !request.url().startsWith("blob:")) asked.push(request.url()); });
  page.on("pageerror", (error) => troubles.push(error.message));
  page.on("console", (line) => { if (line.type() === "error" && !/Failed to load resource/.test(line.text())) troubles.push(line.text()); });
  await page.goto(home + path);
  await page.waitForSelector("h1, .paper");
  const person = {
    context, page,
    press: (words) => page.getByRole("button", { name: words, exact: true }).click(),
    sees: (words) => page.getByText(words).first().waitFor(),
    room: (change) => page.evaluate((change) => Object.assign(window.room, change), change),
    /** Signs both papers. */
    async signs(name = "Anna Example") {
      for (const isFirst of [true, false]) {
        if (isFirst) await page.fill("input", name);
        const field = page.locator(".sign-here svg");
        await field.scrollIntoViewIfNeeded();
        const { x, y } = await field.boundingBox();
        await page.mouse.move(x + 50, y + 60);
        await page.mouse.down();
        for (let step = 0; step < 20; step += 1) await page.mouse.move(x + 50 + step * 8, y + 60 + 20 * Math.sin(step));
        await page.mouse.up();
        await page.locator(".signs .is-ink").click();
      }
    },
    /** Speaks for so long by the clock of the made-up sound, which a busy machine holds up at times. */
    async speaks(seconds) {
      // As everybody does, they raise their voice when it gets loud: by 2 dB for each who makes noise.
      const until = seconds + await page.evaluate(() => {
        const guests = [...document.querySelectorAll(".crowd .folk")].filter((one) => one.style.visibility === "visible").length;
        window.room.speech = 0.3 * 10 ** (guests / 10);
        return window.room.clock();
      });
      await page.waitForFunction((until) => window.room.clock() >= until, until);
      await page.evaluate(() => { window.room.speech = 0; });
    },
    /** Waits for the next page of the story, and gives what stands on it. */
    async turns() {
      await page.waitForFunction(() => document.querySelector(".cue span")?.textContent === "Read aloud" && document.querySelector(".words"));
      return page.locator(".words").textContent();
    },
    /** Reads pages aloud, each as long as it takes to say it. Nobody presses anything. */
    async reads(times = 1) {
      for (let turn = 0; turn < times; turn += 1) {
        const text = await person.turns();
        await person.speaks(text.length / 15);
        await page.waitForFunction((text) => document.querySelector(".words")?.textContent !== text || document.querySelector(".hint")?.textContent, text);
        // Whoever read it all is not asked again.
        const hint = await page.evaluate(() => document.querySelector(".words") && document.querySelector(".hint")?.textContent);
        assert.ok(!hint, `page ${turn + 1}, ${text.length} letters: "${hint}"`);
      }
    },
    async talks(seconds) {
      await person.press("Just talk");
      await person.press("Talk");
      await page.getByRole("button", { name: "Done" }).waitFor();
      await person.speaks(seconds);
    },
    /** What this device holds, once the last take is written down. */
    kept: () => page.evaluate(async () => {
      const { takes } = await import("./keep.js");
      let all;
      do all = await takes(); while (all.some((take) => take.state === "open"));
      return all;
    }),
    /** Presses `words`, and what the page saves lies in the Mac's Downloads. */
    async saves(words = "Save the file") {
      const [file] = await Promise.all([page.waitForEvent("download"), person.press(words)]);
      await file.saveAs(join(mac, "Downloads", file.suggestedFilename()));
      return file.suggestedFilename();
    },
    /** What the tool on the Mac says to all that lies in its Downloads. */
    receives(...how) {
      const { status, stdout, stderr } = spawnSync("python3", ["-B", MAC, "--folder", join(mac, "box"), "receive", "--downloads", join(mac, "Downloads"), ...how], { encoding: "utf8" });
      assert.equal(stderr, "");
      return { status, stdout };
    },
    async box() {
      const folder = join(mac, "box/recordings/001");
      const names = await readdir(folder).catch(() => []);
      return Promise.all(names.filter((name) => name.endsWith(".json")).map(async (name) => ({ ...JSON.parse(await readFile(join(folder, name))), sound: await readFile(join(folder, name.replace("json", "wav"))) })));
    },
    papers: async () => JSON.parse(await readFile(join(mac, "box/signed/001.json"))),
    async leaves() {
      await context.close();
      assert.deepEqual([troubles, asked], [[], []]);
    },
  };
  return person;
}
/** How loud a WAV of 16 bit samples is, in dB. */
function loudness(sound) {
  const samples = new Int16Array(sound.buffer.slice(sound.byteOffset + 44, sound.byteOffset + sound.length));
  return 10 * Math.log10(samples.reduce((sum, sample) => sum + (sample / 32768) ** 2, 0) / samples.length);
}

describe("the app", { concurrency: 5 }, () => {
  test("a whole story: nobody presses anything, everybody joins in, and all of it arrives on the Mac", { timeout: 280_000 }, async () => {
    const anna = await visit({ path: "#invited" });
    await anna.press("Play");
    for (const guest of ["quiet room", "radio joins in", "café as well", "neighbours start", "brass band", "the goose"]) {
      await anna.sees(guest);
      assert.equal(await anna.page.locator(".cue span").textContent(), "Say nothing for a moment");
      await anna.reads(2);
    }
    await anna.sees("The goose respects you now.");
    await anna.sees("12 of 12 pages came through. That is your best.");
    // The microphone is raw: the browser's own cleaning can't be undone later.
    assert.deepEqual((await anna.page.evaluate(() => window.room.wanted)).audio, { echoCancellation: false, noiseSuppression: false, autoGainControl: false });
    assert.equal(await anna.page.evaluate(() => window.room.tracks.every((track) => track.readyState === "ended")), true, "the microphone is closed");
    const [picture] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Save the picture")]);
    assert.match(picture.suggestedFilename(), /\.png$/);

    await anna.press("Share it");
    await anna.signs();
    assert.match(await anna.saves(), /^ramble-voice-[0-9a-f]{4}-1\.zip$/);
    await anna.sees("The file is in your downloads.");
    const { status, stdout } = anna.receives();
    assert.match(stdout, /^001, Anna Example: 12 new recordings, \d\.\d minutes\.\n$/);
    assert.equal(status, 0);
    const [paper] = await anna.papers();
    assert.deepEqual(paper.signed.documents.map(({ id }) => id), ["data", "use"]);
    assert.match(paper.signed.documents[0].text, /I give this consent to Test, 1 Street\./);
    assert.match(paper.signed.documents[1].signature, /^M\d+ \d+L/);
    const takes = (await anna.box()).sort((one, two) => one.game.page - two.game.page);
    assert.deepEqual(takes.map(({ noise }) => noise.kind), ["none", "none", "song", "song", "cafe", "cafe", "talk", "talk", "band", "band", "goose", "goose"]);
    assert.deepEqual(takes[11].noise.all.map(({ kind }) => kind), ["song", "cafe", "talk", "band", "goose"]);
    for (const { noise } of takes.slice(2)) assert.ok(noise.from === "this" && noise.volume > 0 && noise.all.every(({ file, at }) => file && at >= 0));
    for (const take of takes) {
      assert.equal(take.person, "001");
      assert.equal(take.consent, paper.signed.version);
      assert.ok(Math.abs((take.sound.length - 44) / 2 / take.rate - take.seconds) < 0.06, "every second is there");
      assert.ok(loudness(take.sound) > -40, "somebody speaks");
      assert.doesNotMatch(JSON.stringify({ ...take, sound: 0 }), /Anna/);
    }
    assert.ok(takes[2].loudness.room > takes[1].loudness.room + 8, "the radio is in the recording");
    assert.ok(takes[11].loudness.room > takes[2].loudness.room + 6, "and in the end it is much louder");
    assert.equal(new Set(takes.map((take) => take.name)).size, 12);
    await anna.leaves();
  });

  test("a page nobody reads asks, half a page is asked for once more, and then the story goes on", { timeout: 90_000 }, async () => {
    const anna = await visit();
    await anna.press("Play");
    const text = await anna.turns();
    await anna.sees("Your turn: read the words above.");
    await anna.speaks(1.5);
    await anna.sees("I heard very little.");
    assert.equal(await anna.turns(), text);
    await anna.speaks(1.5);
    await anna.sees("That one got lost");
    assert.notEqual(await anna.turns(), text);
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("Can you out-read a goose?");
    assert.equal((await anna.kept()).length, 2);
    await anna.leaves();
  });

  test("a noise that can't be heard is said at once, and it goes on by itself or without noise", { timeout: 120_000 }, async () => {
    const anna = await visit();
    await anna.room({ coupling: 0 });
    await anna.press("Play");
    await anna.reads(2);
    await anna.sees("I can’t hear the radio.");
    await anna.sees("With headphones on, only you can hear it");
    await anna.room({ coupling: 0.5 });
    await anna.reads(1);
    // In the middle of a page somebody turns the sound off.
    const text = await anna.turns();
    await anna.speaks(1);
    await anna.room({ coupling: 0 });
    await anna.sees("I can’t hear the radio.");
    await anna.press("Go on without noise");
    assert.equal(await anna.turns(), text);
    await anna.reads(1);
    await anna.reads(1);
    await anna.press("Finish");
    const takes = await anna.kept();
    assert.deepEqual(takes.sort((one, two) => one.game.page - two.game.page).map(({ noise }) => noise.kind), ["none", "none", "song", "none", "none"]);
    await anna.leaves();
  });

  test("a call takes the microphone in the middle of a page: it is read again as a whole", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.press("Play");
    await anna.reads(1);
    const text = await anna.turns();
    await anna.speaks(1);
    await anna.page.evaluate(() => window.room.tracks.at(-1).dispatchEvent(new Event("mute")));
    await anna.sees("Paused. The microphone is closed.");
    await anna.press("Continue");
    assert.equal(await anna.turns(), text);
    await anna.reads(1);
    await anna.press("Finish");
    assert.deepEqual((await anna.kept()).map(({ game }) => game.page).sort(), [1, 2]);
    await anna.leaves();
  });

  test("a page that dies in the middle of a talk loses its last second and no more", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.talks(5.5);
    const crashed = await anna.context.newCDPSession(anna.page);
    crashed.send("Page.crash").catch(() => {});
    await anna.page.waitForEvent("crash");
    const next = await anna.context.newPage();
    await next.goto(home);
    await next.getByRole("button", { name: "My voice" }).click();
    await next.getByText("Your voice, less than a minute.").waitFor();
    const [take] = await next.evaluate(async () => (await (await import("./keep.js")).takes()));
    assert.equal(take.cut, true);
    assert.ok(take.seconds >= 3.5, `${take.seconds} seconds`);
    await anna.leaves();
  });

  test("a microphone that wakes up slowly loses no first words", { timeout: 30_000 }, async () => {
    const anna = await visit();
    await anna.room({ asleep: 2_000 });
    await anna.talks(2.5);
    await anna.press("Done");
    await anna.sees("That was good to hear.");
    const [take] = await anna.kept();
    const silence = await anna.page.evaluate(async (id) => {
      const [first] = await (await import("./keep.js")).pieces(id);
      return new Int16Array(first.buffer).findIndex((sample) => sample !== 0);
    }, take.id);
    assert.ok(silence >= 0 && silence < 0.1 * take.rate, `${silence} silent samples`);
    await anna.leaves();
  });

  test("a microphone interruption can discard a first word", async () => {
    const reader = await visit();
    await reader.page.route("**/speech.wav", (route) => route.fulfill({ body: noise("test"), contentType: "audio/wav" }));
    await reader.talks(0.2);
    await reader.page.evaluate(() => window.room.tracks.at(-1).dispatchEvent(new Event("mute")));
    await reader.sees(messages.en.paused);
    assert.deepEqual(await reader.kept(), []);
    const note = await reader.page.locator("#page .say").textContent();
    await reader.leaves();
    assert.match(note, /repeat/i);
  });

  test("a write failure can leave no words and a full device can retire a recent copy", async () => {
    const reader = await visit({ path: "#invited" });
    await reader.page.route("**/speech.wav", (route) => route.fulfill({ body: noise("test"), contentType: "audio/wav" }));
    await reader.page.evaluate(async () => {
      const keep = await import("./keep.js");
      const time = new Date().toISOString();
      await keep.savePiece("old", 0, new Uint8Array(100));
      await keep.saveTake({ id: "old", state: "sent", time, sent: time, seconds: 1 });
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (item, ...rest) {
        if (this.name === "takes" && item.state === "open") throw new DOMException("", window.room.fault);
        return put.call(this, item, ...rest);
      };
    });
    const fail = async (fault) => {
      await reader.room({ fault });
      await reader.press(messages.en.talkStart);
      await reader.page.getByRole("button", { name: messages.en.tryAgain }).waitFor();
      return reader.page.locator("#page h1").textContent();
    };
    await reader.press(messages.en.talk);
    const error = await fail("UnknownError");
    assert.deepEqual((await reader.kept()).map(({ state }) => state), ["sent"]);
    await reader.press(messages.en.tryAgain);
    assert.equal(await fail("QuotaExceededError"), messages.en.full);
    await reader.page.waitForFunction(async () => (await (await import("./keep.js")).takes())[0].state === "gone");
    assert.deepEqual(await reader.page.evaluate(async () => (await import("./keep.js")).pieces("old")), []);
    await reader.leaves();
    assert.match(messages.en.spare, /space/);
    assert.doesNotMatch(error, /is saved/);
  });

  // Saving the archive does not send it to the person who invited you.
  for (const [locale, reminder, partial] of [
    ["en", /remember to send/, /rest are only/],
    ["ru", /не забудьте его отправить/, /Остальные только/],
  ]) {
    test(`a local download is not a delivery receipt in ${locale}`, async () => {
      const words = messages[locale];
      const reader = await visit({ path: "#invited", locale });
      const add = () => reader.page.evaluate(async () => {
        const keep = await import("./keep.js");
        const id = crypto.randomUUID();
        await keep.savePiece(id, 0, new Int16Array(8000));
        await keep.saveTake({ id, state: "ready", kind: "talk", rate: 8000, seconds: 1, time: new Date().toISOString() });
      });
      await add();
      await reader.page.reload();
      await reader.press(words.mine);
      await reader.press(words.send);
      await reader.signs();
      await reader.saves(words.saveFile);
      await reader.press(words.done);
      const note = async () => {
        await reader.page.locator(".counts .say").waitFor();
        return reader.page.locator(".counts .say").textContent();
      };
      const first = await note();
      await add();
      await reader.page.reload();
      await reader.press(words.mine);
      const next = await note();
      await reader.leaves();
      assert.match(first, reminder);
      assert.match(next, partial);
    });
  }

  test("a file that got lost is noticed on the Mac and sent again", { timeout: 60_000 }, async () => {
    const anna = await visit({ path: "#invited" });
    await anna.press("Play");
    // The app needs nobody once its page is open.
    await anna.context.setOffline(true);
    await anna.reads(1);
    await anna.press("Finish");
    await anna.press("My voice");
    await anna.sees("All of it is only on this device.");
    await anna.press("Send");
    await anna.signs();
    const [lost] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Save the file")]);
    await lost.delete();
    await anna.press("Done");
    await anna.press("Back");
    await anna.talks(2.5);
    await anna.press("Done");
    await anna.press("Done");
    await anna.press("My voice");
    await anna.press("Send");
    await anna.saves();
    let { status, stdout } = anna.receives();
    assert.match(stdout, /1 new recordings[^]*1 recordings never arrived whole\./);
    assert.equal(status, 1);
    await anna.press("Done");
    await anna.press(messages.en.sendAgain);
    await anna.saves();
    ({ status, stdout } = anna.receives());
    assert.match(stdout, /^001, Anna Example: 1 new recordings/);
    assert.equal(status, 0);
    assert.equal((await anna.box()).length, 2);
    await anna.leaves();
  });

  test("what was sent keeps its sound for a month, and then only its name", { timeout: 60_000 }, async () => {
    const anna = await visit({ path: "#invited" });
    await anna.talks(2.5);
    await anna.press("Done");
    await anna.press("Done");
    await anna.press("My voice");
    await anna.press("Send");
    await anna.signs();
    await anna.saves();
    const sound = () => anna.page.evaluate(async () => { const keep = await import("./keep.js"); const [take] = await keep.takes(); return [take.state, (await keep.pieces(take.id)).length > 0]; });
    assert.deepEqual(await sound(), ["sent", true]);
    await anna.page.evaluate(async () => { const keep = await import("./keep.js"); const [take] = await keep.takes(); await keep.saveTake({ ...take, sent: new Date(Date.now() - 31 * 86_400_000).toISOString() }); });
    await anna.page.reload();
    await anna.press("My voice");
    await anna.sees("Your voice, less than a minute.");
    assert.deepEqual(await sound(), ["gone", false]);
    assert.equal(await anna.page.getByText(messages.en.sendAgain).count(), 0);
    await anna.leaves();
  });

  test("a call takes the microphone in a talk: what was said is kept, and the talk goes on", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.talks(2.5);
    const topic = await anna.page.locator(".words").textContent();
    await anna.page.evaluate(() => window.room.tracks.at(-1).dispatchEvent(new Event("mute")));
    await anna.sees("Paused. The microphone is closed.");
    await anna.kept();
    await anna.press("Continue");
    assert.equal(await anna.page.locator(".words").textContent(), topic);
    await anna.press("Talk");
    await anna.page.getByRole("button", { name: "Done" }).waitFor();
    await anna.speaks(2.5);
    await anna.press("Done");
    await anna.sees("That was good to hear.");
    const takes = await anna.kept();
    assert.deepEqual(takes.map(({ part, cut }) => [part ?? 0, Boolean(cut)]).sort(), [[0, true], [1, false]]);
    await anna.leaves();
  });

  test("a full device says so, keeps what it has, and goes on when there is room", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.page.evaluate(() => {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (...all) {
        if (window.room.full && this.name === "pieces") throw new DOMException("", "QuotaExceededError");
        return put.apply(this, all);
      };
    });
    await anna.press("Play");
    await anna.reads(1);
    const text = await anna.turns();
    await anna.page.evaluate(async () => { const { takes } = await import("./keep.js"); while (!(await takes()).some((take) => take.state === "ready")); });
    await anna.room({ full: true });
    await anna.sees("This device is out of space.");
    assert.equal((await anna.kept()).length, 1);
    await anna.room({ full: false });
    await anna.press("Try again");
    assert.equal(await anna.turns(), text);
    await anna.reads(1);
    await anna.press("Finish");
    assert.equal((await anna.kept()).length, 2);
    await anna.leaves();
  });

  test("a closed microphone says what to do", { timeout: 30_000 }, async () => {
    const anna = await visit();
    await anna.room({ refuses: "NotAllowedError" });
    await anna.press("Play");
    await anna.sees("The browser blocks the microphone.");
    await anna.room({ refuses: null });
    await anna.press("Try again");
    await anna.turns();
    await anna.leaves();
  });

  test("a person takes everything back", { timeout: 60_000 }, async () => {
    const anna = await visit({ path: "#invited" });
    await anna.talks(2.5);
    await anna.press("Done");
    await anna.press("Done");
    await anna.press("My voice");
    await anna.press("Send");
    await anna.signs();
    await anna.saves();
    anna.receives();
    assert.equal((await anna.box()).length, 1);
    await anna.press("Done");
    await anna.press("What I signed");
    const [copy] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Keep a copy")]);
    const kept = await readFile(await copy.path(), "utf8");
    assert.match(kept, /Anna Example/);
    assert.match(kept, /Permission to teach with my recordings/);
    await anna.press("Back");
    await anna.press("Delete all my recordings");
    await anna.press("Delete everything");
    await anna.sees("Everything here is deleted.");
    assert.deepEqual(await anna.kept(), []);
    // Nobody forgets the note because the page was closed.
    await anna.page.reload();
    assert.match(await anna.saves(), /-delete\.zip$/);
    await anna.sees("Your recordings are deleted.");
    assert.match(anna.receives().stdout, /^001, Anna Example, took the consent back: 1 recordings were deleted here\./);
    assert.deepEqual(await anna.box(), []);
    assert.ok((await anna.papers())[0].withdrawn);
    await anna.page.reload();
    await anna.sees("Can you out-read a goose?");
    await anna.leaves();
  });

  test("an iPhone opens its own sheet, and closing it loses nothing", { timeout: 60_000 }, async () => {
    const anna = await visit({ path: "#invited", ...devices["iPhone 15"], locale: "en-GB" });
    await anna.page.evaluate(() => {
      Object.defineProperty(navigator, "userAgentData", { value: undefined });
      navigator.canShare = ({ files }) => files.length === 1;
      navigator.share = async ({ files: [file], ...more }) => {
        if (!navigator.userActivation.isActive) throw new DOMException("", "NotAllowedError");
        if (window.room.closes) throw new DOMException("", "AbortError");
        window.room.shared = [file.name, file.type, Object.keys(more).length];
      };
    });
    await anna.talks(2.5);
    await anna.press("Done");
    await anna.press("Done");
    await anna.press("My voice");
    await anna.press("Send");
    await anna.signs();
    await anna.sees("Send it to the person who invited you, any way you like.");
    await anna.room({ closes: true });
    await anna.press("Send");
    assert.deepEqual((await anna.kept()).map((take) => take.state), ["ready"]);
    await anna.room({ closes: false });
    await anna.press("Send");
    await anna.sees(messages.en.spare.replace("{n}", "30"));
    const [name, type, more] = await anna.page.evaluate(() => window.room.shared);
    assert.match(name, /\.zip$/);
    assert.deepEqual([type, more], ["application/zip", 0]);
    assert.deepEqual((await anna.kept()).map((take) => take.state), ["sent"]);
    await anna.leaves();
  });

  test("in the Mac app three microphones are kept side by side, and the Mac's own menu opens", { timeout: 60_000 }, async () => {
    const anna = await visit({ path: "#invited" });
    await anna.context.addInitScript(() => {
      window.asked = [];
      window.webkit = { messageHandlers: { voices: { async postMessage(what) {
        window.asked.push(what);
        if (what.ask === "listen" && window.isBlocked) throw new Error("NotAllowedError");
        return { listen: { rate: 48_000, channels: 3, lift: 28, model: "Mac16,8" }, share: "share" }[what.ask] ?? null;
      } } } };
    });
    await anna.page.reload();
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.page.getByRole("button", { name: "Done" }).waitFor();
    await anna.page.waitForTimeout(3_000);
    await anna.press("Done");
    await anna.press("Done");
    await anna.press("My voice");
    await anna.press("Send");
    await anna.signs();
    await anna.sees("any way you like");
    await anna.saves("Send");
    await anna.sees("Thank you, this helps a lot.");
    const asked = await anna.page.evaluate(() => window.asked);
    assert.deepEqual(asked.map(({ ask }) => ask), ["listen", "stop", "share"]);
    assert.match(asked[2].name, /^ramble-voice-.*\.zip$/);
    assert.equal(anna.receives().status, 0);
    const [take] = await anna.box();
    assert.deepEqual([take.app, take.model, take.channels, take.bits, take.sound.readUInt16LE(22), take.sound.readUInt16LE(34)], ["mac", "Mac16,8", 3, 24, 3, 24]);
    assert.ok(Math.abs(take.loudness.voice - (20 * Math.log10(80_000 / 8_388_608) - 3 + 28)) < 1, `${take.loudness.voice} dB`);
    // Each microphone stays in its own place, one step after the other.
    const [one, two] = [0, 1].map((channel) => take.sound.readIntLE(44 + (9_600 * 3 + channel) * 3, 3));
    assert.ok(one !== two);
    assert.ok(Math.abs((take.sound.length - 44) / 9 / take.rate - take.seconds) < 0.06, "every second is there");
    await anna.press("Done");
    await anna.press("Back");
    await anna.page.evaluate(() => { window.isBlocked = true; });
    await anna.press("Play");
    await anna.sees("Your Mac blocks the microphone.");
    await anna.leaves();
  });

  test("a guest shares with one tick, without a name, the Mac marks it, and it can be taken back", { timeout: 90_000 }, async () => {
    const guest = await visit({ pages: 2 });
    await guest.press("Play");
    await guest.reads(2);
    await guest.sees("2 of 2 pages came through.");
    // What somebody tells is theirs: only the pages of the story are offered.
    await guest.press("And then? You tell the rest.");
    await guest.press("Talk");
    await guest.page.getByRole("button", { name: "Done" }).waitFor();
    await guest.speaks(2.5);
    await guest.press("Done");
    await guest.press("Done");
    await guest.press("Share it");
    const yes = guest.page.getByRole("button", { name: "I agree and share" });
    assert.ok(await yes.isDisabled(), "nobody agrees by accident");
    await guest.page.getByRole("checkbox").check();
    await guest.page.locator(".signs .is-ink:enabled").waitFor();
    const file = await guest.saves("I agree and share");
    await guest.sees(`Attach ${file} to a letter to a@b.example.`);
    assert.match(await guest.page.getByRole("link", { name: "Open a letter" }).getAttribute("href"), /^mailto:a@b\.example\?subject=/);
    assert.match(guest.receives().stdout, /^001, a guest: 2 new recordings/);
    const [take] = await guest.box();
    assert.ok(take.guest);
    const [paper] = await guest.papers();
    assert.match(paper.signed.text, /Sentences from the game: 2\./);
    assert.match(paper.signed.text, /I'm 18 or older/);
    assert.ok(!/[{}]/.test(paper.signed.text) && !JSON.stringify(paper).includes("Anna"));
    await guest.press("Done");
    await guest.sees("2 of 2 pages came through.");
    assert.equal(await guest.page.getByText("Share it").count(), 0, "nobody is asked twice");
    await guest.press("Done");
    await guest.press("My voice");
    await guest.press("Take it back");
    await guest.press("Delete everything");
    assert.match(await guest.saves(), /-delete\.zip$/);
    assert.match(guest.receives().stdout, /took the consent back: 2 recordings were deleted here\./);
    await guest.leaves();
  });

  test("a guest who shared nothing deletes everything at once", { timeout: 60_000 }, async () => {
    const guest = await visit();
    await guest.talks(2.5);
    await guest.press("Done");
    await guest.press("Done");
    await guest.press("My voice");
    assert.equal(await guest.page.getByRole("button", { name: "Send" }).count(), 0, "only who was invited sends everything");
    await guest.press("Delete all my recordings");
    await guest.press("Delete everything");
    await guest.sees("Can you out-read a goose?");
    assert.deepEqual(await guest.kept(), []);
    await guest.leaves();
  });

  test("a window that may keep nothing plays all the same, says so, and shares nothing", { timeout: 60_000 }, async () => {
    const guest = await visit({ pages: 2, forgets: true });
    await guest.sees("Nothing is kept here.");
    await guest.press("Play");
    await guest.reads(2);
    await guest.sees("2 of 2 pages came through.");
    assert.equal(await guest.page.getByRole("button", { name: "Share it" }).count(), 0, "nobody could take it back");
    assert.deepEqual((await guest.kept()).map((take) => take.state), ["ready", "ready"]);
    await guest.press("Done");
    await guest.press("My voice");
    await guest.sees("Nothing is kept here.");
    await guest.press("Delete all my recordings");
    await guest.press("Delete everything");
    await guest.page.waitForFunction(async () => (await (await import("./keep.js")).takes()).length === 0);
    await guest.leaves();

    const anna = await visit({ path: "#invited", forgets: true });
    await anna.sees("Open the link in an ordinary window.");
    await anna.leaves();
  });

  test("a preview that may do nothing at all shows the first page", { timeout: 30_000 }, async () => {
    const context = await browser.newContext({ locale: "en-GB" });
    const page = await context.newPage();
    await page.goto(`${home}preview`);
    page.setDefaultTimeout(15_000);
    await page.frameLocator("iframe").getByRole("button", { name: "Play", exact: true }).waitFor();
    await context.close();
  });

  test("a try shows what the consent still misses, and the Mac doesn't take it for real", { timeout: 60_000 }, async () => {
    const nina = await visit({ path: "try/#invited" });
    await nina.talks(2.5);
    await nina.press("Done");
    await nina.press("Done");
    await nina.press("My voice");
    await nina.press("Send");
    await nina.sees("Before you send it, please sign.");
    const { blank } = JSON.parse(await readFile(new URL("../texts/consent.json", import.meta.url), "utf8")).en;
    assert.deepEqual(new Set(await nina.page.locator(".is-blank").allTextContents()), new Set(Object.values(blank)));
    await nina.signs("Nina");
    await nina.saves();
    assert.match(nina.receives().stdout, /its documents have blanks/);
    assert.match(nina.receives("--try").stdout, /^001, Nina: 1 new recordings/);
    await nina.leaves();
  });
});
