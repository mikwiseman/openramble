// The frame of the window: the list, the search, Record, and the keys.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/frame.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, openRow, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const texts = (page, selector) => page.$$eval(selector, (all) => all.map((one) => one.textContent));
const phase = (page, name) => page.waitForSelector(`.record[data-phase="${name}"]`);

test("years of dictations are a screenful of rows", { skip }, async () => {
  const page = await open("model=ready&many=3000&recordings=5");
  assert.ok((await page.$$(".row")).length < 30);
  await page.$eval(".list", (list) => (list.scrollTop = list.scrollHeight / 2));
  await page.waitForFunction(() => document.querySelectorAll(".row").length && ![...document.querySelectorAll(".row")].some((row) => row.dataset.id === "take-3"));
  assert.ok((await page.$$(".row")).length < 30);
  await page.focus(".list");
  await page.keyboard.press("End");
  await page.waitForSelector('.row[data-id="old-2999"][aria-selected="true"]');
  assert.equal(await page.getAttribute(".list", "aria-activedescendant"), "row-old-2999");
});

test("a click opens a row, and with Control or Shift several", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await page.click('.row[data-id="take-1"]', { modifiers: ["Shift"] });
  await isOn(page, "chosen");
  assert.equal((await page.$$('.row[aria-selected="true"]')).length, 3);
  await page.click('.row[data-id="take-2"]', { modifiers: ["Control"] });
  assert.equal((await page.$$('.row[aria-selected="true"]')).length, 2);
});

test("the arrows walk the list, and from its top they go to the search", { skip }, async () => {
  const page = await open("model=ready");
  await page.focus(".list");
  await page.keyboard.press("ArrowDown");
  await page.waitForSelector('.row[data-id="take-3"][aria-selected="true"]');
  await page.keyboard.press("ArrowDown");
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]');
  await page.keyboard.press("Shift+ArrowDown");
  await isOn(page, "chosen");
  await page.keyboard.press("Home");
  await page.keyboard.press("ArrowUp");
  assert.equal(await page.evaluate(() => document.activeElement.id), "search");
});

test("Control does not stop the keys that walk the list, and with Shift they choose as far as they go", { skip }, async () => {
  const page = await open("model=ready");
  const last = '.row[data-id="6F9619FF-8B86-4011-B42D-00C04FC964FF"][aria-selected="true"]';
  const chosen = () => page.$$eval('.row[aria-selected="true"]', (all) => all.map((one) => one.dataset.id));
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Control+End");
  await page.waitForSelector(last, { timeout: 3000 });
  await page.keyboard.press("Control+Home");
  await page.waitForSelector('.row[data-id="take-3"][aria-selected="true"]', { timeout: 3000 });
  await page.keyboard.press("Control+ArrowDown");
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]', { timeout: 3000 });
  await page.keyboard.press("Control+Shift+End");
  await page.waitForSelector(last, { timeout: 3000 });
  assert.deepEqual(await chosen(), ["take-2", "take-1", "6F9619FF-8B86-4011-B42D-00C04FC964FF"]);
});

test("what was deleted can come back, and is chosen again", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Delete");
  // What stood after it takes its place.
  await page.waitForSelector('.row[data-id="take-1"][aria-selected="true"]');
  assert.equal(await page.$('.row[data-id="take-2"]'), null);
  assert.match(await page.textContent(".record-note"), /Deleted\./);
  await page.click(does("undo"));
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]');
  assert.equal(await page.$(".record-note"), null);
  await page.keyboard.press("Control+a");
  await page.focus(".list");
  await page.keyboard.press("Control+a");
  await page.keyboard.press("Delete");
  await isOn(page, "home");
  await page.waitForSelector(".nothing");
  await page.keyboard.press("Control+z");
  await isOn(page, "chosen");
});

test("a delete that fails says so, and the row stays", { skip }, async () => {
  const page = await open("model=ready&broken=1");
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Delete");
  await page.waitForSelector(".record-note.is-problem");
  assert.ok(await page.$('.row[data-id="take-2"]'));
});

