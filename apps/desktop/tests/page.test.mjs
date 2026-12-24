// What holds for the whole window, on every page: another language, a window
// that nobody sees, rest, the clipboard, the keyboard, and buttons that can be
// read. And the block beside the text, which has a page of its own: take.html.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/page.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";
import { invoke, PAGES } from "./places.mjs";

const { open, openBlock, skip } = theBrowser();
const phase = (page, name) => page.waitForSelector(`.record[data-phase="${name}"]`);
const pages = (...names) => PAGES.filter(({ name }) => names.includes(name));

/** Runs before the page: counts its clocks and pictures. Those of preview.mjs are none of them. */
function counts() {
  window.clocks = new Set();
  window.waits = 0;
  window.pictures = 0;
  const { setInterval, clearInterval, setTimeout, requestAnimationFrame } = window;
  const isOurs = () => /\/(window\/[\w-]+|field|line|moments|poster)\.m?js/.test(new Error().stack);
  window.setInterval = (work, wait) => {
    const clock = setInterval(work, wait);
    if (isOurs()) window.clocks.add(clock);
    return clock;
  };
  window.clearInterval = (clock) => {
    window.clocks.delete(clock);
    clearInterval(clock);
  };
  window.setTimeout = (work, wait, ...rest) => {
    if (isOurs()) window.waits += 1;
    return setTimeout(work, wait, ...rest);
  };
  window.requestAnimationFrame = (draw) => {
    window.pictures += 1;
    return requestAnimationFrame(draw);
  };
}
/** What the page does by itself in `wait` milliseconds. */
const doings = (page, wait = 700) =>
  page.evaluate(async (wait) => {
    let changes = 0;
    const watcher = new MutationObserver((all) => (changes += all.length));
    watcher.observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true });
    window.__preview.asked = {};
    const [waits, pictures] = [window.waits, window.pictures];
    await new Promise((done) => setTimeout(done, wait));
    watcher.disconnect();
    const moves = document.getAnimations().filter(({ playState }) => playState === "running").length;
    return { asked: window.__preview.asked, changes, waits: window.waits - waits, pictures: window.pictures - pictures, clocks: window.clocks.size, moves };
  }, wait);
const NOTHING = { asked: {}, changes: 0, waits: 0, pictures: 0, clocks: 0, moves: 0 };
/** Several at once, because most of a test is waiting. */
async function each(all, work) {
  const queue = [...all];
  await Promise.all(Array.from({ length: 4 }, async () => {
    for (let next = queue.shift(); next; next = queue.shift()) await work(next);
  }));
}

// ---------- another language ----------

/** Every word of the page, seen or read out. Numbers are left out: a clock goes on. */
const wordsOf = (page) => page.evaluate(() => {
  const all = [`${document.documentElement.lang} ${document.documentElement.dir}`, document.title];
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const node = walk.currentNode;
    if (node.nodeType === Node.TEXT_NODE) all.push(node.data);
    else for (const name of ["title", "aria-label", "aria-valuetext", "placeholder"]) if (node.getAttribute(name)) all.push(`${name}: ${node.getAttribute(name)}`);
  }
  return all.map((one) => one.replace(/\d+/g, "0").trim()).filter(Boolean);
});
const settled = (page) => page.waitForTimeout(400);

test("every page says itself again in another language, as if it had opened in it", { skip }, async () => {
  await each(PAGES, async ({ name, query, go }) => {
    const page = await open(`${query}&silent=1`, { reducedMotion: "reduce" });
    await go(page);
    for (const code of ["de", "he"]) {
      const fresh = await open(`${query}&silent=1&language=${code}`, { reducedMotion: "reduce" });
      await go(fresh);
      await invoke(page, "set_language", { code });
      await page.waitForFunction((code) => document.documentElement.lang === code, code);
      await Promise.all([settled(page), settled(fresh)]);
      assert.deepEqual(await wordsOf(page), await wordsOf(fresh), `${name}, ${code}`);
      await fresh.context().close();
    }
    await page.context().close();
  });
});

// ---------- rest ----------
// The window is hidden and not closed, so this page lives as long as Ramble.

