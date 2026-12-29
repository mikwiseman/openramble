// Settings, and the page that explains Ramble.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-settings.test.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { asked, does, emit, isOn, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const row = (id) => `[data-setting="${id}"]`;
const here = (page) => page.$$eval("[data-setting]", (all) => all.filter((one) => one.offsetHeight).map((one) => one.dataset.setting));
const says = (page, selector, words) => page.waitForFunction(([where, wanted]) => document.querySelector(where)?.textContent.includes(wanted), [selector, words]);
const readTab = (page) => page.$eval(".settings-tabs [aria-current]", (tab) => tab.dataset.does);
const focused = (page) => page.evaluate(() => document.activeElement.dataset.does ?? null);
const problem = (page) => page.waitForSelector(".record-note.is-problem");

/** `platform=win11` in the query: the browser of the tests opens a Linux by itself. */
async function start(query, how) {
  const page = await open(query, how);
  if (query.includes("platform=")) {
    await page.goto(page.url().replace("platform=linux&", ""));
    await page.waitForSelector(".window");
  }
  return page;
}
async function settings(query, how) {
  const page = await start(query, how);
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  return page;
}
async function choose(page, name, words) {
  await page.click(does(name));
  await page.click(`.menu-item:has-text("${words}")`);
}

test("a computer shows the settings it has, in the order of the list", { skip }, async () => {
  const linux = await settings("model=ready");
  assert.deepEqual(await here(linux), ["key", "microphone", "whoIsHeard", "voice", "style", "windowSize", "quieterSound", "pauseMusic", "folder", "keep", "cover", "everything", "devices", "appearance", "language", "login", "speechModel", "howItWorks", "firstSteps", "version"]);
  const windows = await settings("model=ready&platform=win11");
  assert.ok((await here(windows)).includes("solid"));
  assert.ok((await here(windows)).includes("quieterSound") && !(await here(windows)).includes("pauseMusic"));
  await windows.click(does("solid"));
  await windows.waitForFunction(() => document.documentElement.classList.contains("solid"));
  const bare = await settings("model=ready&notray=1&noplayerctl=1&notices=notice.slowProcessor,notice.clipboardOnly");
  const rows = await here(bare);
  assert.ok(rows.includes("quit") && rows.includes("limits") && !rows.includes("pauseMusic"));
  await says(bare, row("limits"), "ydotool");
  assert.equal(await bare.$(`${row("login")} small`), null, "nothing waits in a tray that is not there");
  await bare.click(does("quit"));
  assert.equal(await bare.evaluate(() => window.__preview.quit), true);
});

test("a local second model has a switch and no download", { skip }, async () => {
  const page = await settings("model=ready&second=ru");
  await says(page, row("secondEarRu"), "More accurate Russian");
  assert.equal(await page.$(does("secondEarRu")), null);
  assert.equal(await page.$(row("secondEarEn")), null);
  assert.equal(await page.isChecked(does("checksWordsTwice")), true);
  await page.click(does("checksWordsTwice"));
  await page.waitForSelector(`${does("checksWordsTwice")}:not(:checked)`);
  assert.equal(await asked(page, "set_checks_words_twice"), 1);
  assert.equal(await asked(page, "install_second_model"), 0);
});

test("a local voice cleaner has one switch that starts off", { skip }, async () => {
  const page = await settings("model=ready&cleaner=1");
  await says(page, row("cleansOtherVoices"), "Leave out other voices");
  assert.equal(await page.isChecked(does("cleansOtherVoices")), false);
  await page.click(does("cleansOtherVoices"));
  await page.waitForSelector(`${does("cleansOtherVoices")}:checked`);
  assert.equal(await asked(page, "set_cleans_other_voices"), 1);
});

test("a published second model waits for a click and can be put away or cancelled", { skip }, async () => {
  const page = await open("model=ready&second=en&stall=1");
  await says(page, ".home-need", "More accurate English");
  await page.click(does("not-now"));
  await page.reload();
  await page.waitForSelector(".window");
  assert.equal(await page.$(".home-need"), null);
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  assert.equal(await asked(page, "install_second_model"), 0);
  await page.click(does("secondEarEn"));
  await says(page, row("secondEarEn"), "Cancel");
  await page.click(does("secondEarEn"));
  await says(page, row("secondEarEn"), "Download");
  assert.equal(await asked(page, "install_second_model"), 1);
  assert.equal(await asked(page, "cancel_install"), 1);
  assert.equal(await asked(page, "install_model"), 0);
});

