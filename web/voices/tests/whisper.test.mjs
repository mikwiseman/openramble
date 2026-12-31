// The whisper round in a real browser, with a made-up MacBook around it: somebody
// who whispers, who forgets to, who has no camera, and who takes everything back.
//
//   node --test web/voices/tests/whisper.test.mjs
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

import { firstOf } from "../keep.js";
import { lay } from "../lay.mjs";
import { listenFor, wrong } from "../whisper/pitch.js";
import { placeOf, ROOMS, stepsOf } from "../whisper/rooms.js";

const { chromium } = createRequire(import.meta.url)("playwright");
const at = (path) => fileURLToPath(new URL(path, import.meta.url));
const words = JSON.parse(await readFile(at("../whisper/words.json"), "utf8"));
const KINDS = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".woff2": "font/woff2" };
const PLACE = Object.fromEntries(["ru", "en"].map((one) => [one, { who: "Test, 1 Street", name: "Test", contact: "a@b.example", country: "in Nowhere" }]));
/** A small grey picture, 8 by 6. */
const PICTURE = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAGCAAAAADbboAnAAAADklEQVR42mOYCQUMpDAABvMcsWfysxMAAAAASUVORK5CYII=", "base64");

/** Seconds of a made-up mouth: syllables of noise, or of a buzz at `pitch` Hz, in a quiet room. */
function mouth(seconds, { pitch = 0, loud = 0.1, rate = 48_000 } = {}) {
  let chance = 1;
  const noise = () => { chance = (chance * 48_271) % 2_147_483_647; return chance / 1_073_741_824 - 1; };
  return Float32Array.from({ length: seconds * rate }, (_, at) => {
    const syllable = Math.max(0, Math.sin((2 * Math.PI * 2 * at) / rate));
    const source = pitch ? ((at * pitch) / rate) % 1 - 0.5 : noise() * 0.5;
    return source * syllable * loud + noise() * 0.0005;
  });
}

describe("a whisper and a voice", () => {
  for (const rate of [44_100, 48_000]) test(`are told apart at ${rate} samples a second`, () => {
    assert.equal(wrong(listenFor(mouth(4, { rate }), rate)), null);
    for (const pitch of [95, 130, 220, 300]) assert.equal(wrong(listenFor(mouth(4, { rate, pitch }), rate)), "voice", `${pitch} Hz`);
  });
  test("a very quiet whisper is one, and an empty room is nothing", () => {
    assert.equal(wrong(listenFor(mouth(4, { loud: 0.004 }), 48_000)), null);
    // The same from a MacBook: three microphones of 24 bits, each 28 dB quieter.
    const heard = mouth(4, { loud: 0.004 });
    const kept = Buffer.alloc(heard.length * 9);
    heard.forEach((sample, at) => kept.writeIntLE(Math.round(sample * 8_388_608 * 10 ** (-28 / 20)), at * 9, 3));
    const again = firstOf([kept], { channels: 3, bits: 24, lift: 28 });
    assert.ok(heard.every((sample, at) => Math.abs(sample - again[at]) < 2e-6), "not a bit of it is lost");
    assert.equal(wrong(listenFor(again, 48_000)), null);
    assert.equal(wrong(listenFor(mouth(4, { loud: 0 }), 48_000)), "nothing");
    assert.equal(wrong(listenFor(new Float32Array(48_000 * 2), 48_000)), "nothing");
    assert.equal(wrong(listenFor(new Float32Array(100), 48_000)), "nothing");
  });
});

test("four sets of ten different sentences, 8 to 25 words each", () => {
  const all = Object.values(words.sets).flat();
  assert.deepEqual(Object.values(words.sets).map((set) => set.length), [10, 10, 10, 10]);
  assert.equal(new Set(all).size, 40);
  for (const one of all) { const count = one.split(" ").length; assert.ok(count >= 8 && count <= 25, `${count}: ${one}`); }
});