test("a page at rest asks for nothing, draws nothing and has no clock", { skip }, async () => {
  await each(PAGES.filter(({ name }) => name !== "live"), async ({ name, query, go }) => {
    const page = await open(query, { before: counts });
    await go(page);
    await page.mouse.move(2, 2);
    // Where a voice is waited for there is a breeze, but only for somebody who looks.
    if (["voice", "welcome"].includes(name)) await emit(page, "window-focus", false);
    await page.waitForTimeout(2500); // reeds grow and lines fade in
    assert.deepEqual(await doings(page), NOTHING, name);
    await page.context().close();
  });
});

test("the app is asked for each thing once when the window starts", { skip }, async () => {
  const page = await open("model=ready&many=300&recordings=20&voicelock=on");
  await page.waitForTimeout(800);
  // Each line of the list has a voice of its own.
  const often = Object.entries(await page.evaluate(() => window.__preview.asked)).filter(([command, times]) => times > 1 && command !== "voice_of");
  assert.deepEqual(often, []);
  assert.equal(await asked(page, "dictation_history"), 1);
});

test("a window that nobody sees does nothing, and has what came meanwhile when it is shown", { skip }, async () => {
  const page = await open("model=ready&many=30", { before: counts });
  await openRow(page, "take-3");
  await emit(page, "window-hidden", null);
  await page.waitForTimeout(1200);
  const doing = doings(page, 600);
  await page.evaluate(() => {
    for (const event of ["history-changed", "meetings-changed"]) window.__preview.emit(event, null);
  });
  const { asked: { meeting_status: status, ...lists }, ...done } = await doing;
  assert.deepEqual({ ...done, asked: lists }, NOTHING);
  assert.ok((status ?? 0) <= 1, "only whether a recording runs, which the tray can have started");
  await invoke(page, "library_record", { action: "finish", continuing: null });
  await emit(page, "window-shown", null);
  await page.waitForFunction(() => [...document.querySelectorAll(".row bdi")].some((one) => one.textContent === "Let’s meet on Wednesday at ten."));
});

test("a recording has a clock of its own, writes only what is new, and asks for one loudness at a time", { skip }, async () => {
  const page = await open("model=ready&silent=1", { before: counts });
  await page.click(does("record"));
  await isOn(page, "live");
  await page.waitForTimeout(800);
  const { clocks, changes } = await doings(page, 1500);
  assert.equal(clocks, 3, "the time, how loud it is, and its end after ten minutes");
  assert.ok(changes <= 6, `${changes} changes in a second and a half`);
  await page.evaluate(() => {
    window.__preview.holds.library_level = new Promise(() => {});
    window.__preview.asked.library_level = 0;
  });
  await page.waitForTimeout(500);
  assert.ok((await asked(page, "library_level")) <= 1);
  await page.evaluate(() => delete window.__preview.holds.library_level);
  await page.click(does("stop"));
  await phase(page, "idle");
  await page.waitForTimeout(2500);
  assert.deepEqual(await doings(page), NOTHING, "and nothing of it stays");
});