test("the tabs lead to a group and follow what is read", { skip }, async () => {
  const page = await settings("model=ready", { width: 1080, height: 600 });
  assert.equal(await readTab(page), "group-dictation");
  await page.click(does("group-privacy"));
  assert.equal(await readTab(page), "group-privacy");
  await page.waitForFunction(() => document.querySelector("#settings-privacy").getBoundingClientRect().top < 120);
  await page.waitForTimeout(400);
  assert.equal(await readTab(page), "group-privacy");
  const bar = await page.$eval(".settings-tabs", (node) => node.getBoundingClientRect().top);
  assert.ok(bar >= 0 && bar < 12, "the tabs stay at the top");
  for (const [top, group] of [[1e6, "general"], [0, "dictation"]]) {
    await page.$eval(".settings", (node, to) => node.scrollTo(0, to), top);
    await page.waitForFunction((name) => document.querySelector(".settings-tabs [aria-current]").dataset.does === `group-${name}`, group);
  }
});

test("a setting that was looked for is in the middle, lit, and has the keyboard", { skip }, async () => {
  const page = await open("model=ready", { height: 600 });
  const look = async (words) => {
    await page.keyboard.press("Control+f");
    await page.fill("#search", words);
    await page.waitForSelector(".find");
    await page.keyboard.press("Enter");
  };
  await look("version");
  await page.waitForSelector(`${row("version")}.is-found`);
  assert.equal(await focused(page), "version");
  assert.equal(await readTab(page), "group-general");
  // It is open already, and scrolls to the next one.
  await look("hide the text");
  await page.waitForSelector(`${row("cover")}.is-found`);
  assert.equal(await focused(page), "cover");
  await page.waitForTimeout(600);
  const middle = await page.$eval(row("cover"), (node) => node.getBoundingClientRect().top + node.offsetHeight / 2);
  assert.ok(Math.abs(middle - 300) < 40, `it stands at ${middle}`);
  await page.waitForFunction(() => !document.querySelector(".is-found"));
  await look("devices");
  await page.waitForSelector(`${row("devices")}.is-found`);
  assert.equal(await focused(page), "add-device");
});

test("the key and the microphone are words that are changed", { skip }, async () => {
  const page = await settings("model=ready");
  await choose(page, "key", "right Alt");
  await says(page, does("key"), "right Alt");
  assert.equal(await focused(page), "key", "the keyboard stays where it was");
  await says(page, `${row("key")} small`, "right Alt");
  await page.click(does("microphone"));
  assert.equal(await page.textContent('.menu-item[aria-checked="true"]'), "System defaultUSB-C Microphone");
  await page.click('.menu-item:has-text("Internal Microphone")');
  await says(page, does("microphone"), "Internal Microphone");

  const gone = await settings("model=ready&chosenMicrophone=gone&nokey=1");
  await says(gone, row("microphone"), "isn’t connected");
  await says(gone, does("microphone"), "USB-C Microphone");
  assert.ok(await gone.$(`${row("microphone")} .sg.need`), "with the sign that Home has beside it");
  await gone.click(does("microphone"));
  assert.equal(await gone.textContent('.menu-item[aria-checked="true"]'), "Podcast Microphone");
  assert.equal(await gone.textContent('.menu-item:has-text("System default")'), "System defaultUSB-C Microphone", "it hears meanwhile");
  await gone.keyboard.press("Escape");
  assert.equal(await gone.$(does("key")), null);
  await says(gone, row("key"), "Wayland");
});

test("a microphone that is off is allowed from here, and is there when one comes back", { skip }, async () => {
  const page = await settings("model=ready&platform=win11&microphone=off");
  await page.click(does("microphone-settings"));
  await emit(page, "window-focus", false);
  await emit(page, "window-focus", true);
  await says(page, does("microphone"), "USB-C Microphone");
  const none = await settings("model=ready&microphone=missing");
  await says(none, row("microphone"), "No microphone");
});

test("only me needs a voice, which is taught first", { skip }, async () => {
  const page = await settings("model=ready");
  assert.equal(await page.textContent(does("whoIsHeard")), "Everyone");
  await choose(page, "whoIsHeard", "Only me");
  await isOn(page, "voice");

  const known = await settings("model=ready&voicelock=on");
  assert.equal(await known.textContent(does("whoIsHeard")), "Only me");
  await choose(known, "whoIsHeard", "Everyone");
  await says(known, does("whoIsHeard"), "Everyone");
  await choose(known, "whoIsHeard", "Only me");
  await says(known, does("whoIsHeard"), "Only me");
  await emit(known, "take-phase", "listening");
  await known.waitForSelector(`${does("whoIsHeard")}:disabled`);
  await emit(known, "take-phase", "idle");
  await known.waitForSelector(`${does("whoIsHeard")}:not(:disabled)`);
});