test("a search finds words, settings and the dictionary, wherever one is", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("scope-recordings"));
  await page.keyboard.press("Control+f");
  await page.keyboard.type("contract");
  await page.waitForFunction(() => [...document.querySelectorAll(".row mark")].some((mark) => mark.textContent.toLowerCase() === "contract"));
  assert.equal(await page.getAttribute(does("scope-all"), "aria-pressed"), "true");
  await page.fill("#search", "sentry");
  await page.waitForFunction(() => document.querySelector(".find")?.textContent.includes("Sentry"));
  await page.fill("#search", "keep");
  await page.waitForFunction(() => document.querySelector(".find")?.textContent.includes("Keep my dictations"));
  // One heading stands over them, also while the answer to more letters is on its way.
  await page.fill("#search", "keep m");
  assert.deepEqual(await page.$$eval(".heading", (all) => all.map((one) => one.textContent).filter((text) => text === "Settings and dictionary")), ["Settings and dictionary"]);
  await page.keyboard.press("Enter");
  await isOn(page, "settings");
  await page.focus("#search");
  await page.fill("#search", "zzzz");
  await page.waitForFunction(() => document.querySelector(".nothing")?.textContent === "Nothing found.");
  await page.keyboard.press("Escape");
  assert.equal(await page.inputValue("#search"), "");
});

test("Record starts, pauses, goes on and keeps what was said", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record"));
  await phase(page, "live");
  await isOn(page, "live");
  await page.waitForFunction(() => document.querySelector(".record-word").textContent === "0:01");
  await page.click(does("pause"));
  await phase(page, "paused");
  const stood = await page.textContent(".record-word");
  await page.waitForTimeout(600);
  assert.equal(await page.textContent(".record-word"), stood);
  await page.click(does("pause"));
  await phase(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");
  await isOn(page, "dictation");
  assert.equal((await page.$$('.row[data-id^="take-"]')).length, 4);
});

test("Record that is held records while it is held", { skip }, async () => {
  const page = await open("model=ready");
  await page.hover(does("record"));
  await page.mouse.down();
  await phase(page, "live");
  await page.waitForTimeout(500);
  await page.mouse.up();
  await phase(page, "paused");
});

test("the computer's sound is asked about once", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await page.waitForSelector(".asks");
  await page.keyboard.press("Escape");
  assert.equal(await page.$(".asks"), null);
  assert.equal(await asked(page, "start_meeting"), 0);
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await page.click(does("yes"));
  await phase(page, "live");
  await page.click(does("flag"));
  await page.click(does("stop"));
  await isOn(page, "recording");
  await page.click(does("record-menu"));
  await page.click(does("record-both"));
  await phase(page, "live");
});

test("a recording that the tray starts is shown, and its end too", { skip }, async () => {
  const page = await open("model=ready");
  await page.evaluate(() => window.__TAURI__.core.invoke("start_meeting", { captureSystem: true }));
  await phase(page, "live");
  await isOn(page, "live");
  await page.evaluate(() => window.__TAURI__.core.invoke("stop_meeting"));
  await phase(page, "idle");
  await isOn(page, "recording");
  await emit(page, "tray-asks", "settings");
  await isOn(page, "settings");
});

test("a recording has a name that is written in its row", { skip }, async () => {
  const page = await open("model=ready&recordings=2");
  await page.click(does("scope-recordings"));
  await openRow(page, "recording-0");
  await page.focus(".list");
  await page.keyboard.press("F2");
  await page.keyboard.type("Plans for the shop");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.querySelector('.row[data-id="recording-0"] .row-head').textContent === "Plans for the shop");
});