test("where a picture of the reeds takes long it gets fewer pixels, and the page keeps time to answer", { skip }, async () => {
  const page = await open("model=ready&silent=1");
  await page.evaluate(() => {
    // A computer that paints a picture of the reeds in 40 ms.
    window.pictures = [];
    const { clearRect } = CanvasRenderingContext2D.prototype;
    CanvasRenderingContext2D.prototype.clearRect = function (...box) {
      clearRect.apply(this, box);
      if (!this.canvas.matches(".live-reeds")) return;
      const began = performance.now();
      const share = (this.canvas.width * this.canvas.height) / (this.canvas.clientWidth * this.canvas.clientHeight);
      while (performance.now() - began < Math.max(40 * share, window.asleep ?? 0));
      window.asleep = 0;
      window.pictures.push({ began, ended: performance.now(), sharp: this.canvas.width / this.canvas.clientWidth });
    };
  });
  const record = async () => {
    await page.focus(does("record"));
    await page.keyboard.press("Enter");
    await phase(page, "live");
  };
  await record();
  await page.waitForFunction(() => window.pictures.at(-1)?.sharp < 0.6 && window.pictures.length > 24);
  const pictures = await page.evaluate(() => window.pictures);
  assert.ok(pictures.every(({ sharp }) => sharp >= 0.499), "never fewer than half the points");
  assert.equal(pictures[0].sharp, 1, "one late picture is no reason");
  assert.equal(pictures[4].sharp, 1, "nor are a few");
  const crowded = pictures.slice(1).filter(({ began }, at) => began - pictures[at].ended < 0.9 * (pictures[at].ended - pictures[at].began));
  assert.deepEqual(crowded, [], "as much time as a picture took is left to the page");

  // The computer sleeps, or does something else, for a second: the reeds do not stand still for another one.
  const waited = await page.evaluate(async () => {
    window.pictures.length = 0;
    window.asleep = 1000;
    const long = () => window.pictures.findIndex(({ began, ended }) => ended - began >= 1000);
    while (long() < 0 || !window.pictures[long() + 1]) await new Promise((done) => setTimeout(done, 5));
    return window.pictures[long() + 1].began - window.pictures[long()].ended;
  });
  assert.ok(waited < 500, `${waited} ms`);

  // The next recording tries a sharper picture: what kept the computer busy may be over.
  await page.click(does("stop"));
  await phase(page, "idle");
  await page.waitForFunction(() => !window.pictures.length || performance.now() - window.pictures.at(-1).ended > 400);
  await page.evaluate(() => (window.pictures.length = 0));
  await record();
  await page.waitForFunction(() => window.pictures.length > 0);
  assert.ok(await page.evaluate(() => window.pictures[0].sharp > 0.55));
});

// ---------- what was said stays private ----------

/** Runs before the page: notes whatever reaches the clipboard past the app. */
function watchesClipboard() {
  window.leaks = [];
  const { execCommand } = Document.prototype;
  Document.prototype.execCommand = function (name, ...rest) {
    window.leaks.push(`execCommand ${name}`);
    return execCommand.call(this, name, ...rest);
  };
  if (navigator.clipboard) {
    for (const name of ["write", "writeText"]) navigator.clipboard[name] = async () => void window.leaks.push(name);
  }
  // The last one to hear of it: what nobody kept from the web view is copied by it.
  for (const name of ["copy", "cut"]) window.addEventListener(name, (event) => event.defaultPrevented || window.leaks.push(name));
}
const copied = (page) => page.waitForFunction(() => window.__preview.copied).then((text) => text.jsonValue());
const forget = (page) => page.evaluate(() => (window.__preview.copied = null));

test("whatever is copied goes through the app, which marks it as private", { skip }, async () => {
  const page = await open("model=ready&silent=1", { before: watchesClipboard });
  const mark = (selector) => page.evaluate((selector) => getSelection().selectAllChildren(document.querySelector(selector)), selector);
  const copies = async (what, act) => {
    await forget(page);
    await act();
    assert.ok((await copied(page)).length > 10, what);
  };
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await copies("Copy", () => page.click(does("copy")));
  await mark(".said");
  await copies("marked words", () => page.keyboard.press("Control+c"));
  await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] });
  await isOn(page, "chosen");
  await copies("several", () => page.click(`.sheet ${does("copy")}`));
  await page.click('.row[data-id="6F9619FF-8B86-4011-B42D-00C04FC964FF"]');
  await page.waitForSelector(".turn-words");
  await copies("a recording", () => page.click(`.sheet ${does("copy")}`));
  await mark(".turn-words");
  await copies("marked words of a recording", () => page.keyboard.press("Control+c"));
  await page.click(does("record"));
  await isOn(page, "live");
  await emit(page, "live-words", { words: "Said a moment ago, and written nowhere yet." });
  await page.waitForFunction(() => document.querySelector(".live-said")?.textContent.includes("nowhere"));
  await mark(".live-said");
  await copies("marked words while they are said", () => page.keyboard.press("Control+c"));
  assert.deepEqual(await page.evaluate(() => window.leaks), []);
});