test("the voice can be forgotten, after a question", { skip }, async () => {
  const page = await settings("model=ready&voicelock=on");
  await says(page, row("voice"), "Ramble knows it");
  await choose(page, "voice", "Delete my voice…");
  await page.waitForSelector(".asks");
  await page.keyboard.press("Escape");
  assert.equal(await asked(page, "reset_voice_lock"), 0);
  assert.equal(await focused(page), "voice");
  await choose(page, "voice", "Delete my voice…");
  await page.click(does("yes"));
  await says(page, does("voice"), "Add my voice");
  assert.equal(await page.textContent(does("whoIsHeard")), "Everyone");

  // A voice that cannot be read is said, and can be deleted too.
  const damaged = await settings("model=ready&voicelock=unreadable");
  await says(damaged, row("voice"), "can’t read your saved voice");
  await damaged.click(does("voice-more"));
  await damaged.click(does("forget-voice"));
  await damaged.click(does("yes"));
  await damaged.waitForFunction(() => !document.querySelector('[data-does="voice-more"]'));
  await damaged.click(does("voice"));
  await isOn(damaged, "voice");
});

test("what tells voices apart is fetched here, and a failure is said", { skip }, async () => {
  const page = await settings("model=ready&voicelock=missing");
  await says(page, row("voice"), "7 MB");
  await page.click(does("voice"));
  await says(page, row("voice"), "Downloading what Ramble needs to tell voices apart");
  await says(page, does("voice"), "Add my voice");
  const full = await settings("model=ready&voicelock=missing&broken=1");
  await full.click(does("voice"));
  await says(full, row("voice"), "not enough space");
  await says(full, does("voice"), "Try again");
});

test("the listening window comes in three sizes, and the small ones say when they grow", { skip }, async () => {
  const page = await settings("model=ready");
  await says(page, does("windowSize"), "Normal");
  assert.equal(await page.$(`${row("windowSize")} small`), null);
  await choose(page, "windowSize", "Tiny");
  await says(page, does("windowSize"), "Tiny");
  await says(page, row("windowSize"), "It gets bigger when you need to do something");
  assert.deepEqual(await page.evaluate(() => window.__preview.with.set_window_size), { size: "tiny" });
});

test("switches and choices are kept, and go back where the computer refuses", { skip }, async () => {
  const page = await settings("model=ready&refuse=1");
  await choose(page, "style", "Casual");
  await says(page, does("style"), "Casual");
  for (const name of ["pauseMusic", "cover"]) {
    await page.click(does(name));
    await page.waitForSelector(`${does(name)}:checked`);
  }
  assert.equal(await asked(page, "set_media_auto_pause"), 1);
  assert.equal(await page.isChecked(does("quieterSound")), true, "on from the start");
  await page.click(does("quieterSound"));
  await page.waitForSelector(`${does("quieterSound")}:not(:checked)`);
  assert.equal(await asked(page, "set_quieter_sound"), 1);
  await page.click(does("login"));
  await says(page, row("login"), "Access is denied");
  assert.equal(await page.isChecked(does("login")), false);

  const kind = await settings("model=ready");
  await kind.click(`${row("login")} .setting-name`);
  await kind.waitForFunction(() => document.querySelector('[data-does="login"]').checked);
  assert.equal(await asked(kind, "set_start_at_login"), 1);
});

test("a shorter time for dictations asks before it deletes something", { skip }, async () => {
  const page = await settings("model=ready");
  await choose(page, "keep", "30 days");
  await says(page, does("keep"), "30 days");
  assert.equal(await page.$(".asks"), null, "nothing is that old");
  await choose(page, "keep", "24 hours");
  await says(page, ".asks", "Dictations older than 24 hours");
  await page.click(does("no"));
  await says(page, does("keep"), "30 days");
  await choose(page, "keep", "Never");
  await says(page, ".asks", "New ones are not kept");
  await page.click(does("yes"));
  await says(page, does("keep"), "Never");
});

