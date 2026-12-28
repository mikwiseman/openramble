// The whisper round in a real browser, with a made-up room: somebody who whispers,
// who forgets to, and who takes everything back.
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

import { lay } from "../lay.mjs";
import { listenFor, wrong } from "../whisper/pitch.js";

const { chromium } = createRequire(import.meta.url)("playwright");
const at = (path) => fileURLToPath(new URL(path, import.meta.url));
const words = JSON.parse(await readFile(at("../whisper/words.json"), "utf8"));
const KINDS = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".woff2": "font/woff2" };
const PLACE = Object.fromEntries(["ru", "en"].map((one) => [one, { who: "Test, 1 Street", name: "Test", contact: "a@b.example", country: "in Nowhere" }]));
const MAC = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";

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

describe("the page", () => {
  let work, home, server, browser;
  before(async () => {
    work = await mkdtemp(join(tmpdir(), "whispers-"));
    await lay(join(work, "app"), PLACE);
    server = createServer(async (request, answer) => {
      const path = new URL(request.url, "http://localhost").pathname.replace(/\/$/, "/index.html");
      const body = await readFile(path.endsWith("/speech.wav") ? at("../../ramble/tests/inaugural.wav") : join(work, "app", path)).catch(() => null);
      answer.writeHead(body ? 200 : 404, { "Content-Type": KINDS[extname(path)] ?? "text/plain" }).end(body ?? "");
    });
    await new Promise((done) => server.listen(0, "127.0.0.1", done));
    home = `http://localhost:${server.address().port}/whisper/`;
    browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  });
  after(async () => {
    await browser?.close();
    server?.close();
    await rm(work, { recursive: true, force: true });
  });

  /** Somebody at a MacBook, whose microphones are called `names`; the first is the one the browser takes by itself. */
  async function visit({ names = ["MacBook Pro Microphone (Built-in)"], userAgent = MAC, hash = "#a" } = {}) {
    const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1100, height: 800 }, userAgent });
    await context.addInitScript({ path: at("./room.js") });
    await context.addInitScript((names) => {
      const { mediaDevices } = navigator;
      const given = mediaDevices.getUserMedia;
      mediaDevices.enumerateDevices = async () => names.map((label, at) => ({ kind: "audioinput", deviceId: `${at}`, label }));
      mediaDevices.getUserMedia = async (wanted) => {
        const stream = await given(wanted);
        const label = names[Number(wanted.audio.deviceId?.exact ?? 0)];
        for (const track of stream.getAudioTracks()) Object.defineProperty(track, "label", { value: label });
        return stream;
      };
    }, names);
    const page = await context.newPage();
    page.setDefaultTimeout(15_000);
    const [troubles, asked] = [[], []];
    page.on("request", (request) => { if (new URL(request.url()).origin !== new URL(home).origin && !request.url().startsWith("blob:")) asked.push(request.url()); });
    page.on("pageerror", (error) => troubles.push(error.message));
    page.on("console", (line) => { if (line.type() === "error") troubles.push(line.text()); });
    await page.goto(home + hash);
    await page.waitForSelector("h1");
    const press = (name) => page.getByRole("button", { name, exact: true }).click();
    const person = {
      page, press, troubles, asked,
      sees: (text) => page.getByText(text).first().waitFor(),
      async agrees({ publish = false } = {}) {
        await press("Begin");
        await page.fill("input[name=name]", "Anna Example");
        await page.getByLabel("I agree.", { exact: true }).check();
        if (publish) await page.getByLabel(/^If I like/).check();
        await press("Agree and go on");
        await press("I’m ready");
      },
      /** Says what stands there, "voice" or "whisper", and presses the space bar. */
      async says(how, seconds) {
        await page.waitForFunction(() => document.querySelector(".is-ink:not(:disabled)")?.textContent === "Next");
        const text = await page.locator(".words").textContent();
        // Syllables of noise are a whisper, and the made-up room has noise.
        await page.evaluate(async ([how, seconds]) => {
          const { room } = window;
          const until = room.clock() + seconds;
          for (let turn = 0; room.clock() < until; turn += 1) {
            if (how === "whisper") room.hum = turn % 2 ? 0.0006 : 0.05;
            else room.speech = 0.3;
            await new Promise((go) => setTimeout(go, how === "whisper" ? 180 : 60));
          }
          Object.assign(room, { hum: 0.0006, speech: 0 });
        }, [how, seconds ?? text.length / 24]);
        await page.keyboard.press("Space");
        return text;
      },
      kept: () => page.evaluate(async () => (await (await import("../keep.js")).takes()).sort((one, two) => one.at - two.at)),
      async saves(name) {
        const [file] = await Promise.all([page.waitForEvent("download"), press(name)]);
        const path = join(work, file.suggestedFilename());
        await file.saveAs(path);
        return path;
      },
      close: () => context.close(),
    };
    return person;
  }
  const tool = (...given) => spawnSync("python3", ["-B", at("../mac/voices.py"), "--folder", join(work, "box"), ...given], { encoding: "utf8" });

  test("twelve pages, one file, and a note that deletes it", { timeout: 180_000 }, async () => {
    const anna = await visit();
    await anna.agrees({ publish: true });
    await anna.says("voice");
    await anna.sees("Now whisper. Only air, no voice.");
    const first = await anna.says("voice", 6);
    await anna.sees("There was some voice in it.");
    assert.equal(await anna.says("whisper"), first);
    const read = [];
    for (let turn = 0; turn < 10; turn += 1) {
      await anna.sees(`${turn + 3} of 12`);
      read.push(await anna.says("whisper"));
    }
    assert.deepEqual(read, words.sets.a);
    await anna.sees("That was it.");
    const takes = await anna.kept();
    assert.deepEqual(takes.map(({ kind }) => kind), ["aloud", "lesson", ...Array(10).fill("whisper")]);
    assert.ok(takes[0].pitched > 0.5 && takes.slice(1).every(({ pitched, trouble, round }) => pitched < 0.3 && !trouble && round === "whisper"));
    assert.equal(takes[1].asked, 1);
    assert.deepEqual([takes[1].microphone, takes[1].changed], ["MacBook Pro Microphone (Built-in)", []]);

    const path = await anna.saves("Save the file");
    assert.match(path, /ramble-whisper-[0-9a-f]{4}-1\.zip$/);
    // Its papers allow no teaching, so the shelf of the voices refuses it.
    assert.match(tool("receive", path).stdout, /other papers/);
    assert.match(tool("--whispers", "receive", path).stdout, /001, Anna Example: 12 new recordings/);
    const [{ signed }] = JSON.parse(await readFile(join(work, "box/signed/001.json"), "utf8"));
    assert.equal(signed.publish, true);
    assert.match(signed.documents[0].text, /Test, 1 Street[\s\S]*Wispr Flow[\s\S]*CC BY 4\.0/);
    assert.doesNotMatch(signed.documents[0].text, /[{}[\]]/);

    // Opened again it still knows, and everything can go.
    await anna.page.reload();
    await anna.sees("Thank you.");
    await anna.press("Delete my recordings");
    await anna.press("Delete");
    await anna.sees("Deleted here.");
    assert.deepEqual(await anna.kept(), []);
    assert.match(tool("--whispers", "receive", await anna.saves("Save the note")).stdout, /12 recordings were deleted/);
    assert.deepEqual(await readdir(join(work, "box/recordings")), []);
    assert.deepEqual([anna.troubles, anna.asked], [[], []]);
    await anna.close();
  });

  test("whoever stops goes on at the same sentence, and three tries are enough", { timeout: 60_000 }, async () => {
    const boris = await visit({ hash: "#c" });
    await boris.agrees();
    await boris.says("voice");
    await boris.sees("2 of 12");
    await boris.press("Stop");
    await boris.sees("A break.");
    assert.equal(await boris.page.evaluate(() => window.room.tracks.every((track) => track.readyState === "ended")), true);
    await boris.page.reload();
    await boris.press("Go on");
    await boris.press("I’m ready");
    await boris.sees("2 of 12");
    await boris.says("whisper", 0.3);
    await boris.sees("That was quick.");
    await boris.says("silence", 0);
    await boris.sees("That was quick.");
    await boris.says("voice", 6);
    await boris.sees("3 of 12");
    const [, lesson] = await boris.kept();
    assert.deepEqual([lesson.trouble, lesson.asked], ["voice", 2]);
    await boris.close();
  });

  test("the MacBook’s own microphone is taken, not the one in the ears", async () => {
    const both = await visit({ names: ["AirPods", "MacBook Air Microphone"] });
    await both.agrees();
    await both.sees("Read this aloud");
    assert.deepEqual(await both.page.evaluate(() => window.room.wanted.audio), { echoCancellation: false, noiseSuppression: false, autoGainControl: false, deviceId: { exact: "1" } });
    await both.close();
    const none = await visit({ names: ["AirPods"] });
    await none.agrees();
    await none.sees("The MacBook’s own microphone isn’t there.");
    await none.close();
  });

  test("nobody agrees by accident, and a phone is sent to a MacBook", async () => {
    const vera = await visit();
    await vera.press("Begin");
    await vera.press("Agree and go on");
    await vera.sees("Please write your name.");
    await vera.page.fill("input[name=name]", "Vera Example");
    await vera.press("Agree and go on");
    await vera.sees("Without this one it doesn’t work.");
    await vera.close();
    const phone = await visit({ userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1" });
    await phone.sees("This one needs a MacBook.");
    assert.equal(await phone.page.getByRole("button").count(), 0);
    await phone.close();
  });
});