test("no word that was said stays in the storage of the web view, in its address or its title", { skip }, async () => {
  const page = await open("model=ready&silent=1");
  await openRow(page, "take-3");
  await page.fill("#search", "contract");
  await page.waitForSelector(".row mark");
  await page.click(".row");
  await isOn(page, "dictation");
  await page.fill("#search", "");
  await page.click(does("place-dictionary"));
  await page.fill(does("said"), "wednesday");
  await page.click(does("record"));
  await emit(page, "live-words", { words: "We meet on Wednesday." });
  await page.click(does("stop"));
  await isOn(page, "dictation");
  const kept = await page.evaluate(() => JSON.stringify([{ ...localStorage }, { ...sessionStorage }, location.href, history.state, document.title]).toLowerCase());
  for (const word of ["contract", "wednesday", "sentry", "take-3"]) assert.ok(!kept.includes(word), `${word} in ${kept}`);
});

// ---------- the keyboard, and what can be read ----------

test("whatever Tab reaches has a name and shows that it is reached", { skip }, async () => {
  // Home, Settings, the dictionary and the first run have a test of their own.
  await each(pages("year", "guide", "voice", "dictation", "recording", "chosen", "live"), async ({ name, query, go }) => {
    const page = await open(`${query}&silent=1`, { reducedMotion: "reduce" });
    await go(page);
    await page.evaluate(() => document.activeElement.blur());
    const seen = new Set();
    for (let at = 0; at < 40; at += 1) {
      await page.keyboard.press("Tab");
      const met = await page.evaluate(() => {
        const node = document.activeElement;
        if (node === document.body) return null;
        // The ring of a list stands round its row, that of a field round its frame.
        const ringed = node.matches(".list") ? node.querySelector(".row.is-active") ?? node : node.closest(".search") ?? node;
        const name = node.getAttribute("aria-label") || node.labels?.[0]?.innerText || node.innerText || node.title;
        const { outlineStyle, boxShadow } = getComputedStyle(ringed);
        return { what: node.dataset.does || node.id || node.className || node.localName, name: Boolean(name?.trim()), ring: outlineStyle !== "none" || (node.matches(".list") && !node.querySelector(".row.is-active")) || boxShadow !== "none" };
      });
      if (!met || seen.has(met.what)) {
        if (!met) break;
        continue;
      }
      seen.add(met.what);
      assert.ok(met.name, `${name}: ${met.what} has no name`);
      assert.ok(met.ring, `${name}: ${met.what} shows no focus`);
    }
    assert.ok(seen.size > 2, `${name}: ${[...seen]}`);
    await page.context().close();
  });
});

/** How well the words of a control can be told from what is behind them, and what it is painted with. */
const contrast = (page, node) => node.evaluate((node) => {
  const pen = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
  const under = [];
  for (let one = node; one; one = one.parentElement) under.unshift(getComputedStyle(one).backgroundColor);
  const light = () => [...pen.getImageData(0, 0, 1, 1).data].slice(0, 3)
    .map((part) => part / 255)
    .map((part) => (part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4))
    .reduce((sum, part, at) => sum + part * [0.2126, 0.7152, 0.0722][at], 0);
  const paint = (colour) => {
    pen.fillStyle = colour;
    pen.fillRect(0, 0, 1, 1);
  };
  // Windows 11 shows its own material through the ground.
  for (const colour of [matchMedia("(prefers-color-scheme: dark)").matches ? "#202020" : "#f3f3f3", ...under]) paint(colour);
  const ground = light();
  paint(getComputedStyle(node).color);
  const words = light();
  return { ground, contrast: (Math.max(ground, words) + 0.05) / (Math.min(ground, words) + 0.05) };
});

test("a control under the pointer answers it and can be read", { skip }, async () => {
  const all = [];
  for (const platform of ["win11", "linux"]) for (const colorScheme of ["light", "dark"]) for (const place of pages("recording", "settings", "dictionary", "chosen")) all.push({ platform, colorScheme, ...place });
  await each(all, async ({ platform, colorScheme, name, query, go }) => {
    const page = await open(`${query}&platform=${platform}`, { reducedMotion: "reduce", colorScheme });
    await go(page);
    await page.mouse.move(2, 2);
    const rest = () => page.evaluate(() => document.getAnimations().forEach((move) => move.finish()));
    const controls = await page.$$(".sheet .pill:not(:disabled), .record .pill, .record-press, .place:not([aria-current])");
    let read = 0;
    for (const control of controls.slice(0, 14)) {
      if (!(await control.isVisible())) continue;
      const what = `${await control.evaluate((node) => node.dataset.does ?? node.className)} on ${name}, ${platform}, ${colorScheme}`;
      await control.scrollIntoViewIfNeeded();
      await page.mouse.move(2, 2);
      await rest();
      const still = await contrast(page, control);
      await control.hover();
      await rest();
      const under = await contrast(page, control);
      assert.notEqual(under.ground, still.ground, `${what} answers`);
      for (const [when, { contrast }] of Object.entries({ still, under })) assert.ok(contrast >= 4.5, `${what}, ${when}: ${contrast.toFixed(1)}`);
      read += 1;
    }
    assert.ok(read >= 4, `${name}: ${read} controls`);
    await page.context().close();
  });
});

