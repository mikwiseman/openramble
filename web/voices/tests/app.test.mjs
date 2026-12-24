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
const MAC = at("../mac/voices.py");
const KINDS = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".woff2": "font/woff2", ".mp3": "audio/mpeg" };
const PLACE = { play: "voices.example/play", ru: { who: "Проба", contact: "a@b.example", country: "Нигде" }, en: { who: "Test Person", contact: "a@b.example", country: "Nowhere" } };

let work, home, server, browser;

before(async () => {
  work = await mkdtemp(join(tmpdir(), "voices-"));
  await lay(join(work, "app"), PLACE);
  await lay(join(work, "app/try"));
  server = createServer(async (request, answer) => {
    const path = new URL(request.url, "http://localhost").pathname.replace(/\/$/, "/index.html");
    if (path === "/ear") return ear(answer);
    const body = await readFile(join(work, "app", path)).catch(() => null);
    answer.writeHead(body ? 200 : 404, { "Content-Type": KINDS[extname(path)] ?? "text/plain" }).end(body ?? "");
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

/** Puts the offer on the page as a game would, with the takes that are there. Runs in the browser. */
async function offerHere(person) {
  const [{ offer }, keep] = await Promise.all([import("./offer.js"), import("./keep.js")]);
  const [texts, place] = await Promise.all(["texts/offer.json", "place.json"].map(async (path) => (await fetch(path)).json()));
  offer({
    texts, place, person, language: document.documentElement.lang, number: 1, before: [], takes: await keep.takes(), soundOf: keep.pieces,
    shared: (takes) => Promise.all(takes.map((take) => keep.saveTake({ ...take, state: "sent" }))),
    kept: () => { window.kept = true; },
    show(look, { inside, acts = [] }) {
      document.body.className = `window ${look}`;
      document.getElementById("page").replaceChildren(...inside);
      document.getElementById("foot").replaceChildren(...acts);
      document.getElementById("corner").replaceChildren();
    },
  });
}

let people = 0;
/** A person in front of the app, with a Mac of their own that takes in what they send. */
async function visit({ path = "", ...traits } = {}) {
  const mac = join(work, `mac-${people += 1}`);
  await mkdir(join(mac, "Downloads"), { recursive: true });
  const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1100, height: 800 }, ...traits });
  await context.addInitScript({ path: at("./room.js") });
  await context.route("**/speech.wav", async (route) => route.fulfill({ body: await readFile(at("../../ramble/tests/inaugural.wav")), contentType: "audio/wav" }));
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
    /** Speaks for so long by the clock of the made-up sound, which a busy machine holds up at times. */
    speaks: async (seconds) => {
      const until = seconds + await page.evaluate(() => window.room.clock());
      await page.waitForFunction((until) => window.room.clock() >= until, until);
    },
    /** Reads what is on the page and goes on: as long as it takes to say it. */
    async reads(times = 1) {
      for (let turn = 0; turn < times; turn += 1) {
        const text = await page.locator(".words").textContent();
        await page.locator("#foot .is-ink:enabled").waitFor();
        await person.speaks(0.4 + text.length * 0.055);
        await person.press("Next");
        await page.waitForFunction((text) => document.querySelector(".words")?.textContent !== text || document.querySelector(".hint")?.textContent, text);
        // Whoever read it all is not asked again.
        const hint = await page.evaluate(() => document.querySelector(".words") && document.querySelector(".hint")?.textContent);
        assert.ok(!hint, `sentence ${turn + 1}, ${text.length} letters: "${hint}"`);
      }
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
  test("a whole round: signed, read in quiet, read with music, a talk, and all of it on the Mac", { timeout: 170_000 }, async () => {
    const anna = await visit();
    await anna.signs();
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
    await anna.speaks(3);
    await anna.press("Done");
    await anna.sees("Thank you, this helps a lot.");
    assert.equal(await anna.page.evaluate(() => window.room.played.paused), true, "the music stops");
    assert.equal(await anna.page.evaluate(() => window.room.tracks.every((track) => track.readyState === "ended")), true, "the microphone is closed");
    await anna.press("Send");
    assert.match(await anna.saves(), /^ramble-voice-[0-9a-f]{4}-1\.zip$/);
    await anna.sees("The file is in your downloads.");
    await anna.press("Done");
    await anna.sees("Everything is sent.");

    const { status, stdout } = anna.receives();
    assert.match(stdout, /^001, Anna Example: 17 new recordings, \d\.\d minutes\.\n$/);
    assert.equal(status, 0);
    const [paper] = await anna.papers();
    assert.deepEqual(paper.signed.documents.map(({ id }) => id), ["data", "use"]);
    assert.match(paper.signed.documents[0].text, /I give this consent to Test Person\./);
    assert.match(paper.signed.documents[1].signature, /^M\d+ \d+L/);
    const takes = await anna.box();
    assert.equal(takes.length, 17);
    const [quiet, loud] = ["none", "song"].map((kind) => takes.filter((take) => take.kind === "read" && take.noise.kind === kind));
    assert.deepEqual([quiet.length, loud.length], [8, 8]);
    for (const { noise } of loud) assert.deepEqual([noise.from, noise.verdict, noise.volume, noise.file], ["this", "good", Math.round(volume * 100) / 100, "song-1"]);
    for (const take of takes) {
      assert.equal(take.person, "001");
      assert.equal(take.consent, paper.signed.version);
      assert.ok(Math.abs((take.sound.length - 44) / 2 / take.rate - take.seconds) < 0.06, "every second is there");
      assert.ok(loudness(take.sound) > -40, "somebody speaks");
      assert.doesNotMatch(JSON.stringify({ ...take, sound: 0 }), /Anna/);
    }
    assert.ok(loud[0].loudness.room > quiet[0].loudness.room + 15, "the music is in the recordings");
    assert.equal(new Set(takes.map((take) => take.name)).size, 17);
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
    const takes = await anna.kept();
    assert.deepEqual(takes.map((take) => take.text), [text]);
    await anna.leaves();
  });

  test("a page that dies in the middle of a talk loses its last second and no more", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.speaks(5.5);
    const crashed = await anna.context.newCDPSession(anna.page);
    crashed.send("Page.crash").catch(() => {});
    await anna.page.waitForEvent("crash");
    const next = await anna.context.newPage();
    await next.goto(home);
    await next.getByText("That is a start.").waitFor();
    const [take] = await next.evaluate(async () => (await (await import("./keep.js")).takes()));
    assert.equal(take.cut, true);
    assert.ok(take.seconds >= 3.5, `${take.seconds} seconds`);
    await anna.leaves();
  });

  test("a microphone that wakes up slowly loses no first words", { timeout: 30_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.room({ asleep: 2_000 });
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.page.getByRole("button", { name: "Done" }).waitFor();
    await anna.speaks(2.5);
    await anna.press("Done");
    await anna.sees("Thank you, this helps a lot.");
    const [take] = await anna.kept();
    const silence = await anna.page.evaluate(async (id) => {
      const [first] = await (await import("./keep.js")).pieces(id);
      return new Int16Array(first.buffer).findIndex((sample) => sample !== 0);
    }, take.id);
    assert.ok(silence >= 0 && silence < 0.1 * take.rate, `${silence} silent samples`);
    await anna.leaves();
  });

  test("a file that got lost is noticed on the Mac and sent again", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Read");
    // The app needs nobody once its page is open.
    await anna.context.setOffline(true);
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("So far this is only on this device.");
    await anna.press("Send");
    const [lost] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Save the file")]);
    await lost.delete();
    await anna.press("Done");
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.speaks(2.5);
    await anna.press("Done");
    await anna.press("Later");
    await anna.press("Send");
    await anna.saves();
    let { status, stdout } = anna.receives();
    assert.match(stdout, /1 new recordings[^]*1 recordings never arrived whole\./);
    assert.equal(status, 1);
    await anna.press("Done");
    await anna.press("Send it again");
    await anna.saves();
    ({ status, stdout } = anna.receives());
    assert.match(stdout, /^001, Anna Example: 1 new recordings/);
    assert.equal(status, 0);
    assert.equal((await anna.box()).length, 2);
    await anna.leaves();
  });

  test("what was sent keeps its sound for a month, and then only its name", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Read");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.press("Send");
    await anna.saves();
    const sound = () => anna.page.evaluate(async () => { const keep = await import("./keep.js"); const [take] = await keep.takes(); return [take.state, (await keep.pieces(take.id)).length > 0]; });
    assert.deepEqual(await sound(), ["sent", true]);
    await anna.page.evaluate(async () => { const keep = await import("./keep.js"); const [take] = await keep.takes(); await keep.saveTake({ ...take, sent: new Date(Date.now() - 31 * 86_400_000).toISOString() }); });
    await anna.page.reload();
    await anna.sees("That is a start.");
    assert.deepEqual(await sound(), ["gone", false]);
    assert.equal(await anna.page.getByText("Send it again").count(), 0);
    await anna.leaves();
  });

  test("a call takes the microphone: what was said is kept, and the talk goes on", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.press("Just talk");
    const topic = await anna.page.locator(".words").textContent();
    await anna.press("Talk");
    await anna.speaks(2.5);
    await anna.page.evaluate(() => window.room.tracks.at(-1).dispatchEvent(new Event("mute")));
    await anna.sees("Paused. The microphone is closed.");
    await anna.press("Continue");
    assert.equal(await anna.page.locator(".words").textContent(), topic);
    await anna.press("Talk");
    await anna.speaks(2.5);
    await anna.press("Done");
    await anna.sees("Thank you, this helps a lot.");
    const takes = await anna.kept();
    assert.deepEqual(takes.map(({ part, cut }) => [part ?? 0, Boolean(cut)]).sort(), [[0, true], [1, false]]);
    await anna.leaves();
  });

  test("a full device says so, keeps what it has, and goes on when there is room", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.signs();
    await anna.page.evaluate(() => {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (...all) {
        if (window.room.full && this.name === "pieces") throw new DOMException("", "QuotaExceededError");
        return put.apply(this, all);
      };
    });
    await anna.press("Read");
    await anna.reads(1);
    await anna.page.evaluate(async () => { const { takes } = await import("./keep.js"); while (!(await takes()).some((take) => take.state === "ready")); });
    await anna.room({ full: true });
    await anna.sees("This device is out of space.");
    assert.equal((await anna.kept()).length, 1);
    await anna.room({ full: false });
    await anna.press("Try again");
    // The disk fills up while the last sentence is written and the next one is on the page.
    await anna.reads(1);
    await anna.room({ full: true });
    await anna.sees("This device is out of space.");
    await anna.room({ full: false });
    await anna.press("Try again");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.sees("That is a start.");
    assert.equal((await anna.kept()).length, 2);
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
    await anna.press("Send");
    await anna.saves();
    anna.receives();
    assert.equal((await anna.box()).length, 1);
    await anna.press("Done");
    await anna.press("What I signed");
    const [copy] = await Promise.all([anna.page.waitForEvent("download"), anna.press("Keep a copy")]);
    const kept = await readFile(await copy.path(), "utf8");
    assert.match(kept, /Anna Example/);
    assert.match(kept, /Permission to teach with my recordings/);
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
    await anna.sees("Lend Ramble your voice.");
    await anna.leaves();
  });

  test("an iPhone opens its own sheet, and closing it loses nothing", { timeout: 60_000 }, async () => {
    const anna = await visit({ ...devices["iPhone 15"], locale: "en-GB" });
    await anna.page.evaluate(() => {
      Object.defineProperty(navigator, "userAgentData", { value: undefined });
      navigator.canShare = ({ files }) => files.length === 1;
      navigator.share = async ({ files: [file], ...more }) => {
        if (!navigator.userActivation.isActive) throw new DOMException("", "NotAllowedError");
        if (window.room.closes) throw new DOMException("", "AbortError");
        window.room.shared = [file.name, file.type, Object.keys(more).length];
      };
    });
    await anna.signs();
    await anna.press("Just talk");
    await anna.press("Talk");
    await anna.speaks(2.5);
    await anna.press("Done");
    await anna.press("Send");
    await anna.sees("Send it to the person who invited you, any way you like.");
    await anna.room({ closes: true });
    await anna.press("Send");
    assert.deepEqual((await anna.kept()).map((take) => take.state), ["ready"]);
    await anna.room({ closes: false });
    await anna.press("Send");
    await anna.sees("This device keeps a copy for 30 days");
    const [name, type, more] = await anna.page.evaluate(() => window.room.shared);
    assert.match(name, /\.zip$/);
    assert.deepEqual([type, more], ["application/zip", 0]);
    assert.deepEqual((await anna.kept()).map((take) => take.state), ["sent"]);
    await anna.leaves();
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
    const takes = await anna.kept();
    assert.deepEqual(takes.map(({ noise }) => `${noise.kind} ${noise.from ?? ""}`).sort(), [...Array(9).fill("none "), "song other"]);
    await anna.leaves();
  });

  test("in the Mac app three microphones are kept side by side, and the Mac's own menu opens", { timeout: 60_000 }, async () => {
    const anna = await visit();
    await anna.context.addInitScript(() => {
      window.asked = [];
      window.webkit = { messageHandlers: { voices: { async postMessage(what) {
        window.asked.push(what);
        if (what.ask === "listen" && window.isBlocked) throw new Error("NotAllowedError");
        return { listen: { rate: 48_000, channels: 3, lift: 28, model: "Mac16,8" }, share: "share" }[what.ask] ?? null;
      } } } };
    });
    await anna.page.reload();
    await anna.signs();
    await anna.press("Read");
    await anna.reads(1);
    await anna.press("Finish");
    await anna.press("Send");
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
    await anna.page.evaluate(() => { window.isBlocked = true; });
    await anna.press("Read");
    await anna.sees("Your Mac blocks the microphone.");
    await anna.leaves();
  });

  test("a guest shares with one tick, without a name, and the Mac marks it", { timeout: 60_000 }, async () => {
    const guest = await visit();
    await guest.signs(); // The door of this app. In Ramble the game stands there.
    await guest.press("Read");
    await guest.reads(2);
    await guest.press("Finish");
    await guest.kept();
    await guest.page.evaluate(offerHere, crypto.randomUUID());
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
    assert.equal(await guest.page.evaluate(() => window.kept), true);
    await guest.leaves();
  });

  test("the play page only plays", { timeout: 30_000 }, async () => {
    const phone = await visit({ path: "#play", ...devices["iPhone 15"] });
    await phone.press("Play");
    assert.equal(await phone.page.evaluate(() => window.room.played.paused), false);
    await phone.leaves();
  });

  test("a try shows what the consent still misses, and the Mac doesn't take it for real", { timeout: 60_000 }, async () => {
    const mik = await visit({ path: "try/" });
    await mik.press("Begin");
    assert.equal(await mik.page.locator(".is-blank").count(), 3);
    await mik.page.reload();
    await mik.signs("Mik");
    await mik.press("Read");
    await mik.reads(1);
    await mik.press("Finish");
    await mik.press("Send");
    await mik.saves();
    assert.match(mik.receives().stdout, /its documents have blanks/);
    assert.match(mik.receives("--try").stdout, /^001, Mik: 1 new recordings/);
    await mik.leaves();
  });
});