test("the window lets go of the microphone when it is closed, and opens on Home", { skip }, async () => {
  const page = await open("model=ready");
  await page.click(does("record"));
  await phase(page, "live");
  await emit(page, "window-hidden", null);
  await emit(page, "window-shown", null);
  await phase(page, "paused");
  await isOn(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");
  await emit(page, "window-hidden", null);
  await emit(page, "window-shown", null);
  await isOn(page, "home");
});

test("in a narrow window the list comes over the page and goes when a row is chosen", { skip }, async () => {
  const page = await open("model=ready", { width: 700, height: 620 });
  assert.equal(await page.isVisible(".side"), false);
  await page.click(does("open-list"));
  await page.waitForSelector(".has-list");
  await openRow(page, "take-2");
  await page.waitForSelector(".window:not(.has-list)");
  await isOn(page, "dictation");
});

/** Sends a key or a click as the web view does, and says whether the page kept it from its own answer. */
const refuses = (page, kind, init, where = "body") =>
  page.evaluate(([kind, init, where]) => {
    const Kind = kind === "contextmenu" ? MouseEvent : KeyboardEvent;
    return !document.querySelector(where).dispatchEvent(new Kind(kind, { bubbles: true, cancelable: true, ...init }));
  }, [kind, init, where]);

test("the keys and the menu of the web view do nothing", { skip }, async () => {
  const page = await open("model=ready");
  for (const init of [
    { key: "F3", code: "F3" },
    { key: "F5", code: "F5" },
    { key: "r", code: "KeyR", ctrlKey: true },
    { key: "к", code: "KeyR", ctrlKey: true },
    { key: "R", code: "KeyR", ctrlKey: true, shiftKey: true },
    { key: "p", code: "KeyP", ctrlKey: true },
    { key: "ArrowLeft", code: "ArrowLeft", altKey: true },
  ]) assert.ok(await refuses(page, "keydown", init), JSON.stringify(init));
  for (const init of [
    { key: "r", code: "KeyR" },
    { key: "ArrowLeft", code: "ArrowLeft" },
    { key: "b", code: "KeyB", ctrlKey: true },
    { key: "a", code: "KeyA", ctrlKey: true },
    { key: "v", code: "KeyV", ctrlKey: true, shiftKey: true },
    { key: "Control", code: "ControlLeft", ctrlKey: true },
  ]) assert.ok(!(await refuses(page, "keydown", init)), JSON.stringify(init));
  assert.ok(await refuses(page, "contextmenu", {}));
  assert.ok(!(await refuses(page, "contextmenu", {}, "#search")), "a field keeps its menu");
});

test("Ctrl+F and Ctrl+K search, on a Russian keyboard too", { skip }, async () => {
  const page = await open("model=ready");
  for (const init of [{ key: "f", code: "KeyF" }, { key: "k", code: "KeyK" }, { key: "а", code: "KeyF" }, { key: "л", code: "KeyK" }, { key: "А", code: "KeyF" }]) {
    await page.click(does("place-settings"));
    assert.ok(await refuses(page, "keydown", { ...init, ctrlKey: true }), "the search of the web view stays closed");
    assert.equal(await page.evaluate(() => document.activeElement.id), "search", JSON.stringify(init));
  }
});

test("while an input method writes, nothing loads the window again and Ctrl+F still searches", { skip }, async () => {
  const page = await open("model=ready");
  const system = await page.context().newCDPSession(page);
  await page.evaluate(() => {
    window.__pressed = [];
    addEventListener("keydown", (event) => event.key !== "Control" && window.__pressed.push(event));
  });
  for (const letter of ["r", "p", "f"]) {
    await page.click(does("place-dictionary"));
    await page.focus(does("said"));
    await system.send("Input.imeSetComposition", { text: "안", selectionStart: 1, selectionEnd: 1 });
    await page.keyboard.press(`Control+${letter}`);
    const pressed = await page.evaluate(() => window.__pressed.splice(0).map(({ key, isComposing, defaultPrevented }) => ({ key, isComposing, defaultPrevented })));
    assert.deepEqual(pressed, [{ key: letter, isComposing: true, defaultPrevented: true }]);
  }
  assert.equal(await page.evaluate(() => document.activeElement.id), "search");
});

test("Russian, German and French layouts match Ctrl+A, Ctrl+C, Ctrl+N and Ctrl+Z without firing on AltGr or swapped keys", { skip }, async () => {
  const page = await open("model=ready");
  // Russian Ctrl+Т (KeyN) starts a recording.
  assert.ok(await refuses(page, "keydown", { key: "т", code: "KeyN", ctrlKey: true }));
  await phase(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");

  // Russian Ctrl+С (KeyC) copies marked words even without a native copy event.
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  await page.evaluate(() => {
    window.__preview.copied = null;
    getSelection().selectAllChildren(document.querySelector(".said p"));
  });
  assert.ok(await refuses(page, "keydown", { key: "с", code: "KeyC", ctrlKey: true }));
  await page.waitForFunction(() => window.__preview.copied?.startsWith("Let’s meet"));
  await page.evaluate(() => getSelection().removeAllRanges());

  // List Ctrl+A follows French A (KeyQ) and Russian Ф (KeyA), never French Ctrl+Q or Windows AltGr.
  await page.focus(".list");
  assert.equal(await refuses(page, "keydown", { key: "q", code: "KeyA", ctrlKey: true }, ".list"), false);
  assert.equal(await refuses(page, "keydown", { key: "ą", code: "KeyA", ctrlKey: true, altKey: true }, ".list"), false);
  assert.equal((await page.$$('.row[aria-selected="true"]')).length, 1);
  assert.equal(await refuses(page, "keydown", { key: "a", code: "KeyQ", ctrlKey: true }, ".list"), true);
  await isOn(page, "chosen");
  await openRow(page, "take-3");
  await page.focus(".list");
  assert.equal(await refuses(page, "keydown", { key: "ф", code: "KeyA", ctrlKey: true }, ".list"), true);
  await isOn(page, "chosen");

  // List undo follows Russian Ctrl+Я (KeyZ) and German Strg+Z (KeyY), never German Strg+Y or French Ctrl+W.
  await openRow(page, "take-2");
  await page.focus(".list");
  await page.keyboard.press("Delete");
  await page.waitForSelector(".record-note");
  assert.equal(await refuses(page, "keydown", { key: "y", code: "KeyZ", ctrlKey: true }), false);
  assert.equal(await refuses(page, "keydown", { key: "w", code: "KeyZ", ctrlKey: true }), false);
  assert.ok(await page.$(".record-note"));
  assert.equal(await refuses(page, "keydown", { key: "я", code: "KeyZ", ctrlKey: true }), true);
  await page.waitForSelector('.row[data-id="take-2"][aria-selected="true"]');
});

test("Ctrl+N starts a recording from any page, and never ends one", { skip }, async () => {
  const page = await open("model=ready");
  for (const from of [does("place-dictionary"), does("place-settings"), '.row[data-id="take-3"]']) {
    await page.click(from);
    await page.keyboard.press("Control+n");
    await phase(page, "live");
    await isOn(page, "live");
    await page.click(does("place-home"));
    await page.keyboard.press("Control+n");
    await isOn(page, "live");
    await page.waitForTimeout(100);
    assert.equal(await page.getAttribute(".record", "data-phase"), "live");
    await page.click(does("stop"));
    await phase(page, "idle");
  }
});

test("the keys wait while something else asks", { skip }, async () => {
  const page = await open("model=ready");
  const isIdle = async (page, where) => {
    await page.keyboard.press("Control+n");
    await page.waitForTimeout(100);
    assert.equal(await asked(page, "library_record"), 0, where);
  };
  await page.click(does("record-menu"));
  await page.waitForSelector(".menu");
  await isIdle(page, "a menu");
  await page.click(does("record-both"));
  await page.waitForSelector(".asks");
  await isIdle(page, "a question");
  const first = await open("first=1&model=ready");
  await isOn(first, "welcome");
  await isIdle(first, "the first run");
  await isOn(first, "welcome");
});

test("a row answers to Ctrl+C and Space", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.focus(".list");
  await page.keyboard.press("Control+c");
  await page.waitForFunction(() => window.__preview.copied?.startsWith("Let’s meet on Wednesday"));
  await page.keyboard.press("Space");
  await page.waitForFunction(() => window.__preview.played?.id === "take-3");
});

test("the Record button stays where it is through a whole recording", { skip }, async () => {
  for (const size of [{ width: 1080, height: 760 }, { width: 620, height: 560 }]) {
    for (const language of ["en", "de"]) {
      const page = await open(`model=ready&language=${language}`, size);
      const places = [];
      const look = async () => places.push(await page.$eval(".record .dot", (dot) => {
        const [box, pill] = [dot.getBoundingClientRect(), dot.closest(".record-pill").getBoundingClientRect()];
        return [Math.round(box.top + box.height / 2), Math.round(document.querySelector(".has-list") ? box.left : pill.right)];
      }));
      await look();
      await page.click(does("record"));
      await phase(page, "live");
      await look();
      await page.click(does("pause"));
      await phase(page, "paused");
      await look();
      await page.click(does("pause"));
      await phase(page, "live");
      await page.click(does("stop"));
      await phase(page, "idle");
      await look();
      for (const side of [0, 1]) {
        const all = places.map((place) => place[side]);
        assert.ok(Math.max(...all) - Math.min(...all) <= 2, `${language} ${size.width}: ${all}`);
      }
    }
  }
});

test("a copy from the tray that failed is said in the window", { skip }, async () => {
  const page = await open("model=ready");
  await emit(page, "tray-problem", { id: "error.copy", with: { detail: "no clipboard" } });
  await page.waitForFunction(() => document.querySelector(".record-note.is-problem")?.textContent.includes("Couldn’t copy the text: no clipboard"));
});

/** Waits until the page has nothing to do. */
const rest = (page) => page.evaluate(() => new Promise((done) => setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(done)), 200)));
/** The rows that are put into the list while `act` runs. */
async function drawnBy(page, act) {
  await page.evaluate(() => {
    window.drawn = [];
    window.watcher?.disconnect();
    window.watcher = new MutationObserver((changes) => {
      for (const { addedNodes } of changes) for (const node of addedNodes) if (node.matches?.(".row")) window.drawn.push(node.dataset.id);
    });
    window.watcher.observe(document.querySelector(".rows"), { childList: true, subtree: true });
  });
  await act();
  await rest(page);
  return page.evaluate(() => window.drawn);
}
/** Says something new, as the key does. */
const dictate = (page) => page.evaluate(async () => {
  await window.__TAURI__.core.invoke("library_record", { action: "finish", continuing: null });
  window.__preview.emit("history-changed", null);
});