describe("the rooms", () => {
  test("every sentence comes once for each person, and in every room for somebody", () => {
    const where = new Map(words.sets.b.map((text) => [text, new Set()]));
    for (let turn = 0; turn < 10; turn += 1) {
      const steps = stepsOf(words, "en", "b", turn);
      assert.deepEqual(steps.map(({ at }) => at), [...Array(13).keys()]);
      assert.deepEqual([steps[0].kind, steps[1].kind, steps[12].kind, steps[12].room], ["aloud", "lesson", "silent", "even"]);
      const whispered = steps.slice(2, 12);
      assert.deepEqual(whispered.map(({ text }) => text).sort(), [...words.sets.b].sort());
      for (const { text, room } of whispered) where.get(text).add(room);
      assert.deepEqual(whispered.map(({ room }) => room), Object.entries(ROOMS).flatMap(([room, count]) => Array(count).fill(room)));
    }
    assert.ok([...where.values()].every((rooms) => rooms.size === 3));
  });
  test("the phone is turned until it is right", () => {
    assert.deepEqual([-60, -53, -47, -41, -30].map((talkers) => placeOf(talkers, -40, "softer").turn), ["louder", "louder", null, "softer", "softer"]);
    assert.deepEqual([-60, -45, -43, -37, -35].map((talkers) => placeOf(talkers, -40, "even").turn), ["louder", "louder", null, null, "softer"]);
    assert.equal(placeOf(-48, -40, "softer").dot, 0.5);
    assert.deepEqual([placeOf(-90, -40, "even").dot, placeOf(-10, -40, "even").dot], [0, 1]);
    // The light part of the track in round.css is a third of it.
    assert.ok(Math.abs(placeOf(-44, -40, "even").dot - 1 / 3) < 0.001 && Math.abs(placeOf(-36, -40, "even").dot - 2 / 3) < 0.001);
  });
  test("the papers name the film, and the free tick leaves it out", () => {
    const text = JSON.stringify(words.paper.parts);
    for (const part of [/the film of my face/, /no other app/, /never published/, /deleted as soon as the comparison is counted, and never later than one year/, /That is a voiceprint/, /Nothing else is taught with my recordings/, /gets used to me from sentence to sentence/, /An app may keep a copy on the Mac/, /in the USA/, /Washington State/, /nor my face is used to find out who I am/]) assert.match(text, part);
    assert.match(words.agree, /film of my face, to the voiceprint, and to sending my whispers to companies in the USA/);
    assert.match(words.publish, /The film is never published/);
    assert.match(words.frontHow, /camera films your face/);
  });
});

/** So many times faster than a clock the time goes in the made-up MacBook. */
const HASTE = 4;
const RATE = 48_000;

/**
 * A MacBook around the page: three microphones, a camera, a share menu, somebody
 * in front of it, and a phone two steps away. `whisper`, `voice` and `phone` are
 * how loud each of them is now.
 */
