// Every screen of the app in every language, at the widths a window has: no
// text is cut, covered or written over another.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/layout.test.mjs
//
// It is measured, not compared with a picture: each line of text has a box,
// and that box has to be inside whatever clips it and clear of its neighbours.
// Without Playwright it is skipped; CHROMIUM names another browser.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readdirSync } from "node:fs";
import { createRequire } from "node:module";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";

let chromium;
try {
  ({ chromium } = createRequire(import.meta.url)("playwright"));
} catch {
  // no browser here
}
const skip = chromium ? false : "Playwright is not installed";
const tables = fileURLToPath(new URL("../src-tauri/l10n", import.meta.url));
const languages = readdirSync(tables).filter((name) => /^[a-z]{2}\.json$/.test(name)).map((name) => name.slice(0, 2));
// The smallest window, the first one, and a large one.
const sizes = [[520, 480], [800, 590], [1100, 800]];
const sizesOf = (address) => {
  if (address.startsWith("take")) return [sizes[0]]; // the app gives the block the room it asks for
  // The first run has a foot that stays, and more words than the other pages.
  return /^(first|started)/.test(address) ? [[520, 590], ...sizes] : sizes;
};

let server, home, browser;
before(async () => {
  if (skip) return;
  const port = 40000 + (process.pid % 20000);
  server = spawn(process.execPath, [fileURLToPath(new URL("./preview.mjs", import.meta.url)), String(port)], { stdio: ["ignore", "pipe", "inherit"] });
  await new Promise((ready, failed) => {
    server.stdout.once("data", ready);
    server.once("exit", () => failed(new Error("preview.mjs did not start")));
  });
  home = `http://localhost:${port}`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
});
after(async () => {
  await browser?.close();
  server?.kill();
});