test("only the rows that changed are drawn again", { skip }, async () => {
  const page = await open("model=ready&many=300&recordings=20");
  await openRow(page, "take-2");
  await rest(page);
  assert.deepEqual(await drawnBy(page, () => page.evaluate(() => window.dispatchEvent(new Event("focus")))), [], "the window is in front again");
  assert.deepEqual(await drawnBy(page, () => emit(page, "history-changed", null)), [], "nothing is new");
  assert.deepEqual(await drawnBy(page, () => emit(page, "meetings-changed", null)), []);
  // Somebody marks words to copy them, and a dictation arrives.
  const marked = await page.evaluate(() => {
    getSelection().selectAllChildren(document.querySelector(".said"));
    return getSelection().toString();
  });
  assert.ok(marked);
  const drawn = await drawnBy(page, () => dictate(page));
  assert.equal(drawn.length, 1, String(drawn));
  assert.equal(await page.evaluate(() => getSelection().toString()), marked);
});

test("a new dictation leaves the place where somebody reads", { skip }, async () => {
  const page = await open("model=ready&many=600&recordings=5");
  await page.$eval(".list", (list) => (list.scrollTop = 9000));
  await rest(page);
  const middle = await page.evaluate(() => {
    const room = document.querySelector(".list").getBoundingClientRect();
    return [...document.querySelectorAll(".row")].find((row) => row.getBoundingClientRect().top > room.top + 100).dataset.id;
  });
  const top = () => page.$eval(`.row[data-id="${middle}"]`, (row) => Math.round(row.getBoundingClientRect().top));
  const before = await top();
  await dictate(page);
  await rest(page);
  assert.equal(await top(), before);
  // Whoever is at the top sees it come.
  await page.$eval(".list", (list) => (list.scrollTop = 0));
  await rest(page);
  await dictate(page);
  await rest(page);
  assert.equal(await page.$eval(".list", (list) => list.scrollTop), 0);
});