test("confirming Never clears the list, stops playing dictations, and drops waiting words", { skip }, async () => {
  const page = await open("model=ready&block=waitingUnkept");
  await emit(page, "take-phase", "waiting");
  await says(page, ".home-need", "Let’s meet on Wednesday at ten");
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  await says(page, row("everything"), "3 dictations");
  await choose(page, "keep", "Never");
  await says(page, ".asks", "New ones are not kept");
  await page.click(does("yes"));
  await says(page, does("keep"), "Never");
  await says(page, row("everything"), "Nothing yet");
  assert.equal(await page.$(does("everything")), null);
  assert.equal(await page.$('.row[data-id="take-3"]'), null);
  await page.click(does("place-home"));
  await isOn(page, "home");
  assert.equal(await page.$(".home-need"), null);
});

test("all dictations are deleted after a question, and only where there are any", { skip }, async () => {
  const page = await settings("model=ready");
  await says(page, row("everything"), "3 dictations");
  await page.click(does("everything"));
  await page.keyboard.press("Enter");
  assert.equal(await asked(page, "clear_history"), 0, "the first answer is no");
  await page.click(does("everything"));
  await page.click(does("yes"));
  await says(page, row("everything"), "Nothing yet");
  assert.equal(await page.$(does("everything")), null);
  assert.equal(await focused(page), "keep");
  assert.equal(await page.$('.row[data-id="take-3"]'), null);

  const stuck = await settings("model=ready&broken=1");
  await stuck.click(does("everything"));
  await stuck.click(does("yes"));
  await problem(stuck);
  await says(stuck, row("everything"), "3 dictations");
});

test("a device is added in three steps, and can be forgotten", { skip }, async () => {
  const page = await settings("model=ready");
  await page.click(does("add-device"));
  await says(page, row("devices"), "Both have to be on the same network");
  await page.click(does("connect-near"));
  await says(page, row("devices"), "Does Pixel 9 show the same number?");
  assert.equal(await page.textContent(".digits"), "482 913");
  assert.equal(await page.$(does("add-device")), null, "one question at a time");
  await page.click(does("same"));
  await says(page, row("devices"), "Last synced");
  await page.click(does("forget-pixel"));
  await page.waitForSelector(does("forget-pixel"), { state: "detached" });

  await page.click(does("add-device"));
  await page.click(does("connect-near"));
  await page.click(does("different"));
  await says(page, `${row("devices")} .note`, "The numbers were not the same");
  const waiting = await settings("model=ready&devices=waiting");
  await says(waiting, row("devices"), "Now answer on Pixel 9.");
  assert.equal(await waiting.$(does("same")), null);
});

test("nobody is added any longer once Settings is left", { skip }, async () => {
  const page = await settings("model=ready");
  await page.click(does("add-device"));
  await page.waitForSelector(does("connect-near"));
  await page.click(does("place-home"));
  await page.waitForFunction(() => window.__preview.asked.set_adding_device === 2);
});

test("light, dark and the language change at once", { skip }, async () => {
  const page = await settings("model=ready");
  const before = await asked(page, "set_appearance");
  await choose(page, "appearance", "Dark");
  await page.waitForFunction(() => document.documentElement.classList.contains("dark"));
  await says(page, does("appearance"), "Dark");
  await page.waitForFunction((count) => window.__preview.asked.set_appearance > count, before);
  assert.equal(await page.evaluate(() => localStorage.getItem("rambleAppearance")), "dark");
  await choose(page, "appearance", "System");
  await page.waitForFunction(() => document.documentElement.classList.contains("light"));

  await page.$eval(does("language"), (node) => node.scrollIntoView({ block: "center" }));
  const stood = await page.$eval(".settings", (node) => node.scrollTop);
  await choose(page, "language", "עברית");
  await page.waitForFunction(() => document.documentElement.dir === "rtl");
  await says(page, row("language"), "בתיקיית המודלים");
  assert.equal(await focused(page), "language");
  assert.ok(Math.abs((await page.$eval(".settings", (node) => node.scrollTop)) - stood) < 60);
});

test("the speech model is fetched, stopped and tried again here", { skip }, async () => {
  const page = await settings("model=missing");
  await says(page, row("speechModel"), "not installed yet");
  await page.click(does("speechModel"));
  await page.waitForFunction(() => Number(document.querySelector('[data-setting="speechModel"] [role=progressbar]')?.getAttribute("aria-valuenow")) > 5);
  await page.focus(does("speechModel"));
  await page.keyboard.press("Enter");
  await says(page, does("speechModel"), "Download");
  assert.equal(await focused(page), "speechModel");
  await page.click(does("speechModel"));
  await says(page, row("speechModel"), "Ready");

  const newer = await settings("model=previous&broken=1");
  await says(newer, does("speechModel"), "Download update");
  await newer.click(does("speechModel"));
  await says(newer, row("speechModel"), "not enough space");
  await says(newer, does("speechModel"), "Try again");
});

