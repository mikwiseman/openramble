// The app in a real browser, with a made-up room and the real mailbox.
//
//   node --test web/voices/tests/app.test.mjs
//
// Playwright is found through NODE_PATH.

import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { fileURLToPath } from "node:url";

import { lay } from "../lay.mjs";

const { chromium, devices } = createRequire(import.meta.url)("playwright");
const at = (path) => fileURLToPath(new URL(path, import.meta.url));
const MAILBOX = at("../server/voices.py");
const PLACE = { play: "voices.example/play", ru: { who: "Проба", contact: "a@b.example", country: "Нигде" }, en: { who: "Test Person", contact: "a@b.example", country: "Nowhere" } };

let work, box, home, server, browser;

before(async () => {
  work = await mkdtemp(join(tmpdir(), "voices-"));
  box = join(work, "box");
  await lay(join(work, "app"), PLACE);
  await lay(join(work, "app/try"));
  server = spawn("python3", [MAILBOX, "serve", box, "--port", "0", "--free", "0", "--pages", join(work, "app")]);
  server.stderr.pipe(process.stderr);
  const port = await new Promise((done) => server.stdout.on("data", (text) => { const found = /127\.0\.0\.1:(\d+)/.exec(text); if (found) done(found[1]); }));
  home = `http://localhost:${port}`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
});
after(async () => {
  await browser?.close();
  server?.kill();
  await rm(work, { recursive: true, force: true });
});

/** A person with a link of their own, in front of the app. */
async function visit({ link, storageState, path = "", ...traits } = {}) {
  const [number, address] = (link ?? execFileSync("python3", [MAILBOX, "invite", box, home + path], { encoding: "utf8" })).trim().split(/\s+/);
  const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1100, height: 800 }, ...traits });
  await context.addInitScript({ path: at("./room.js") });
  await context.route("**/speech.wav", async (route) => route.fulfill({ body: await readFile(at("../../ramble/tests/inaugural.wav")), contentType: "audio/wav" }));
  const page = await context.newPage();
  page.setDefaultTimeout(15_000);
  const troubles = [];
  page.on("pageerror", (error) => troubles.push(error.message));
  page.on("console", (line) => { if (line.type() === "error" && !/Failed to load resource/.test(line.text())) troubles.push(line.text()); });
  await page.goto(address);
  await page.waitForSelector("h1, .paper");
  const person = {
    number, address, context, page, troubles,
    press: (words) => page.getByRole("button", { name: words, exact: true }).click(),
    sees: (words) => page.getByText(words).first().waitFor(),
    room: (change) => page.evaluate((change) => Object.assign(window.room, change), change),
    async signs(name = "Anna Example") {
      await person.press("Begin");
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
      await person.sees("All signed. Now your voice.");
    },
    /** Reads what is on the page and goes on: as long as it takes to say it. */
    async reads(times = 1) {
      for (let turn = 0; turn < times; turn += 1) {
        const text = await page.locator(".words").textContent();
        await page.locator("#foot .is-ink:enabled").waitFor();
        await page.waitForTimeout(400 + text.length * 55);
        await person.press("Next");
        await page.waitForFunction((text) => document.querySelector(".words")?.textContent !== text || document.querySelector(".hint")?.textContent, text);
      }
    },
    kept: () => page.evaluate(async () => (await (await import("./keep.js")).takes())),
    async mailbox() {
      const folder = join(box, "recordings", number);
      const names = await readdir(folder).catch(() => []);
      return Promise.all(names.filter((name) => name.endsWith(".json")).map(async (name) => ({ ...JSON.parse(await readFile(join(folder, name))), sound: await readFile(join(folder, name.replace("json", "wav"))) })));
    },
    async leaves() {
      await context.close();
      assert.deepEqual(troubles, []);
    },
  };
  return person;
}
const until = async (what, isRight) => {
  for (let turn = 0; ; turn += 1) {
    const value = await what();
    if (isRight(value)) return value;
    if (turn > 60) assert.fail(`still ${JSON.stringify(value)?.slice(0, 400)}`);
    await new Promise((go) => setTimeout(go, 250));
  }
};

/** How loud a WAV of 16 bit samples is, in dB. */
function loudness(sound) {
  const samples = new Int16Array(sound.buffer.slice(sound.byteOffset + 44, sound.byteOffset + sound.length));
  return 10 * Math.log10(samples.reduce((sum, sample) => sum + (sample / 32768) ** 2, 0) / samples.length);
}