// ---------- the block beside the text ----------

const fits = (page) => page.evaluate(() => window.__preview.fits);

test("the block asks for the room it needs, and says itself again in another language", { skip }, async () => {
  const page = await openBlock("block=waiting");
  const before = await fits(page);
  assert.ok(before.width > 100 && before.height > 60, JSON.stringify(before));
  const english = await page.textContent("#panel");
  await invoke(page, "set_language", { code: "de" });
  await page.waitForFunction((english) => document.querySelector("#panel").textContent !== english, english);
  const box = await page.$eval("#stage", (stage) => stage.getBoundingClientRect().toJSON());
  assert.deepEqual(await fits(page), { width: Math.ceil(box.width), height: Math.ceil(box.height) });
  await invoke(page, "set_language", { code: "he" });
  await page.waitForFunction(() => document.documentElement.dir === "rtl");
});

test("words that wait are covered until they are asked for, and gone when the block leaves", { skip }, async () => {
  const page = await openBlock("block=waiting");
  const whole = () => page.evaluate(() => document.documentElement.textContent.includes("printed contract"));
  assert.ok(!(await whole()));
  const { height } = await fits(page);
  await page.click("#show-waiting");
  assert.ok(await whole());
  assert.ok((await fits(page)).height > height, "it asks for more room");
  await page.click("#show-waiting");
  assert.ok(!(await whole()));
  await page.click("#show-waiting");
  await page.click("#later");
  await page.waitForSelector("#panel", { state: "hidden" });
  assert.equal(await asked(page, "take_block_later"), 1);
  assert.ok(!(await whole()));
});

test("in the system's own colours every button of the block has an edge", { skip }, async () => {
  const page = await openBlock("block=waiting", { forcedColors: "active" });
  const edges = await page.$$eval("#panel button", (all) => all.filter((one) => one.checkVisibility()).map((one) => [one.id, getComputedStyle(one).borderTopWidth]));
  assert.ok(edges.length >= 3, JSON.stringify(edges));
  for (const [name, edge] of edges) assert.equal(edge, "1px", name);
});

test("the ring round a quiet button stays inside the block", { skip }, async () => {
  for (const code of ["en", "he"]) {
    const page = await openBlock("block=waiting");
    await page.click("#show-waiting");
    if (code !== "en") {
      await invoke(page, "set_language", { code });
      await page.waitForFunction(() => document.documentElement.dir === "rtl");
    }
    const room = await page.evaluate(() => {
      document.querySelector("#act").hidden = true;
      document.querySelector("#show-all-row").hidden = false;
      document.querySelector("#show-all").textContent = "All";
      const panel = document.querySelector("#panel").getBoundingClientRect();
      return ["#later", "#show-all"].map((name) => {
        const box = document.querySelector(name).getBoundingClientRect();
        return document.documentElement.dir === "rtl" ? panel.right - box.right : box.left - panel.left;
      });
    });
    for (const space of room) assert.ok(space >= 5, `${code}: ${space} px for a ring of 5`);
  }
});

test("the block puts the words where they were meant to go, and says so", { skip }, async () => {
  const page = await openBlock("block=waiting");
  await page.click("#act");
  assert.equal(await asked(page, "take_block_act"), 1);
  await page.waitForSelector("#caps:not([hidden])");
  assert.ok(await page.isHidden("#panel"));
  assert.ok((await page.textContent("#word")).trim());
});