test("a search is asked once at a time, and its answer is for what is written", { skip }, async () => {
  const page = await open("model=ready&many=600&recordings=5");
  await page.evaluate(() => {
    window.__preview.holds.search_everything = new Promise((done) => (window.release = done));
  });
  // The app is slow to answer, and the person goes on writing.
  for (const text of ["1", "12", "12. bring"]) {
    await page.fill("#search", text);
    await page.waitForTimeout(200);
  }
  assert.equal(await asked(page, "search_everything"), 1);
  await page.evaluate(() => window.release());
  await page.waitForSelector('.row[data-id="old-12"]');
  assert.equal(await asked(page, "search_everything"), 2, "and after it what is written by then");
  // Cleared, the list is whole at once, whatever the app still looks for.
  await page.evaluate(() => void (window.__preview.holds.search_everything = new Promise(() => {})));
  await page.fill("#search", "contract");
  await page.waitForTimeout(200);
  await page.fill("#search", "");
  await page.waitForSelector('.row[data-id="take-3"]');
  assert.ok((await page.$eval(".rows", (rows) => rows.offsetHeight)) > 600 * 50);
});

test("everything is said again in another language, and right to left", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await page.evaluate(() => window.__TAURI__.core.invoke("set_language", { code: "he" }));
  await page.waitForFunction(() => document.documentElement.dir === "rtl");
  await isOn(page, "dictation");
  const side = await page.$eval(".side", (node) => node.getBoundingClientRect().left);
  assert.ok(side > 700);
  assert.ok((await texts(page, ".place")).every((text) => text.length));
});