/** Runs in the page: what is wrong with the text on it, in words. */
function troubles() {
  const found = new Set();
  // Where everything comes to rest, not what it passes on the way.
  for (const move of document.getAnimations()) {
    if (Number.isFinite(move.effect?.getComputedTiming().endTime)) move.finish();
  }
  const short = (text) => JSON.stringify(text.trim().slice(0, 48));
  const name = (node) => (node.id ? `#${node.id}` : `${node.tagName.toLowerCase()}.${[...node.classList].join(".")}`);
  // What the person said may be as long as it likes; two lines of it, or an
  // ellipsis, are meant.
  const shortened = (node) => {
    const style = getComputedStyle(node);
    return style.webkitLineClamp !== "none" || style.textOverflow === "ellipsis";
  };
  // What the person's pointer or keyboard brings, beside what is there without.
  const shown = (node) => node.checkVisibility({ opacityProperty: true, visibilityProperty: true });

  const lines = [];
  // Behind an open dialog nothing is read.
  const walk = document.createTreeWalker(document.querySelector("dialog[open]") ?? document.body, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const text = walk.currentNode;
    const owner = text.parentElement;
    if (!text.data.trim() || owner.closest("script, style, select, textarea, noscript") || !shown(owner)) continue;
    const range = document.createRange();
    range.selectNodeContents(text);
    for (const box of range.getClientRects()) if (box.width > 1 && box.height > 1) lines.push({ text: text.data, owner, box });
  }

  for (const { text, owner, box } of lines) {
    if (box.left < -1 || box.right > innerWidth + 1) found.add(`${name(owner)} ${short(text)} is outside the window`);
    const hang = getComputedStyle(owner).whiteSpace === "pre-wrap" ? 8 : 1; // the space at the end of a line may stand beyond it
    let scrolls = false; // what goes out above or below a list is reached by scrolling it
    for (let clip = owner; clip && clip !== document.body; clip = clip.parentElement) {
      const style = getComputedStyle(clip);
      const edge = clip.getBoundingClientRect();
      if (shortened(clip)) {
        // An interface word is never shortened.
        if (style.textOverflow === "ellipsis" && clip.scrollWidth > clip.clientWidth + 1 && clip.matches("[data-label], [data-say], button, button *")) {
          found.add(`${name(clip)} ${short(text)} is shortened`);
        }
        break;
      }
      if (style.overflowX !== "visible" && (box.left < edge.left - hang || box.right > edge.right + hang)) found.add(`${name(owner)} ${short(text)} is cut by ${name(clip)}`);
      scrolls ||= ["auto", "scroll"].includes(style.overflowY);
      if (!scrolls && style.overflowY !== "visible" && (box.top < edge.top - 2 || box.bottom > edge.bottom + 2)) found.add(`${name(owner)} ${short(text)} is cut by ${name(clip)}`);
      // A button's word stays off its edge.
      if (clip.matches("button, .key") && parseFloat(style.paddingInlineStart) > 0) {
        const room = clip.matches(".rail-btn") ? 7 : 1;
        if (box.left < edge.left + room || box.right > edge.right - room) found.add(`${name(clip)} ${short(text)} reaches the edge`);
      }
      if (style.position === "fixed") break;
    }
  }

  for (let i = 0; i < lines.length; i += 1) {
    for (let j = i + 1; j < lines.length; j += 1) {
      const a = lines[i], b = lines[j];
      if (a.text === b.text && a.owner === b.owner) continue;
      const wide = Math.min(a.box.right, b.box.right) - Math.max(a.box.left, b.box.left);
      const high = Math.min(a.box.bottom, b.box.bottom) - Math.max(a.box.top, b.box.top);
      if (wide > 1 && high > 5) {
        const covered = [a, b].every(({ box, owner }) => clear(box, owner));
        if (covered) found.add(`${name(a.owner)} ${short(a.text)} is over ${name(b.owner)} ${short(b.text)}`);
      }
    }
  }

  /** Whether the text is what a click at both its ends and its middle meets. */
  function clear(box, owner) {
    const y = box.top + box.height / 2;
    return [box.left + 2, box.left + box.width / 2, box.right - 2].every((x) => {
      const top = document.elementFromPoint(x, y);
      // A list lies unseen over its own word, to be pressed there.
      return !top || top.contains(owner) || owner.contains(top) || getComputedStyle(owner).pointerEvents === "none" || getComputedStyle(top).opacity === "0";
    });
  }
  const scroller = document.getElementById("content-scroll") ?? document.scrollingElement;
  const from = scroller.scrollTop;
  for (const { text, owner } of lines) {
    if (shortenedAbove(owner)) continue;
    const range = document.createRange();
    const node = [...owner.childNodes].find((child) => child.nodeType === Node.TEXT_NODE && child.data === text);
    range.selectNodeContents(node);
    const now = () => [...range.getClientRects()].filter((box) => box.width > 1);
    // Under the foot of the page without a word that there is more.
    if (now().some((box) => box.top >= 0 && box.bottom <= innerHeight && !clear(box, owner))) {
      found.add(`${name(owner)} ${short(text)} is covered`);
      continue;
    }
    const free = () => now().every((box) => box.top >= 0 && box.bottom <= innerHeight && clear(box, owner));
    if (free()) continue;
    // Below the fold, or under the foot of the page: it has to come clear.
    owner.scrollIntoView({ block: "center", behavior: "instant" });
    if (!free()) found.add(`${name(owner)} ${short(text)} stays covered`);
    scroller.scrollTop = from;
  }
  function shortenedAbove(node) {
    for (let up = node; up; up = up.parentElement) if (shortened(up)) return true;
    return false;
  }

  // A list or a field shows its words without the end of them.
  const pen = document.createElement("canvas").getContext("2d");
  for (const field of document.querySelectorAll("select, input:not([type=checkbox])")) {
    if (!shown(field)) continue;
    const style = getComputedStyle(field);
    pen.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
    const words = field.tagName === "SELECT" ? field.selectedOptions[0]?.textContent ?? "" : field.placeholder;
    const edges = [style.paddingInlineStart, style.paddingInlineEnd, style.borderInlineStartWidth, style.borderInlineEndWidth];
    const room = edges.reduce((left, edge) => left - parseFloat(edge), field.getBoundingClientRect().width);
    if (pen.measureText(words).width > room + 1) found.add(`${name(field)} ${short(words)} does not fit by ${Math.ceil(pen.measureText(words).width - room)}`);
  }
  for (const box of [scroller, document.documentElement]) {
    if (box.scrollWidth > box.clientWidth + 1) found.add(`${name(box)} scrolls sideways by ${box.scrollWidth - box.clientWidth}`);
  }
  return [...found];
}