function macbook({ channels = 3, rate = RATE, refuses = null, name }) {
  const mac = { haste: HASTE, whisper: 0, voice: 0, phone: 0, isFaceThere: true, asked: [], films: 0, at: 0, isOpen: false, shared: [], how: "share" };
  let [filmed, chance, answer] = [null, 1, null];
  const noise = () => { chance = (chance * 48_271) % 2_147_483_647; return chance / 1_073_741_824 - 1; };
  const buzz = (pitch) => ((mac.at * pitch) / RATE) % 1 - 0.5;
  const syllable = (speed) => Math.max(0, Math.sin((2 * Math.PI * speed * mac.at) / RATE));
  mac.asks = ({ ask, ...more }) => {
    mac.asked.push({ ask, ...more });
    if (ask === "listen") {
      if (refuses) return { error: refuses };
      mac.isOpen = more.look === true;
      mac.at = 0;
      return { rate, channels, lift: 28, model: "Mac16,8" };
    }
    if (ask === "stop") { mac.isOpen = false; answer?.end(); }
    if (ask === "film") filmed = mac.at;
    if (ask === "cut") {
      mac.films += 1;
      const seconds = (mac.at - filmed) / RATE;
      if (mac.breaks) return { error: "CameraNotReadableError" };
      mac.began = filmed / RATE + 0.01;
      const about = { began: mac.began, seconds, pictures: Math.round(seconds * 30), width: 640, height: 480, faces: mac.isFaceThere ? 1 : 0, ...mac.film };
      return new Promise((done) => setTimeout(done, mac.films === mac.slow ? 1_500 : 0, about));
    }
    if (ask === "now") return mac.at / RATE;
    if (ask === "share") { mac.shared.push(more.name); return mac.how; }
    return null;
  };
  mac.serve = (path, given) => {
    if (path === "/eye") return given.writeHead(200, { "Content-Type": "image/png", Face: mac.isFaceThere ? "yes" : "no" }).end(PICTURE);
    if (path === "/film") return given.writeHead(200, { "Content-Type": "video/mp4" }).end(`film ${mac.films}`);
    if (path !== "/ear") return false;
    answer = given;
    given.writeHead(200, { "Content-Type": "application/octet-stream" });
    const every = setInterval(() => {
      if (mac.stalls) return;
      const count = 960 * mac.haste;
      const frames = Buffer.alloc(count * channels * 3);
      for (let frame = 0; frame < count; frame += 1, mac.at += 1) {
        const sound = (noise() * 0.5 * mac.whisper + buzz(130) * mac.voice) * syllable(2) + buzz(170) * (0.3 + syllable(3)) * mac.phone + noise() * 0.0005;
        for (let channel = 0; channel < channels; channel += 1) {
          const sample = Math.round((sound * (1 - channel * 0.1)) * 8_388_607 * 10 ** (-28 / 20));
          frames.writeIntLE(mac.flat ? 0 : channel === mac.clips ? 8_388_607 : sample, (frame * channels + channel) * 3, 3);
        }
      }
      // On its way from the microphone to the page.
      setTimeout(() => given.write(frames), mac.lag ?? 0);
    }, 20);
    given.on("close", () => clearInterval(every));
    return true;
  };
  return Object.assign(mac, { name });
}

