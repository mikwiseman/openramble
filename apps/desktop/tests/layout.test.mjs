// Every page of the window in every language, at the smallest size, at the
// first one and with larger text: no word is cut, covered or written over
// another.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/layout.test.mjs
//
// It is measured, not compared with a picture: each line of text has a box,
// and that box has to be inside whatever clips it and clear of its neighbours.
// The languages are those that have a table when it runs. Without Playwright
// it is skipped; CHROMIUM names another browser. ONLY=settings reads only the
// places with that name, while something is repaired.

import assert from "node:assert/strict";
import { readdirSync } from "node:fs";
import { availableParallelism } from "node:os";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { theBrowser } from "./browser.mjs";
import { invoke, PAGES, STATES } from "./places.mjs";

const { open, openBlock, skip } = theBrowser();
const tables = fileURLToPath(new URL("../src-tauri/l10n", import.meta.url));
const LANGUAGES = readdirSync(tables).filter((name) => /^[a-z]{2}\.json$/.test(name)).map((name) => name.slice(0, 2));
/** The smallest window and the first one. */
const SIZES = [[620, 560], [1080, 760]];
/** Long words, other letters, and the other direction, for text at one and a half times its size. */
const LARGE = ["de", "el", "he", "ru"];
/** What fits the smallest window fits the larger one: there the many states are read in these languages only. FULL=1 reads all. */
const ENOUGH = [...LARGE, "en", "fr"];