// ---------- moving by keys ----------

/** The row or the find with the ring of the keyboard, by its first line, or null. */
const ringed = (page) => page.evaluate(() => {
  const all = [...document.querySelectorAll(".rows > *")].filter((one) => getComputedStyle(one).outlineStyle !== "none");
  return all.length ? all.map((one) => one.firstElementChild.textContent).join(" | ") : null;
});

test("only whoever moves by keys sees the ring of the keyboard", { skip }, async () => {
  const page = await open("model=ready");
  await openRow(page, "take-3");
  await isOn(page, "dictation");
  assert.equal(await ringed(page), null, "a click");
  await page.keyboard.press("ArrowDown");
  assert.match(await ringed(page), /^Поезд/);
  await page.click('.row[data-id="take-3"]', { button: "right" });
  await page.waitForSelector(".menu");
  await page.mouse.click(700, 500);
  await page.waitForSelector(".menu", { state: "detached" });
  await page.focus(".list");
  assert.equal(await ringed(page), null, "the menu of a row");
  await page.click(does("fold"));
  await page.click(does("open-list"));
  assert.equal(await ringed(page), null, "a button that gives the list the keyboard");
  await page.keyboard.press("Shift+Tab");
  await page.keyboard.press("Tab");
  assert.match(await ringed(page), /^Let’s meet on Wednesday/, "and Tab brings it back");
});

test("from the search the keyboard goes to what was found, settings and words too, and back", { skip }, async () => {
  const page = await open("model=ready&terms=20");
  await page.focus("#search");
  await page.keyboard.press("ArrowDown");
  assert.match(await ringed(page), /^Let’s meet on Wednesday/);
  assert.equal(await page.$('.row[aria-selected="true"]'), null, "it is marked and not opened yet");
  await page.keyboard.press("Enter");
  await isOn(page, "dictation");
  await page.keyboard.press("ArrowUp");
  assert.equal(await page.evaluate(() => document.activeElement.id), "search");

  await page.keyboard.type("keep");
  await page.waitForFunction(() => document.querySelector(".find")?.textContent.includes("Keep my dictations"));
  await page.keyboard.press("ArrowDown");
  assert.equal(await ringed(page), "Keep my dictations");
  assert.equal(await page.getAttribute(".list", "aria-activedescendant"), await page.getAttribute(".find", "id"));
  // What is still open on the page is not what the ring stands on.
  await page.keyboard.press("Delete");
  assert.equal(await asked(page, "delete_said"), 0);
  await page.keyboard.press("Enter");
  await isOn(page, "settings");
  await page.fill("#search", "e");
  await page.waitForFunction(() => document.querySelectorAll(".find").length === 5 && document.querySelector(".row"));
  await page.focus("#search");
  for (let at = 0; at < 6; at += 1) await page.keyboard.press("ArrowDown");
  await isOn(page, "dictation");
  assert.ok(await page.$(".row.is-active[aria-selected=true]"), "under them the rows go on");
});