test("a smaller block is the reeds alone, and grows for whatever has to be read", { skip }, async () => {
  const shown = (page) => page.$$eval("#caps > :not([hidden])", (parts) => parts.filter((part) => part.checkVisibility({ visibilityProperty: true })).map((part) => part.id));
  const large = async (page, part = "#caps") => page.$eval(part, (node) => [node.offsetWidth, node.offsetHeight]);
  const normal = await openBlock("block=recording");
  const label = await normal.getAttribute("#caps", "aria-label");
  assert.deepEqual(await shown(normal), ["reeds", "word"]);

  for (const [size, box, whenFree] of [["small", [84, 32], ["reeds", "ends"]], ["tiny", [44, 18], ["reeds"]]]) {
    const page = await openBlock(`block=recording&size=${size}`);
    assert.deepEqual([await shown(page), await large(page)], [["reeds"], box]);
    assert.equal(await page.getAttribute("#caps", "aria-label"), label, "who listens to the screen hears the same");
    await emit(page, "take-block", { kind: "take", mark: "handsFree", elapsedMs: 0, key: "rightControl", size });
    assert.deepEqual(await shown(page), whenFree);
    await emit(page, "take-block", { kind: "take", mark: "working", elapsedMs: 0, size });
    assert.deepEqual([await shown(page), await large(page)], [["reeds"], box]);
    await emit(page, "take-block", { kind: "ending", ending: "voiceLocked", size });
    assert.deepEqual(await shown(page), ["need", "word"]);
    assert.ok((await large(page))[1] >= 44, "a notice is as large as ever");
    await emit(page, "take-block", { kind: "take", mark: "recording", elapsedMs: 0, size });
    assert.deepEqual(await large(page), box);
  }
});

test("a sample shows the size that was chosen, and no open microphone", { skip }, async () => {
  // The sun and the red of the reeds say that the microphone is open.
  const isRed = (page) => page.$eval("#reeds", (canvas) => {
    const copy = Object.assign(document.createElement("canvas"), { width: canvas.width, height: canvas.height }).getContext("2d", { willReadFrequently: true });
    copy.drawImage(canvas, 0, 0);
    const { data } = copy.getImageData(0, 0, canvas.width, canvas.height);
    for (let at = 0; at < data.length; at += 4) if (data[at + 3] > 60 && data[at] > data[at + 1] + 60) return true;
    return false;
  });
  for (const size of ["normal", "small", "tiny"]) {
    const page = await openBlock(`block=sample&size=${size}`, { reducedMotion: "reduce" });
    await page.waitForTimeout(100);
    assert.equal(await page.isVisible("#word"), size === "normal");
    assert.equal(await isRed(page), false, size);
    await emit(page, "take-block", { kind: "take", mark: "recording", elapsedMs: 0, size });
    await page.waitForTimeout(100);
    assert.equal(await isRed(page), true, size);
  }
});

test("without a word beside them the lines of writing can be seen", { skip }, async () => {
  const darkest = (page) => page.$eval("#reeds", (canvas) => {
    const copy = Object.assign(document.createElement("canvas"), { width: canvas.width, height: canvas.height }).getContext("2d", { willReadFrequently: true });
    copy.drawImage(canvas, 0, 0);
    const { data } = copy.getImageData(0, 0, canvas.width, canvas.height);
    let most = 0;
    for (let at = 3; at < data.length; at += 4) most = Math.max(most, data[at] / 255);
    return Math.round(most * 10) / 10;
  });
  for (const [size, ink] of [["normal", 0.1], ["small", 0.5], ["tiny", 0.5]]) {
    const page = await openBlock(`block=recording&size=${size}`, { reducedMotion: "reduce" });
    await emit(page, "take-block", { kind: "take", mark: "working", elapsedMs: 0, size });
    await page.waitForTimeout(100);
    assert.equal(await darkest(page), ink, size);
  }
});

test("nothing of a dictation runs on in the block once it is over", { skip }, async () => {
  const page = await openBlock("block=recording", { before: counts });
  await page.waitForFunction(() => document.querySelector("#clock").textContent.startsWith("0:0"));
  await emit(page, "take-block", { kind: "hidden" });
  await page.waitForTimeout(1500);
  const { pictures, changes, moves } = await doings(page);
  assert.deepEqual({ pictures, changes, moves }, { pictures: 0, changes: 0, moves: 0 });
});