test("a damaged file is said at the top until it is put away", { skip }, async () => {
  const page = await settings("model=ready&notices=notice.settingsDamaged,notice.devicesDamaged");
  assert.equal((await page.$$(".files .note")).length, 2);
  // Found while the page is open.
  await page.evaluate(() => {
    window.__preview.notices.push("notice.numbersDamaged");
    window.__preview.emit("notices-changed");
  });
  await says(page, ".files", "Counting starts again");
  for (const file of ["settings", "numbers", "devices"]) {
    await page.focus(does(`away-notice.${file}Damaged`));
    await page.keyboard.press("Enter");
    await page.waitForSelector(does(`away-notice.${file}Damaged`), { state: "detached" });
  }
  assert.equal(await focused(page), "group-dictation");
  await page.click(does("place-home"));
  await page.click(does("place-settings"));
  assert.equal((await page.$$(".files .note")).length, 0);
});

test("a key that falls silent is said on the open page", { skip }, async () => {
  const page = await settings("model=ready");
  await page.evaluate(() => {
    window.__preview.notices.push("notice.keyStopped");
    window.__preview.emit("notices-changed");
  });
  await page.waitForFunction(() => document.querySelector('[data-setting="limits"]')?.offsetHeight > 0);
  await says(page, row("limits"), "doesn’t notice the dictation key");
  await says(page, row("key"), "doesn’t notice the dictation key");
});

test("the version stands here and leads to new ones, and a refusal is said", { skip }, async () => {
  const page = await settings("model=ready&broken=1");
  await says(page, row("version"), "0.56.1");
  assert.equal(await page.$(`${row("version")} small`), null);
  await page.click(does("version"));
  assert.match(await (await problem(page)).textContent(), /Couldn’t open ramble\.is: no browser/);
  await page.click(does("folder"));
  assert.equal(await asked(page, "open_meetings_folder"), 1);
});

test("How Ramble works says all that the guide said, and goes back to where it was opened", { skip }, async () => {
  const page = await settings("model=ready", { height: 600 });
  await page.click(does("howItWorks"));
  await isOn(page, "guide");
  const words = await page.textContent(".guide");
  const code = readFileSync(new URL("../ui/window/guide.js", import.meta.url), "utf8");
  const { strings } = await page.evaluate(() => window.__TAURI__.core.invoke("l10n"));
  // Its name for the two tabs is only heard, and one example is for Russian.
  const isThere = (id) => (code.includes(`"${id}"`) && id !== "guide.compare") || (id.startsWith("typed.") && id !== "typed.correction.ru");
  const wanted = Object.keys(strings).filter((id) => /^(guide|sign|typed)\./.test(id) && isThere(id)).map((id) => [id, strings[id].split(/\{\w+\}/)]);
  assert.ok(wanted.length > 35, `${wanted.length} sentences`);
  for (const [id, pieces] of wanted) for (const piece of pieces) assert.ok(words.includes(piece.trim()), `${id}: ${piece}`);
  assert.match(words, /“scratch that”.*«отмени последнее»/s);
  await page.click(does("example-said"));
  await says(page, ".examples", "john dot smith");
  assert.equal(await page.getAttribute(does("example-said"), "aria-pressed"), "true");
  await page.click(does("back"));
  await isOn(page, "settings");
  assert.equal(await focused(page), "howItWorks");
  assert.ok(await page.$eval(does("howItWorks"), (node) => node.getBoundingClientRect().bottom < innerHeight));

  const windows = await settings("model=ready&platform=win11&notray=1&language=ru");
  await windows.click(does("howItWorks"));
  await isOn(windows, "guide");
  const russian = await windows.textContent(".guide");
  assert.ok(russian.includes("Поезд уходит в шесть."));
  assert.ok(!russian.includes("Clipman"), "only Linux has these");
  await windows.keyboard.press("Escape");
  await isOn(windows, "settings");
});

test("the first steps are shown again", { skip }, async () => {
  const page = await settings("model=ready");
  await page.click(does("firstSteps"));
  await isOn(page, "welcome");
});