const settings = (page) => async (tab) => {
  await page.click("#nav-settings");
  await page.click(`#tab-settings-${tab}`);
};
const recording = async (page) => {
  await page.click("#nav-history");
  await page.locator(".meeting-head").first().click();
};
const numbers = async (page) => {
  await page.click("#nav-history");
  await page.click("#open-numbers");
};
const tryIt = async (page) => {
  await page.click("#welcome-start");
  await page.click("#wizard-voice-skip");
};
const tab = (name) => (page) => settings(page)(name);
// name, address, and what to press before looking
const screens = [
  ["welcome", "first=1"],
  ["welcome, downloading", "first=1&stall=1", (page) => page.click("#welcome-start")],
  ["the voice step", "first=1&stall=1", async (page) => {
    await page.click("#welcome-start");
    await page.waitForSelector("#teach-start");
  }],
  ["the voice step, a damaged model", "started=1&model=damaged"],
  ["the first dictation", "first=1&model=ready&voicelock=on", tryIt],
  ["the first dictation, no key", "first=1&nokey=1&platform=&stall=1&notices=notice.slowProcessor", tryIt],
  ["dictate", "model=ready&voicelock=on"],
  ["dictate, notices", "model=ready&notices=notice.clipboardOnly,notice.slowProcessor,notice.keyStopped&microphone=off"],
  ["dictate, recording", "model=ready", async (page) => {
    await page.focus("#take-record");
    await page.keyboard.press("Enter");
  }],
  ["history", "model=ready&failed=1&never=1&window=20", (page) => page.click("#nav-history")],
  ["history, empty", "model=ready&empty=1", (page) => page.click("#nav-history")],
  ["history, a damaged file", "model=ready&notices=notice.historyDamaged", (page) => page.click("#nav-history")],
  ["the numbers", "model=ready", numbers],
  ["the picture of a year", "model=ready&broken=1", async (page) => {
    await numbers(page);
    await page.click('[data-part="year"]');
    await page.click('[data-part="save"]');
    await page.waitForSelector('[data-part="unsaved"]');
  }],
  ["history, open recording", "model=ready", recording],
  ["history, failed recording", "model=ready&recording=failed", recording],
  ["history, partial recording", "model=ready&recording=partial", recording],
  ["history, waiting recording", "nokey=1&recording=waitingForModel", recording],
  ["settings, dictation", "model=ready&platform=&notray=1", tab("dictation")],
  ["settings, dictation on Windows", "model=ready&refuse=1", async (page) => {
    await tab("dictation")(page);
    await page.click("#start-at-login");
  }],
  ["settings, Voice Lock", "model=ready", tab("voiceLock")],
  ["settings, Voice Lock on", "model=ready&voicelock=on", tab("voiceLock")],
  ["settings, Voice Lock unreadable", "model=ready&voicelock=unreadable", tab("voiceLock")],
  ["settings, dictionary", "model=ready&devices=known", tab("dictionary")],
  ["settings, damaged files", "model=ready&notices=notice.settingsDamaged,notice.dictionaryDamaged,notice.devicesDamaged", tab("dictionary")],
  ["settings, adding a device", "model=ready&devices=comparing", tab("dictionary")],
  ["settings, a device that is lost", "model=ready&devices=lost", tab("dictionary")],
  ["settings, history", "model=ready", tab("history")],
  ["settings, about", "nokey=1&model=damaged&platform=", tab("about")],
  ["settings, about, downloading", "nokey=1&stall=1", async (page) => {
    await tab("about")(page);
    await page.click("#install");
  }],
  ["guide", "model=ready", async (page) => {
    await tab("about")(page);
    await page.click("#open-guide");
  }],
  // The block beside the text while a dictation runs, in all it can say.
  ...["handsFree", "copied", "kept", "voiceLocked", "voiceLockedHeld", "failed", "failedHeld", "nothingToInsert", "nothingRecognized", "nothingRecognizedHeld",
    "onlySilence", "truncated", "noMicrophone", "microphonePermission", "waiting", "waitingCopied", "waitingUnkept"].map((block) => [`block: ${block}`, `take.html?block=${block}`]),
];

async function look(names, address, press) {
  const context = await browser.newContext({ viewport: { width: 800, height: 700 }, reducedMotion: "reduce" });
  const page = await context.newPage();
  const wrong = [];
  try {
    await page.goto(`${home}/${address.includes(".html") ? address : `index.html?platform=win11&${address}`}`);
    await page.evaluate(() => document.fonts.ready);
    if (press) await press(page);
    await page.waitForTimeout(250);
    for (const language of languages) {
      await page.evaluate(async (code) => {
        await window.__TAURI__.core.invoke("set_language", { code });
        await document.fonts.ready;
        for (let frame = 0; frame < 2; frame += 1) await new Promise(requestAnimationFrame);
      }, language);
      for (const [width, height] of sizesOf(address)) {
        await page.setViewportSize({ width, height });
        for (const line of await page.evaluate(troubles)) wrong.push(`${names}, ${language}, ${width}x${height}: ${line}`);
      }
    }
  } catch (error) {
    wrong.push(`${names}: ${error.message}`);
  }
  await context.close();
  return wrong;
}

test("no text is cut, covered or written over another, in any language", { skip }, async () => {
  const queue = [...screens];
  const wrong = [];
  await Promise.all([1, 2, 3, 4].map(async () => {
    for (let next = queue.shift(); next; next = queue.shift()) wrong.push(...(await look(...next)));
  }));
  assert.deepEqual(wrong, []);
});