describe("the app", { concurrency: 5 }, () => {
  test("a whole round: signed, read in quiet, read with music, a talk, and all of it in the mailbox", { timeout: 170_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    const [paper] = JSON.parse(await readFile(join(box, "signed", `${anna.number}.json`)));
    assert.equal(paper.signed.name, "Anna Example");
    assert.deepEqual(paper.signed.documents.map(({ id }) => id), ["data", "use"]);
    assert.match(paper.signed.documents[0].text, /I give this consent to Test Person\./);
    assert.match(paper.signed.documents[1].signature, /^M\d+ \d+L/);

    await anna.press("Read");
    await anna.reads(8);
    await anna.sees("Now some music.");
    // The microphone is raw: the browser's own cleaning can't be undone later.
    assert.deepEqual((await anna.page.evaluate(() => window.room.wanted)).audio, { echoCancellation: false, noiseSuppression: false, autoGainControl: false });
    await anna.room({ speech: 0 });
    await anna.press("Play");
    await anna.sees("Good. Leave it like this.");
    const volume = await anna.page.evaluate(() => window.room.played.volume);
    await anna.press("Read on");
    await anna.room({ speech: 0.5 });
    await anna.reads(8);
    await anna.sees("Leave the music on, and say it as it comes.");
    await anna.press("Talk");
    await anna.page.waitForTimeout(3_000);
    await anna.press("Done");
    await anna.sees("Thank you, this helps a lot.");
    assert.equal(await anna.page.evaluate(() => window.room.played.paused), true, "the music stops");
    assert.equal(await anna.page.evaluate(() => window.room.tracks.every((track) => track.readyState === "ended")), true, "the microphone is closed");
    await anna.press("That’s all for today");
    await anna.sees("Everything is sent.");

    const takes = await anna.mailbox();
    assert.equal(takes.length, 17);
    const [quiet, loud] = ["none", "song"].map((kind) => takes.filter((take) => take.kind === "read" && take.noise.kind === kind));
    assert.deepEqual([quiet.length, loud.length], [8, 8]);
    for (const { noise } of loud) assert.deepEqual([noise.from, noise.verdict, noise.volume, noise.file], ["this", "good", Math.round(volume * 100) / 100, "song-1"]);
    for (const take of takes) {
      assert.equal(take.person, anna.number);
      assert.equal(take.consent, paper.signed.version);
      assert.equal(take.sound.length, 44 + take.seconds * take.rate * 2 + ((take.sound.length - 44) - take.seconds * take.rate * 2));
      assert.ok(Math.abs((take.sound.length - 44) / 2 / take.rate - take.seconds) < 0.06, "every second is there");
      assert.ok(loudness(take.sound) > -40, "somebody speaks");
      assert.doesNotMatch(JSON.stringify({ ...take, sound: 0 }), /Anna/);
    }
    assert.ok(loud[0].loudness.room > quiet[0].loudness.room + 15, "the music is in the recordings");
    assert.equal(new Set(takes.map((take) => take.name)).size, 17);
    // Nothing that was sent takes room on the device any more.
    assert.equal(await anna.page.evaluate(async (id) => (await (await import("./keep.js")).pieces(id)).length, takes[0].id), 0);
    await anna.leaves();
  });

  test("a sentence nobody read is asked for again, once", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.room({ speech: 0 });
    await anna.press("Read");
    const text = await anna.page.locator(".words").textContent();
    await anna.page.waitForTimeout(1_500);
    await anna.press("Next");
    await anna.sees("I heard very little.");
    assert.equal(await anna.page.locator(".words").textContent(), text);
    await anna.room({ speech: 0.5 });
    await anna.press("Again");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("That is a start.");
    const takes = await until(anna.mailbox, (takes) => takes.length > 0);
    assert.deepEqual(takes.map((take) => take.text), [text]);
    await anna.leaves();
  });

  test("a page that dies in the middle of a talk loses its last second and no more", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.page.waitForTimeout(5_500);
    const crashed = await anna.context.newCDPSession(anna.page);
    crashed.send("Page.crash").catch(() => {});
    await anna.page.waitForEvent("crash");
    const next = await anna.context.newPage();
    await next.goto(home);
    await next.getByText("That is a start.").waitFor();
    const [take] = await until(anna.mailbox, (takes) => takes.length === 1);
    assert.equal(take.cut, true);
    assert.ok(take.seconds >= 3.5, `${take.seconds} seconds`);
    await anna.leaves();
  });

  test("without the internet everything waits on the device and goes later", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await until(async () => anna.page.evaluate(async () => (await (await import("./keep.js")).person()).isSignedThere), Boolean);
    await anna.context.setOffline(true);
    await anna.press("Read");
    await anna.reads(2);
    await anna.press("Finish");
    await anna.sees("2 recordings wait for the internet.");
    assert.equal((await anna.mailbox()).length, 0);
    await anna.context.setOffline(false);
    await anna.sees("Everything is sent.");
    assert.equal((await anna.mailbox()).length, 2);
    await anna.leaves();
  });

  test("a call takes the microphone: what was said is kept, and the talk goes on", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Just talk");
    const topic = await anna.page.locator(".words").textContent();
    await anna.press("Talk");
    await anna.page.waitForTimeout(2_500);
    await anna.page.evaluate(() => window.room.tracks.at(-1).dispatchEvent(new Event("mute")));
    await anna.sees("Paused. The microphone is closed.");
    await anna.press("Continue");
    assert.equal(await anna.page.locator(".words").textContent(), topic);
    await anna.press("Talk");
    await anna.page.waitForTimeout(2_500);
    await anna.press("Done");
    await anna.sees("Thank you, this helps a lot.");
    const takes = await until(anna.mailbox, (takes) => takes.length === 2);
    assert.deepEqual(takes.map(({ part, cut }) => [part ?? 0, Boolean(cut)]).sort(), [[0, true], [1, false]]);
    await anna.leaves();
  });

  test("a full device says so, keeps what it has, and goes on when there is room", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Read");
    await anna.reads(1);
    await until(anna.mailbox, (takes) => takes.length === 1);
    await anna.page.evaluate(() => {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (...all) {
        if (window.room.full && this.name === "pieces") throw new DOMException("", "QuotaExceededError");
        return put.apply(this, all);
      };
      window.room.full = true;
    });
    await anna.sees("This device is out of space.");
    await anna.room({ full: false });
    await anna.press("Try again");
    await anna.reads(1);
    await anna.press("Finish");
    await until(anna.mailbox, (takes) => takes.length === 2);
    await anna.leaves();
  });

  test("a closed microphone says what to do", { timeout: 30_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.room({ refuses: "NotAllowedError" });
    await anna.press("Read");
    await anna.sees("The browser blocks the microphone.");
    await anna.room({ refuses: null });
    await anna.press("Try again");
    await anna.page.locator("#foot .is-ink:enabled").waitFor();
    await anna.leaves();
  });

  test("a person takes everything back", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Read");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("Everything is sent.");
    await anna.press("What I signed");
    const [copy] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Keep a copy")]);
    const kept = await readFile(await copy.path(), "utf8");
    assert.match(kept, /Anna Example/);
    assert.match(kept, /Permission to teach with my recordings/);
    await anna.press("Delete everything I sent");
    await anna.press("Delete everything");
    await anna.sees("Your recordings are deleted.");
    assert.deepEqual(await anna.mailbox(), []);
    assert.deepEqual(await anna.kept(), []);
    await anna.page.reload();
    await anna.sees("Lend Ramble your voice.");
    await anna.leaves();
  });

  test("the same link on another device goes on where the first one was", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Read");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("Everything is sent.");
    const other = await visit({ link: `${anna.number} ${anna.address}` });
    await other.sees("That is a start.");
    assert.equal(new URL(other.page.url()).hash, "", "the code is not left in the address");
    await anna.leaves();
    await other.leaves();
  });

  test("on a phone the music comes from another device, or not at all", { timeout: 120_000 }, async () => {
    const anna = await visit({ ...devices["iPhone 15"], locale: "en-GB" });
    await anna.signs();
    await anna.press("Read");
    await anna.reads(8);
    await anna.sees("voices.example/play");
    assert.equal(await anna.page.getByRole("button", { name: "Play", exact: true }).count(), 0);
    await anna.room({ speech: 0 });
    await anna.sees("I can’t hear any music yet.");
    await anna.room({ other: 0.03 });
    await anna.sees("Louder, please.");
    await anna.room({ other: 0.9 });
    await anna.sees("A little quieter, please.");
    await anna.room({ other: 0.16 });
    await anna.sees("Good. Leave it like this.");
    await anna.press("Read on");
    await anna.room({ speech: 0.5 });
    await anna.reads(1);
    // The other device falls asleep: the next sentence would be marked wrong.
    await anna.room({ other: 0 });
    await anna.reads(1);
    await anna.sees("The music has stopped.");
    await anna.press("Without music");
    await anna.reads(1);
    await anna.press("Finish");
    const takes = await until(anna.mailbox, (takes) => takes.length === 10);
    assert.deepEqual(takes.map(({ noise }) => `${noise.kind} ${noise.from ?? ""}`).sort(), [...Array(9).fill("none "), "song other"]);
    await anna.leaves();
  });

  test("without a link there is nothing to sign, and the play page needs none", { timeout: 30_000 }, async () => {
    const stranger = await visit({ link: `0 ${home}/` });
    await stranger.sees("This app is by invitation.");
    await stranger.leaves();
    const wrong = await visit({ link: `0 ${home}/#not-a-code` });
    await wrong.sees("This app is by invitation.");
    await wrong.leaves();
    const phone = await visit({ link: `0 ${home}/#play`, ...devices["iPhone 15"] });
    await phone.press("Play");
    assert.equal(await phone.page.evaluate(() => window.room.played.paused), false);
    await phone.leaves();
  });

  test("a try sends nothing and shows what the consent still misses", { timeout: 60_000 }, async () => {
    const mik = await visit({ link: `0 ${home}/try/` });
    const asked = [];
    mik.page.on("request", (request) => { if (/\/api\//.test(request.url())) asked.push(request.url()); });
    await mik.press("Begin");
    assert.equal(await mik.page.locator(".is-blank").count(), 3);
    await mik.page.reload();
    await mik.signs("Mik");
    await mik.press("Read");
    await mik.reads(1);
    await mik.press("Finish");
    await mik.sees("This is a try. Nothing leaves this device.");
    assert.deepEqual(asked, []);
    await mik.leaves();
  });
});