/** Runs in the page: what is wrong with the text on it, in words. */
function troubles() {
  const found = new Set();
  // Where everything comes to rest, not what it passes on the way.
  for (const move of document.getAnimations()) {
    if (Number.isFinite(move.effect?.getComputedTiming().endTime)) move.finish();
  }
  const short = (text) => JSON.stringify(text.trim().slice(0, 48));
  const name = (node) => (node.id ? `#${node.id}` : `${node.localName}.${[...node.classList].join(".")}`);
  const shortens = (node) => {
    const style = getComputedStyle(node);
    return style.webkitLineClamp !== "none" || style.textOverflow === "ellipsis";
  };
  /** What a person said or named may be as long as it likes; its end is not always shown. */
  const isOwn = (node) => Boolean(node.closest("[dir=auto]"));
  const isLarge = document.documentElement.style.fontSize !== "";
  const shown = (node) => node.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  const scrolls = (style) => ["auto", "scroll"].includes(style.overflowY);
  /** What is seen of a line that its box shortens. Of what is being said only the last lines stand there. */
  function seen(box, owner) {
    for (let clip = owner; clip && clip !== document.body; clip = clip.parentElement) {
      if (scrolls(getComputedStyle(clip))) return box;
      if (shortens(clip) || (isOwn(owner) && getComputedStyle(clip).overflowY === "hidden")) return within(box, clip);
    }
    return box;
  }
  function within(box, clip) {
    const edge = clip.getBoundingClientRect();
    const [left, right] = [Math.max(box.left, edge.left), Math.min(box.right, edge.right)];
    const [top, bottom] = [Math.max(box.top, edge.top), Math.min(box.bottom, edge.bottom)];
    return new DOMRect(left, top, Math.max(0, right - left), Math.max(0, bottom - top));
  }
  /** What is seen of it where it is scrolled to now. */
  function inSight(box, owner) {
    for (let clip = owner; clip && clip !== document.body; clip = clip.parentElement) if (scrolls(getComputedStyle(clip))) return within(box, clip);
    return box;
  }

  const lines = [];
  // Behind an open menu nothing is read, and neither is a page under the list.
  const walk = document.createTreeWalker(document.querySelector(".menu") ?? document.body, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const text = walk.currentNode;
    const owner = text.parentElement;
    if (!text.data.trim() || owner.closest("script, style, textarea, noscript, [inert], .is-only-heard") || !shown(owner)) continue;
    const range = document.createRange();
    range.selectNodeContents(text);
    [...range.getClientRects()].forEach((whole, at) => {
      const box = seen(whole, owner);
      if (box.width > 1 && box.height > 1) lines.push({ text: text.data, owner, box, range, at });
    });
  }

  for (const { text, owner, box } of lines) {
    if (box.left < -1 || box.right > innerWidth + 1) found.add(`${name(owner)} ${short(text)} is outside the window`);
    const hang = getComputedStyle(owner).whiteSpace.startsWith("pre") ? 8 : 1; // the space at the end of a line may stand beyond it
    let isReached = false; // what goes out above or below a list is reached by scrolling it
    for (let clip = owner; clip && clip !== document.body; clip = clip.parentElement) {
      const style = getComputedStyle(clip);
      const edge = clip.getBoundingClientRect();
      if (shortens(clip)) {
        // A word of the interface is never shortened, but in the rows of the
        // list, which are as high as one line: where the pointer says all of
        // it, or for larger text.
        if (clip.closest(".row, .find") && (isLarge || clip.title === clip.textContent)) break;
        if (clip.scrollWidth > clip.clientWidth + 1 && !isOwn(owner)) found.add(`${name(clip)} ${short(text)} is shortened`);
        break;
      }
      const isClipped = style.contain !== "none" && /strict|content|paint/.test(style.contain);
      if ((isClipped || style.overflowX !== "visible") && (box.left < edge.left - hang || box.right > edge.right + hang)) found.add(`${name(owner)} ${short(text)} is cut by ${name(clip)}`);
      isReached ||= scrolls(style);
      if (!isReached && (isClipped || style.overflowY !== "visible") && (box.top < edge.top - 2 || box.bottom > edge.bottom + 2)) found.add(`${name(owner)} ${short(text)} is cut by ${name(clip)}`);
      // A button's word stays off its edge.
      if (clip.matches("button, .cap, kbd") && parseFloat(style.paddingInlineStart) > 0 && (box.left < edge.left + 1 || box.right > edge.right - 1)) found.add(`${name(clip)} ${short(text)} reaches the edge`);
      if (style.position === "fixed") break;
    }
  }

  // A word of the interface is never broken inside, but a path and what a person wrote may be.
  for (const { text, owner, range, at } of lines) {
    if (at !== 1 || isOwn(owner) || owner.closest(".path")) continue; // it has a second line
    const word = document.createRange();
    for (const { 0: letters, index } of text.matchAll(/[\p{L}\p{M}\p{N}’']+/gu)) {
      word.setStart(range.startContainer, index);
      word.setEnd(range.startContainer, index + letters.length);
      const [first, ...more] = [...word.getClientRects()].filter(({ width }) => width > 0);
      if (more.some(({ top }) => Math.abs(top - first.top) > 2)) found.add(`${name(owner)} ${short(letters)} is broken inside`);
    }
  }

  /** What a click on a text, at its ends or between them, meets instead of it. */
  function over(box, owner) {
    const y = box.top + box.height / 2;
    const steps = Math.max(2, Math.ceil(box.width / 40));
    owner.style.pointerEvents = "auto"; // also a line that lets a click through
    const met = Array.from({ length: steps + 1 }, (_, at) => document.elementFromPoint(box.left + 2 + ((box.width - 4) * at) / steps, y));
    owner.style.pointerEvents = "";
    return met.find((top) => top && !top.contains(owner) && !owner.contains(top) && getComputedStyle(top).opacity !== "0");
  }
  const sights = lines.map((line) => ({ ...line, box: inSight(line.box, line.owner) }));
  for (let i = 0; i < sights.length; i += 1) {
    for (let j = i + 1; j < sights.length; j += 1) {
      const a = sights[i], b = sights[j];
      if (a.range === b.range) continue;
      const wide = Math.min(a.box.right, b.box.right) - Math.max(a.box.left, b.box.left);
      const high = Math.min(a.box.bottom, b.box.bottom) - Math.max(a.box.top, b.box.top);
      if (wide > 1 && high > 5 && [a, b].every(({ box, owner }) => !over(box, owner))) found.add(`${name(a.owner)} ${short(a.text)} is over ${name(b.owner)} ${short(b.text)}`);
    }
  }

  // The Record button stands over a page, and the end of a page may be below
  // the window. Every line has to come clear of both when it is scrolled to.
  const moved = new Map();
  /** What hides a line that is on the screen now, or `null`. */
  const hides = ({ range, at, owner }) => {
    if (!owner.isConnected) return null; // the list draws only the rows that are seen
    const box = seen(range.getClientRects()[at], owner);
    if (box.top < 0 || box.bottom > innerHeight) return "the end of the window";
    const top = over(box, owner);
    // What the app tells for a moment stands over the page and can be put away.
    return top && !top.closest(".record-note") ? name(top) : null;
  };
  for (const line of lines) {
    if (!hides(line)) continue;
    for (let host = line.owner; host && host !== document.body; host = host.parentElement) {
      if (!scrolls(getComputedStyle(host))) continue;
      if (!moved.has(host)) moved.set(host, host.scrollTop);
      const [box, room] = [line.range.getClientRects()[line.at], host.getBoundingClientRect()];
      host.scrollTop += box.top + box.height / 2 - room.top - room.height / 2;
    }
    const still = hides(line);
    if (still) found.add(`${name(line.owner)} ${short(line.text)} stays covered by ${still}`);
  }
  for (const [host, top] of moved) host.scrollTop = top;

  // A field shows an example without the end of it.
  const pen = document.createElement("canvas").getContext("2d");
  for (const field of document.querySelectorAll("input:not([type=checkbox])")) {
    if (!shown(field) || field.closest("[inert]") || field.value) continue;
    const style = getComputedStyle(field);
    pen.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
    const room = field.clientWidth - parseFloat(style.paddingInlineStart) - parseFloat(style.paddingInlineEnd);
    const over = Math.ceil(pen.measureText(field.placeholder).width - room);
    if (over > 1) found.add(`${name(field)} ${short(field.placeholder)} does not fit by ${over}`);
  }
  for (const box of [document.documentElement, ...document.querySelectorAll(".page, .scroller, .list, .menu, .live-words")]) {
    if (shown(box) && box.scrollWidth > box.clientWidth + 1) found.add(`${name(box)} scrolls sideways by ${box.scrollWidth - box.clientWidth}`);
  }
  return [...found];
}

// The block beside the text while a dictation runs, in all it can say. The app gives it the room it asks for.
const BLOCKS = ["handsFree", "handsFree&size=small", "sample", "copied", "kept", "voiceLocked", "voiceLockedHeld", "failed", "failedHeld", "nothingToInsert", "nothingRecognized", "nothingRecognizedHeld",
  "onlySilence", "tooShort", "missingWords", "truncated", "noMicrophone", "microphonePermission", "waiting", "waitingLong", "waitingCopied", "waitingUnkept", "hebrew", "hebrewRetry", "waitingHebrew"].map((block) => ({ name: `block: ${block}`, query: `block=${block}`, isBlock: true }));

async function look({ name, query, go, again, isPage, isBlock }) {
  const wrong = [];
  const page = await (isBlock ? openBlock : open)(query, { reducedMotion: "reduce" });
  page.setDefaultTimeout(8000);
  const settled = () => page.evaluate(async () => {
    for (let frame = 0; frame < 2; frame += 1) await new Promise(requestAnimationFrame);
  });
  async function read(where) {
    await settled();
    if (again) await again(page);
    let found = await page.evaluate(troubles);
    // On a busy computer something can still be on its way to its place.
    for (let more = 0; found.length && more < 3; more += 1) {
      await page.waitForTimeout(200);
      found = await page.evaluate(troubles);
    }
    for (const line of found) wrong.push(`${name}, ${where}: ${line}`);
    if (again) await page.keyboard.press("Escape");
  }
  try {
    await go?.(page);
    await page.evaluate(() => document.fonts.ready);
    for (const language of LANGUAGES) {
      await invoke(page, "set_language", { code: language });
      if (isBlock) {
        await read(language);
        continue;
      }
      for (const [width, height] of SIZES) {
        if (width > SIZES[0][0] && !isPage && !ENOUGH.includes(language) && !process.env.FULL) continue;
        await page.setViewportSize({ width, height });
        await read(`${language}, ${width}x${height}`);
        if (!LARGE.includes(language)) continue;
        await page.evaluate(() => (document.documentElement.style.fontSize = "150%"));
        await read(`${language}, ${width}x${height}, large text`);
        await page.evaluate(() => (document.documentElement.style.fontSize = ""));
      }
    }
  } catch (error) {
    wrong.push(`${name}: ${error.message}`);
  }
  await page.context().close();
  return wrong;
}

test("no text is cut, covered or written over another, in any language", { skip }, async () => {
  const only = process.env.ONLY;
  const queue = [...PAGES.map((page) => ({ ...page, isPage: true })), ...STATES, ...BLOCKS].filter(({ name }) => !only || name.includes(only));
  const wrong = [];
  await Promise.all(Array.from({ length: Math.max(2, availableParallelism()) }, async () => {
    for (let next = queue.shift(); next; next = queue.shift()) wrong.push(...(await look(next)));
  }));
  assert.deepEqual(wrong, []);
});