test("a screen reader hears the rows in their order, and how many there are", { skip }, async () => {
  const page = await open("model=ready&many=3000&recordings=5");
  const read = () => page.evaluate(() => [...document.querySelectorAll('.rows [role="option"]')].map((row) => [Number(row.getAttribute("aria-posinset")), row.getAttribute("aria-setsize"), Math.round(row.getBoundingClientRect().top)]));
  for (const top of [0, 60_000, 58_000, 0, 1200]) {
    await page.$eval(".list", (list, top) => (list.scrollTop = top), top);
    await page.waitForTimeout(150);
    const all = await read();
    assert.ok(all.length > 5 && all.length < 30);
    assert.deepEqual(all.map(([at]) => at), all.map((_, at) => all[0][0] + at), `at ${top}`);
    assert.ok(all.every(([, of, y], at) => of === "3009" && (at === 0 || y > all[at - 1][2])), `at ${top}: ${all}`);
  }
});

// ---------- what a row says ----------

test("a recording without words says when it was, and trouble has the room of its line", { skip }, async () => {
  const page = await open("model=ready&recording=failed&recordings=1");
  const row = (id) => page.$eval(`.row[data-id="${id}"]`, (row) => ({ head: row.querySelector(".row-head").textContent, line: Boolean(row.querySelector(".row-line")), foot: row.querySelector(".row-place").textContent }));
  for (const id of ["6F9619FF-8B86-4011-B42D-00C04FC964FF", "recording-0"]) assert.match((await row(id)).head, /20\d\d.*[AP]M$/, id);
  const failed = await row("6F9619FF-8B86-4011-B42D-00C04FC964FF");
  assert.equal(failed.line, false);
  assert.match(failed.foot, /Transcription/);
  assert.equal((await row("recording-0")).line, true);
});

test("the list says that it is empty only when nothing stands in it", { skip }, async () => {
  const page = await open("model=ready&empty=1&terms=20");
  assert.equal(await page.$(".nothing") !== null, (await page.$(".row")) === null);
  await page.fill("#search", "keep");
  await page.waitForSelector(".find");
  await page.waitForTimeout(300);
  assert.equal(await page.$(".nothing"), null, "a setting is something");
  await page.fill("#search", "zzzz");
  await page.waitForFunction(() => document.querySelector(".nothing")?.textContent === "Nothing found.");
  await page.fill("#search", "");
  await page.click(does("scope-dictations"));
  await page.click(does("record"));
  await phase(page, "live");
  await page.waitForSelector("#row-live");
  assert.equal(await page.$(".nothing"), null, "and so is a recording that runs");
});

test("what became of a recording is said for a while, and a row is only for words that stand nowhere else", { skip }, async () => {
  const page = await open("model=ready");
  // It goes on with a dictation that is gone by the time it ends.
  await page.evaluate(async () => (await import("/window/recorder.js")).recorder.start("voice", { continuing: { id: "gone" } }));
  await phase(page, "live");
  await page.click(does("stop"));
  await phase(page, "idle");
  await isOn(page, "dictation");
  assert.equal(await page.textContent(".record-note"), "Saved as a new dictation.");
  assert.equal(await page.$("#row-live"), null);
  await page.click(does("record"));
  await phase(page, "live");
  assert.equal(await page.$(".record-note"), null, "the next one begins without it");

  const unkept = await open("model=ready&never=1");
  await unkept.click(does("record"));
  await phase(unkept, "live");
  await unkept.click(does("stop"));
  await phase(unkept, "idle");
  await isOn(unkept, "live");
  assert.match(await unkept.textContent("#row-live"), /^Last recording/);
  assert.equal(await unkept.$(".record-note"), null);
});