test("whatever Tab reaches has a name, shows that it is reached, and is in sight", { skip }, async () => {
  const page = await open("model=missing&devices=known&notices=notice.settingsDamaged", { width: 700, height: 600 });
  await page.click(does("open-list"));
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  // The button of the list lies over the page, and nothing that stays at its top is under it.
  await page.$eval(".settings", (node) => node.scrollTo(0, 400));
  await page.waitForSelector(".settings-tabs.is-stuck");
  await page.waitForTimeout(300);
  const [button, tab] = await page.$$eval('[data-does="open-list"], .settings-tabs .tab:first-child', (both) => both.map((one) => one.getBoundingClientRect()).sort((one, two) => one.left - two.left).map(({ left, right }) => [left, right]));
  assert.ok(button[1] < tab[0]);
  await page.focus(does("away-notice.settingsDamaged"));
  const seen = [];
  for (let at = 0; at < 40; at += 1) {
    await page.keyboard.press("Tab");
    const now = await page.evaluate(() => {
      const node = document.activeElement;
      if (!node.closest(".settings")) return null;
      const box = node.getBoundingClientRect();
      const top = document.querySelector(".settings-tabs").getBoundingClientRect().bottom;
      const labelled = node.getAttribute("aria-labelledby");
      return {
        does: node.dataset.does, name: (node.getAttribute("aria-label") ?? (labelled ? document.getElementById(labelled).textContent : node.textContent)).trim(),
        ring: getComputedStyle(node).outlineStyle !== "none", isInSight: Boolean(node.closest(".settings-tabs")) || (box.top >= top - 2 && box.bottom <= innerHeight - 8),
      };
    });
    if (!now) break;
    seen.push(now.does);
    assert.ok(now.name, `${now.does} has no name`);
    assert.ok(now.ring, `${now.does} shows no ring`);
    assert.ok(now.isInSight, `${now.does} is not in sight`);
  }
  for (const name of ["group-general", "key", "microphone", "whoIsHeard", "voice", "style", "windowSize", "quieterSound", "pauseMusic", "folder", "keep", "cover", "everything", "add-device", "forget-mac", "appearance", "language", "login", "speechModel", "howItWorks", "firstSteps", "version"]) {
    assert.ok(seen.includes(name), `Tab reaches ${name}`);
  }
});

test("at rest the page has no clock and draws nothing", { skip }, async () => {
  const page = await settings("model=ready&devices=known");
  await page.waitForTimeout(700);
  await page.evaluate(() => {
    window.drawn = 0;
    new MutationObserver((all) => (window.drawn += all.length)).observe(document.querySelector(".settings"), { subtree: true, childList: true, attributes: true, characterData: true });
    const ask = window.requestAnimationFrame;
    window.requestAnimationFrame = (then) => ((window.drawn += 1), ask(then));
  });
  await emit(page, "history-changed", null);
  await emit(page, "take-phase", "waiting");
  await page.waitForTimeout(600);
  assert.equal(await page.evaluate(() => window.drawn), 0);
});

test("no row is cut or wider than the page, in any size and long languages", { skip }, async () => {
  for (const [language, width, height] of [["de", 620, 560], ["ru", 620, 560], ["he", 700, 600], ["el", 1080, 760]]) {
    const page = await open(`model=missing&devices=known&voicelock=missing&notray=1&language=${language}`, { width, height });
    // Text of the system at one and a half times its size.
    await page.evaluate(() => (document.documentElement.style.fontSize = "24px"));
    if (width < 860) await page.click(does("open-list"));
    await page.click(does("place-settings"));
    await isOn(page, "settings");
    for (const name of ["settings", "guide"]) {
      if (name === "guide") await page.click(does("howItWorks"));
      await isOn(page, name);
      const wide = await page.$eval(`.${name}`, (node) => {
        const { left, right } = node.getBoundingClientRect();
        return [...node.querySelectorAll("*")].filter((one) => {
          const box = one.getBoundingClientRect();
          return box.width && !one.closest(".is-only-heard") && (box.left < left - 1 || box.right > right + 1);
        }).map((one) => one.className || one.localName);
      });
      assert.deepEqual(wide, [], `${name} in ${language}`);
      const touching = await page.$$eval(".setting", (rows) => rows.filter((one) => {
        const [name, control] = [".setting-name", ".setting-control"].map((part) => one.querySelector(part)?.getBoundingClientRect());
        return control?.width && name.right > control.left + 1 && name.left < control.right - 1 && name.bottom > control.top + 1 && control.bottom > name.top + 1;
      }).map((one) => one.textContent));
      assert.deepEqual(touching, []);
    }
  }
});