describe("the page", () => {
  let work, home, server, browser, mac;
  before(async () => {
    work = await mkdtemp(join(tmpdir(), "whispers-"));
    await lay(join(work, "app"), PLACE);
    server = createServer(async (request, answer) => {
      const path = new URL(request.url, "http://localhost").pathname.replace(/\/$/, "/index.html");
      if (mac.serve(path.replace(/^\/whisper/, ""), answer)) return;
      if (path === "/sounds/colleagues.mp3") return answer.writeHead(200, { "Content-Type": "audio/mpeg" }).end("two people talk");
      const body = await readFile(join(work, "app", path)).catch(() => null);
      answer.writeHead(body ? 200 : 404, { "Content-Type": KINDS[extname(path)] ?? "text/plain" }).end(body ?? "");
    });
    await new Promise((done) => server.listen(0, "127.0.0.1", done));
    home = `http://localhost:${server.address().port}/whisper/`;
    browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  });
  after(async () => {
    await browser?.close();
    server?.closeAllConnections();
    server?.close();
    await rm(work, { recursive: true, force: true });
  });

  /** Somebody in front of a MacBook with the round's app. Without `app` it is only a browser. */
  async function visit({ app = true, ...traits } = {}) {
    mac = macbook(traits);
    const mine = mac;
    const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1000, height: 760 } });
    await context.exposeFunction("asks", (what) => mine.asks(what));
    if (app) {
      await context.addInitScript(() => {
        window.webkit = { messageHandlers: { voices: { async postMessage(what) {
          const said = await window.asks(what);
          if (said?.error) throw new Error(said.error);
          return said;
        } } } };
      });
    }
    const page = await context.newPage();
    page.setDefaultTimeout(15_000);
    const [troubles, asked] = [[], []];
    page.on("request", (request) => { if (new URL(request.url()).origin !== new URL(home).origin && !request.url().startsWith("blob:")) asked.push(request.url()); });
    page.on("pageerror", (error) => troubles.push(error.message));
    page.on("console", (line) => { if (line.type() === "error") troubles.push(line.text()); });
    await page.goto(home);
    await page.waitForSelector("h1");
    const press = (name) => page.getByRole("button", { name, exact: true }).click();
    const waits = (seconds) => new Promise((go) => setTimeout(go, (seconds * 1_000) / HASTE));
    return {
      page, press, troubles, asked, mac,
      sees: (text) => page.getByText(text).first().waitFor(),
      /** With `had` the first so many pages were read before. */
      async agrees({ publish = false, had = 0 } = {}) {
        await press("Begin");
        await page.fill("input[name=name]", "Anna Example");
        await page.getByLabel(words.agree, { exact: true }).check();
        if (publish) await page.getByLabel(/^If I like/).check();
        // Some people press everything twice.
        await page.getByRole("button", { name: "Agree and go on", exact: true }).dblclick();
        await page.waitForFunction(() => document.querySelector(".is-ink:not(:disabled)")?.textContent === "I’m ready");
        assert.deepEqual(mine.asked.filter(({ ask }) => ask !== "now"), [{ ask: "listen", look: true }]);
        await page.evaluate(async (had) => {
          const keep = await import("../keep.js");
          const { stepsOf } = await import("./rooms.js");
          const { set, turn } = await keep.person();
          for (const step of stepsOf(await (await fetch("./words.json")).json(), "en", set, turn).slice(0, had)) {
            await keep.saveTake({ ...step, id: crypto.randomUUID(), state: "ready", loudness: { voice: -40, room: -70 } });
          }
        }, had);
        await press("I’m ready");
      },
      /** Says what stands there, "voice", "whisper" or "silence", and presses the space bar. */
      async says(how, seconds) {
        // Who sees the words says them, so everything has to run by then.
        const seen = await page.waitForFunction(() => document.querySelector(".words")?.checkVisibility({ visibilityProperty: true }) && { isRecorded: Boolean(document.querySelector(".mirror.is-recorded")) });
        assert.deepEqual(await seen.jsonValue(), { isRecorded: true });
        await page.waitForFunction(() => document.querySelector(".mirror.is-recorded") && document.querySelector(".is-ink:not(:disabled)")?.textContent === "Next");
        const text = await page.locator(".words").textContent();
        Object.assign(mine, { whisper: how === "whisper" ? 0.05 : how === "loud" ? 3 : 0, voice: how === "voice" ? 0.3 : 0 });
        await waits(seconds ?? text.length / 16);
        Object.assign(mine, { whisper: 0, voice: 0 });
        await page.keyboard.press("Space");
        await page.waitForFunction(() => !document.querySelector(".mirror.is-recorded"));
        return text;
      },
      kept: () => page.evaluate(async () => (await (await import("../keep.js")).takes()).sort((one, two) => one.at - two.at)),
      /** What the page hands to the app when `name` is pressed. */
      async gives(name) {
        const [file] = await Promise.all([page.waitForEvent("download"), press(name)]);
        const path = join(work, file.suggestedFilename());
        await file.saveAs(path);
        return path;
      },
      close: () => context.close(),
    };
  }
  const tool = (...given) => spawnSync("python3", ["-B", at("../mac/voices.py"), "--folder", join(work, "box"), ...given], { encoding: "utf8" });

  test("thirteen pages with a film each, two talkers, one file, and a note that deletes it", { timeout: 180_000 }, async () => {
    const anna = await visit();
    await anna.agrees({ publish: true });
    await anna.says("voice");
    await anna.sees("Now whisper. Only air, no voice.");
    const first = await anna.says("voice");
    await anna.sees("There was some voice in it.");
    assert.equal(await anna.says("whisper"), first);
    const read = [];
    const whispers = async (count) => { for (let turn = 0; turn < count; turn += 1) { await anna.sees(`${read.length + 3} of 13`); read.push(await anna.says("whisper")); } };
    await whispers(4);

    await anna.sees("Now two voices talk beside you.");
    assert.match(await anna.gives("Send to my phone"), /two-voices\.mp3$/);
    await anna.press("They are talking");
    await anna.sees("Make them softer than your whisper.");
    await anna.sees("A little louder.");
    const on = anna.page.getByRole("button", { name: "Go on" });
    assert.ok(await on.isDisabled());
    anna.mac.phone = 0.2;
    await anna.sees("A little softer.");
    anna.mac.phone = 0.015;
    await anna.sees("That’s right.");
    await on.click();
    await whispers(1);
    // The phone locks while she whispers. She plays the two again, and whispers the same sentence.
    await anna.sees("8 of 13");
    anna.mac.phone = 0;
    const alone = await anna.says("whisper");
    await anna.sees("I can’t hear the two any more.");
    assert.equal((await anna.kept()).length, 7);
    anna.mac.phone = 0.015;
    await anna.sees("That’s right.");
    await on.click();
    await whispers(2);
    assert.equal(read[5], alone);
    await anna.sees("And now as loud as your whisper.");
    await anna.sees("A little louder.");
    anna.mac.phone = 0.038;
    await anna.sees("That’s right.");
    await on.click();
    await whispers(1);
    await anna.sees("11 of 13");
    anna.mac.phone = 0.03;
    await whispers(2);
    await anna.sees("Now say nothing at all.");
    assert.equal(await anna.page.locator("footer button").count(), 0);
    await anna.sees("That was it.");
    assert.equal(anna.mac.isOpen, false, "microphones and camera are closed as soon as nobody needs them");

    const takes = await anna.kept();
    const { set, turn } = takes[0];
    assert.deepEqual(takes.map(({ kind, room, text }) => [kind, room, text]), stepsOf(words, "en", set, turn).map(({ kind, room, text }) => [kind, room, text]));
    assert.deepEqual(read, takes.slice(2, 12).map(({ text }) => text));
    assert.ok(takes[0].pitched > 0.5 && takes.slice(1, 6).every(({ pitched }) => pitched < 0.3) && takes.every(({ trouble, round, loudness }) => !trouble && round === "whisper" && loudness.clipped === 0));
    assert.equal(takes[1].asked, 1);
    assert.ok(takes[12].seconds >= 30 && takes[12].seconds < 34, `${takes[12].seconds} s without a word`);
    for (const { film, seconds, channels, bits, lift } of takes) {
      assert.deepEqual([channels, bits, lift, film.width, film.faces], [3, 24, 28, 640, 1]);
      // The film begins with the sound, within a tenth of a second of the clock, and ends after it.
      assert.ok(film.began <= 0.1 * HASTE && film.began > -1.5 && film.began + film.seconds >= seconds - 0.05, `${film.began} ${film.seconds} ${seconds}`);
    }
    assert.deepEqual(takes.map(({ noise }) => noise.kind), [...Array(6).fill("none"), ...Array(7).fill("talkers")]);
    assert.ok(takes.slice(6, 9).every(({ noise }) => noise.room === "softer" && noise.under >= 4 && noise.under <= 12), JSON.stringify(takes[6].noise));
    assert.ok(takes.slice(9).every(({ noise }) => noise.room === "even" && Math.abs(noise.under) <= 4), JSON.stringify(takes[9].noise));
    // Somebody turned the phone down a little after the first of the three: each sentence knows how loud the two really were.
    const quieter = takes[11].noise.under - takes[9].noise.under;
    assert.ok(quieter > 1.2 && quieter < 3, `${quieter} dB`);

    // The first messenger loses it, and she is told.
    anna.mac.how = "failed";
    await anna.gives("Send");
    await anna.sees("That didn’t go out.");
    anna.mac.how = "share";
    const path = await anna.gives("Send");
    assert.match(path, /ramble-whisper-[0-9a-f]{4}-1\.zip$/);
    await anna.sees("Thank you.");
    assert.deepEqual(anna.mac.shared.map((name) => name.replace(/-[0-9a-f]{4}-/, "-")), ["two-voices.mp3", "ramble-whisper-1.zip", "ramble-whisper-1.zip"]);
    // Its papers allow no teaching, so the shelf of the voices refuses it.
    assert.match(tool("receive", path).stdout, /other papers/);
    assert.match(tool("--whispers", "receive", path).stdout, /001, Anna Example: 13 new recordings/);
    const [{ signed }] = JSON.parse(await readFile(join(work, "box/signed/001.json"), "utf8"));
    assert.equal(signed.publish, true);
    assert.match(signed.documents[0].text, /Test, 1 Street[\s\S]*Wispr Flow[\s\S]*computers that Test controls[\s\S]*I agree, also to the film of my face, to the voiceprint[\s\S]*CC BY 4\.0/);
    assert.doesNotMatch(signed.documents[0].text, /[{}[\]]/);
    // Each sound has its own film beside it: the second lesson has the third one.
    assert.equal(await readFile(join(work, `box/recordings/001/${takes[1].id}.mp4`), "utf8"), "film 3");
    assert.equal((await readdir(join(work, "box/recordings/001"))).length, 39);

    // Opened again it still knows, makes the file once more, and everything can go.
    await anna.page.reload();
    await anna.sees("Thank you.");
    await anna.press("Make the file again");
    anna.mac.how = "save";
    assert.match(await anna.gives("Send"), /-2\.zip$/);
    await anna.sees("One thing is left.");
    await anna.press("Delete my recordings");
    await anna.press("Delete");
    await anna.sees("Deleted here.");
    assert.deepEqual(await anna.kept(), []);
    assert.equal(anna.mac.asked.at(-1).ask, "forget", "the app deletes the files that it was handed");
    // Closed before she sent it, the app still has the note.
    await anna.page.reload();
    await anna.sees("Deleted here.");
    assert.match(tool("--whispers", "receive", await anna.gives("Send the note")).stdout, /13 recordings were deleted/);
    await anna.sees("That’s all.");
    await anna.press("Done");
    await anna.page.reload();
    await anna.sees("Can your MacBook hear you whisper?");
    assert.deepEqual(await readdir(join(work, "box/recordings")), []);
    assert.deepEqual([anna.troubles, anna.asked], [[], []]);
    await anna.close();
  });

  test("whoever stops goes on at the same sentence, and three tries are enough", { timeout: 60_000 }, async () => {
    const boris = await visit();
    await boris.agrees();
    await boris.says("voice");
    await boris.sees("2 of 13");
    await boris.press("Stop");
    await boris.sees("A break.");
    assert.equal(boris.mac.isOpen, false);
    await boris.sees("Delete my recordings");
    await boris.page.reload();
    await boris.sees("Delete my recordings");
    await boris.press("Go on");
    await boris.press("I’m ready");
    await boris.sees("2 of 13");
    // He goes to the door, and nobody films his chair for longer than two minutes.
    await boris.page.waitForSelector(".mirror.is-recorded");
    boris.mac.haste = 100;
    await boris.sees("That was almost two minutes");
    assert.equal(boris.mac.isOpen, false);
    assert.equal((await boris.kept()).length, 1);
    boris.mac.haste = HASTE;
    await boris.press("Go on");
    await boris.press("I’m ready");
    await boris.sees("2 of 13");
    await boris.says("whisper", 0.3);
    await boris.sees("That was quick.");
    boris.mac.isFaceThere = false;
    await boris.says("whisper");
    await boris.sees("The camera didn’t see your face.");
    await boris.says("voice");
    await boris.sees("3 of 13");
    const [, lesson] = await boris.kept();
    assert.deepEqual([lesson.trouble, lesson.asked], ["voice", 2]);
    await boris.close();
  });

  /** The disk of this page needs a second and a half the next time that it does `what` with sound: "put" or "getAll". */
  const slows = (page, what) => page.evaluate((what) => {
    const does = IDBObjectStore.prototype[what];
    IDBObjectStore.prototype[what] = function (...given) {
      const request = does.apply(this, given);
      if (this.name === "pieces" && !window.slow) {
        window.slow = performance.now() + 1_500;
        const wait = () => { if (performance.now() < window.slow) this.get("nothing").onsuccess = wait; };
        wait();
      }
      return request;
    };
  }, what);
  /** Whispers, presses Next, and Stop before the disk is done. */
  async function stopsTooSoon(one, what) {
    await one.page.waitForSelector(".mirror.is-recorded");
    one.mac.whisper = 0.05;
    await one.page.waitForTimeout(1_500);
    await slows(one.page, what);
    await one.press("Next");
    await one.page.waitForFunction(() => window.slow);
    await one.page.waitForTimeout(500);
    await one.press("Stop");
  }

  test("a take that is still written down is deleted with the others", async () => {
    const dora = await visit();
    await dora.agrees({ had: 2 });
    await stopsTooSoon(dora, "getAll");
    await dora.press("Delete my recordings");
    await dora.press("Delete");
    await dora.sees("Deleted here.");
    assert.equal(await dora.page.getByRole("button", { name: "Send the note" }).count(), 0, "nothing of hers was ever sent");
    await dora.page.waitForTimeout(2_000);
    assert.deepEqual(await dora.kept(), []);
    await dora.close();
  });

  test("a first try and a second one never share a film", async () => {
    const emil = await visit();
    await emil.agrees({ had: 2 });
    await stopsTooSoon(emil, "put");
    const [, , first] = await emil.kept();
    await emil.press("Go on");
    await emil.press("I’m ready");
    await emil.says("whisper", 8);
    await emil.sees("4 of 13");
    const [, , take, ...more] = await emil.kept();
    assert.notEqual(take.id, first.id);
    assert.ok(take.film.began + take.film.seconds >= take.seconds - 0.1, `${take.film.seconds} s of film for ${take.seconds} s`);
    assert.ok(more.every(({ state }) => state === "open"));
    await emil.close();
  });

  test("the sound that is still on its way belongs to the take", async () => {
    const fred = await visit();
    await fred.agrees({ had: 2 });
    await fred.page.waitForSelector(".mirror.is-recorded");
    fred.mac.lag = 700;
    fred.mac.whisper = 0.05;
    await fred.page.waitForTimeout(3_000);
    await fred.press("Next");
    const pressed = fred.mac.at / RATE;
    await fred.sees("4 of 13");
    const [, , take] = await fred.kept();
    assert.ok(fred.mac.began - take.film.began + take.seconds >= pressed, "the last words are missing");
    await fred.close();
  });

  test("what the Mac did wrong is never taken for a whisper", { timeout: 60_000 }, async () => {
    const gina = await visit();
    await gina.agrees({ had: 2 });
    // Three times in a row, and it still isn't kept.
    for (let turn = 0; turn < 3; turn += 1) {
      gina.mac.flat = true;
      await gina.says("whisper");
      await gina.sees("Number 3 of 13 is lost");
      gina.mac.flat = false;
      await gina.press("Try again");
      await gina.press("I’m ready");
    }
    gina.mac.breaks = true;
    await gina.says("whisper");
    await gina.sees("Number 3 of 13 is lost");
    gina.mac.breaks = false;
    await gina.press("Try again");
    await gina.press("I’m ready");
    gina.mac.film = { seconds: 0.3, pictures: 9 };
    await gina.says("whisper");
    await gina.sees("The camera stopped in between.");
    gina.mac.film = {};
    gina.mac.clips = 1;
    await gina.says("whisper");
    await gina.sees("That was too loud for the microphones.");
    gina.mac.clips = undefined;
    // Loud, and far from the end of the scale.
    await gina.says("loud");
    await gina.sees("4 of 13");
    await gina.page.waitForSelector(".mirror.is-recorded");
    gina.mac.stalls = true;
    await gina.sees("A break.");
    assert.equal(gina.mac.isOpen, false);
    const takes = await gina.kept();
    assert.deepEqual([takes.length, takes[2].loudness.clipped, takes[2].trouble], [3, 0, undefined]);
    await gina.close();
  });

  test("a silent phone is no soft one, and the two are heard right after the sentence", { timeout: 60_000 }, async () => {
    const hugo = await visit();
    await hugo.page.clock.install();
    await hugo.agrees({ had: 6 });
    await hugo.press("They are talking");
    await hugo.sees("A little louder.");
    const on = hugo.page.getByRole("button", { name: "Go on" });
    await hugo.page.clock.fastForward(26_000);
    await hugo.page.waitForTimeout(1_000);
    assert.ok(await on.isDisabled(), "nobody talks");
    hugo.mac.phone = 0.06;
    await hugo.sees("A little softer.");
    await hugo.page.waitForTimeout(1_000);
    assert.ok(await on.isEnabled(), "in a room where it never gets right it goes on all the same");
    hugo.mac.phone = 0.015;
    await hugo.sees("That’s right.");
    await on.click();
    // The film takes its time. The phone was silent at the end of the sentence, and talks again when the film is there.
    hugo.mac.slow = 1;
    const said = hugo.says("whisper");
    await hugo.page.waitForSelector(".mirror.is-recorded");
    await hugo.page.waitForFunction(() => !document.querySelector(".mirror.is-recorded"), null, { polling: 5 });
    hugo.mac.phone = 0;
    await hugo.page.waitForTimeout(700);
    hugo.mac.phone = 0.015;
    await said;
    await hugo.sees("I can’t hear the two any more.");
    await hugo.close();
  });

  test("somebody the camera doesn’t see is told so before the first sentence", async () => {
    const vera = await visit();
    vera.mac.isFaceThere = false;
    await vera.press("Begin");
    await vera.press("Agree and go on");
    await vera.sees("Please write your name.");
    await vera.page.fill("input[name=name]", "Vera Example");
    await vera.press("Agree and go on");
    await vera.sees("Without this one it doesn’t work.");
    await vera.page.getByLabel(words.agree, { exact: true }).check();
    await vera.press("Agree and go on");
    await vera.sees("I can’t see your face yet.");
    vera.mac.isFaceThere = true;
    await vera.page.waitForFunction(() => !document.querySelector(".hint").textContent);
    await vera.close();
  });

  for (const [what, traits, said] of [
    ["no right to listen", { refuses: "NotAllowedError" }, "The Mac doesn’t let the app hear you."],
    ["no right to look", { refuses: "CameraNotAllowedError" }, "The Mac doesn’t let the app see you."],
    ["a shut lid", { refuses: "CameraNotFoundError" }, "The MacBook’s own camera isn’t there."],
    ["headphones", { channels: 1 }, "These aren’t the MacBook’s own three microphones."],
    ["another speed", { rate: 44_100 }, "The MacBook’s microphone runs at another speed."],
  ]) test(`${what} is said in words, and everything is closed`, async () => {
    const one = await visit(traits);
    await one.press("Begin");
    await one.page.fill("input[name=name]", "Olga Example");
    await one.page.getByLabel(words.agree, { exact: true }).check();
    await one.press("Agree and go on");
    await one.sees(said);
    assert.equal(one.mac.isOpen, false);
    await one.press("Try again");
    await one.sees(said);
    await one.close();
  });

  test("a browser is told that it needs the app", async () => {
    const phone = await visit({ app: false });
    await phone.sees("This one needs its app.");
    assert.equal(await phone.page.getByRole("button").count(), 0);
    await phone.close();
  });
});