test("nothing disturbs whoever writes a name in the list", { skip }, async () => {
  const page = await open("model=ready&recordings=2");
  const head = () => page.textContent('.row[data-id="recording-0"] .row-head');
  const begin = async (name) => {
    await page.dblclick('.row[data-id="recording-0"]');
    await page.waitForSelector(".row-name");
    await page.keyboard.type(name);
  };
  await openRow(page, "recording-0");
  await begin("Plans ");
  // Its words change, a dictation arrives over it, and the list is scrolled away and back.
  await page.evaluate(async () => {
    const { app, tell } = await import("/window/app.js");
    app.recordings = app.recordings.map((row) => (row.id === "recording-0" ? { ...row, transcriptionState: "partial", preview: "Other words" } : row));
    tell("recordings");
  });
  await dictate(page);
  await rest(page);
  await page.keyboard.type("for the shop");
  assert.equal(await page.inputValue(".row-name"), "Plans for the shop");
  assert.equal(await asked(page, "rename_meeting"), 0);
  await page.keyboard.press("Escape");
  await page.waitForSelector(".row-name", { state: "detached" });
  assert.equal(await asked(page, "rename_meeting"), 0, "Escape leaves the old name");
  assert.match(await head(), /^Other words/, "and the row says what is new");

  await begin("Plans");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.querySelector('.row[data-id="recording-0"] .row-head').textContent === "Plans");
  assert.equal(await asked(page, "rename_meeting"), 1);
  await begin("Plans for the garden");
  await page.click(does("place-home"));
  await page.waitForFunction(() => document.querySelector('.row[data-id="recording-0"] .row-head').textContent === "Plans for the garden");
  assert.equal(await asked(page, "rename_meeting"), 2, "a click elsewhere keeps it, once");
});

test("a note over the Record button hides no row", { skip }, async () => {
  const page = await open("model=ready&many=300");
  await page.focus(".list");
  await page.keyboard.press("End");
  // Which two are the last changes with the calendar: one recording has a date, the rest an age.
  await page.waitForFunction(() => {
    const row = document.querySelector('.row[aria-selected="true"]');
    return row && row.ariaPosInSet === row.ariaSetSize;
  });
  const above = await page.$$eval(".row", (rows) => rows.at(-2).dataset.id);
  const free = () => page.evaluate(() => Math.round((document.querySelector(".record-note") ?? document.querySelector(".record-pill")).getBoundingClientRect().top - document.querySelector('.row[aria-selected="true"]').getBoundingClientRect().bottom));
  const before = await free();
  assert.ok(before >= 0);
  await page.keyboard.press("Delete");
  await page.waitForSelector(".record-note");
  await page.waitForTimeout(400);
  // It comes up by four pixels, and a slow machine is not done with that yet.
  await page.evaluate(() => Promise.all(document.querySelector(".record-note").getAnimations().map((one) => one.finished)));
  assert.equal(await page.getAttribute('.row[aria-selected="true"]', "data-id"), above);
  assert.ok(Math.abs((await free()) - before) <= 2, `${await free()} and ${before}`);
});

test("the line of a new dictation grows once, and the others stand", { skip }, async () => {
  const page = await open("model=ready", {
    before: () => {
      window.pictures = {};
      const clear = Object.getOwnPropertyDescriptor(HTMLCanvasElement.prototype, "width");
      Object.defineProperty(HTMLCanvasElement.prototype, "width", { ...clear, set(value) {
        const row = this.matches(".row-line") && this.closest(".row")?.dataset.id;
        if (row) window.pictures[row] = (window.pictures[row] ?? 0) + 1;
        clear.set.call(this, value);
      } });
    },
  });
  await page.waitForTimeout(500);
  const pictures = () => page.evaluate(() => window.pictures);
  assert.deepEqual([...new Set(Object.values(await pictures()))], [1], "nothing grows when the window opens");
  await dictate(page);
  await page.waitForTimeout(1500);
  const [id, times] = Object.entries(await pictures()).find(([id]) => !["take-1", "take-2", "take-3"].includes(id) && id.startsWith("take-"));
  assert.ok(times > 5, `${times} pictures`);
  await page.click(does("scope-recordings"));
  await page.click(does("scope-dictations"));
  await page.waitForTimeout(400);
  assert.equal((await pictures())[id], times + 1, "drawn again it stands at once");
  assert.equal((await pictures())["take-3"], 2);
});
