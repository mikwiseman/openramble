// Reed aloud in a real browser: the two doors, every scene, leaving cleanly,
// Russian, dark mode, narrow window and Reduce Motion.
//
//   NODE_PATH=$(npm root -g) node --test apps/desktop/tests/window-game.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";
import { asked, does, emit, isOn, theBrowser } from "./browser.mjs";

const { open, skip } = theBrowser();
const scene = (page, name) => page.waitForSelector(`.game[data-scene="${name}"]`);
const says = (page, selector, text) =>
  page.waitForFunction(([one, wanted]) => document.querySelector(one)?.textContent.includes(wanted), [selector, text]);
const focused = (page) => page.evaluate(() => document.activeElement.dataset.does ?? document.activeElement.localName);
const TAUGHT = { enabled: true, modelReady: true, profileReady: true, hasProfile: true, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 };

/** Opens the game through Settings -> My voice. */
async function openFromSettings(page) {
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  await page.waitForFunction(() => window.__preview.asked.voice_game_story >= 1);
  await page.click(does("voice"));
  await page.click(does("play-game"));
  await isOn(page, "game");
  await page.waitForSelector(does("begin"));
}

// ---------- the two doors ----------

test("the two doors appear only when voice, models and language allow it", { skip }, async () => {
  // Door 2: Settings -> My voice, between Teach again and Forget my voice.
  const page = await open("model=ready&voicelock=on");
  assert.equal(await page.$(does("play-game")), null, "nothing on Home");
  await page.click(does("place-settings"));
  await isOn(page, "settings");
  await page.waitForFunction(() => window.__preview.asked.voice_game_story >= 1);
  await page.click(does("voice"));
  const items = await page.$$eval(".menu .menu-item", (all) => all.map((one) => one.dataset.does));
  assert.deepEqual(items, ["teach-again", "play-game", "forget-voice"]);
  await page.click(does("play-game"));
  await isOn(page, "game");
  await page.keyboard.press("Escape");
  await isOn(page, "settings");

  // Door 1: the last page of the voice lesson, beside Done.
  const taught = await open("model=ready&voicelock=off");
  await emit(taught, "tray-asks", "voice");
  await isOn(taught, "voice");
  await taught.click(does("start"));
  await taught.waitForSelector('.lesson[data-stage="listening"]');
  await emit(taught, "voice-lock-teaching", { level: 0.4, enrolledSeconds: 12, requiredSeconds: 12, accepted: true, rejection: null, problem: null, done: true, status: TAUGHT });
  await taught.waitForSelector('.lesson[data-stage="taught"]');
  await taught.waitForSelector(does("play-game"));
  assert.ok(await taught.$eval(does("play-game"), (node) => node.classList.contains("is-soft")));
  await taught.click(does("play-game"));
  await isOn(taught, "game");

  // Hidden in unsupported languages, without the speech model, or with an unreadable voice.
  for (const query of ["model=ready&voicelock=on&language=de", "model=missing&voicelock=on", "model=ready&voicelock=gone"]) {
    const blocked = await open(query);
    await blocked.click(does("place-settings"));
    await isOn(blocked, "settings");
    if (await blocked.$(`${does("voice")}[aria-haspopup="menu"]`)) {
      await blocked.click(does("voice"));
      assert.equal(await blocked.$(does("play-game")), null, query);
    }
    await blocked.context().close();
  }
});

// ---------- front page and story choice ----------

test("front shows the story chooser, speakers note, privacy note, goose and no Record button", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  await openFromSettings(page);
  assert.equal(await focused(page), "begin", "keyboard lands on Begin");
  assert.ok(!(await page.isVisible(".record")), "no Record button on the game");
  await says(page, ".game-title", "Can Ramble hear you over a goose?");
  await says(page, ".game-small", "stays on this computer");
  assert.equal(await page.textContent(does("story")), "The goose in the lift");
  await page.click(does("story"));
  await page.click('.menu-item:has-text("Grandma")');
  await says(page, does("story"), "Grandma");
  assert.equal(await page.$eval(".game-stage .folk.is-goose", (node) => node.classList.contains("is-asleep")), false);
});

// ---------- full playthrough and postcard ----------

test("a whole story plays through room, pages, guests and end, and saves a picture", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  await openFromSettings(page);
  await page.click(does("begin"));
  await scene(page, "room");
  await says(page, ".game-title", "First, a quiet room.");
  assert.ok(await page.isVisible(".game-pages .pages"));

  // First page: words turn from pale to ink, and #spoken says cue and page once.
  await scene(page, "page");
  await says(page, ".game-cue", "Read aloud");
  await page.waitForSelector(".game-words .is-ink");
  await says(page, "#spoken", "Read aloud");

  // Done smiles and shows understood words; comes raises the radio.
  await scene(page, "done");
  await scene(page, "comes");
  await says(page, ".game-title", "The radio joins in.");

  // Wait for the 20 s preview story to finish on End.
  await page.waitForSelector('.game[data-scene="over"]', { timeout: 28_000 });
  assert.equal(await focused(page), "next-story", "keyboard lands on Next story");
  await says(page, ".game-title", "The goose respects you now.");
  await says(page, ".game-body", "Ramble understood");
  await page.waitForSelector(".game-goose .cafe-with");
  await says(page, ".game-goose", "Over the goose, Ramble wrote");
  await says(page, ".game-goose", "Without knowing your voice");
  await says(page, ".game-small", "Josh Woodward");
  assert.equal(await asked(page, "voice_game_over_the_goose"), 1);

  // Save the picture through save_picture.
  await page.click(does("keep-picture"));
  await page.waitForFunction(() => window.__preview.asked.save_picture === 1);
  assert.ok(await page.evaluate(() => window.__preview.picture?.byteLength > 1000));
  await says(page, ".game-saved", "Downloads");

  // Next story advances and begins a new run.
  await page.click(does("next-story"));
  await scene(page, "room");
  assert.equal(await page.evaluate(() => window.__preview.with.start_voice_game.story), 1);
});

// ---------- preview modes: missing, lost, late, unplugged ----------

test("missing offers Go on without noise and continues cleanly", { skip }, async () => {
  const page = await open("model=ready&voicelock=on&game=missing");
  await openFromSettings(page);
  await page.click(does("begin"));
  await page.waitForSelector('.game[data-scene="missing"]', { timeout: 10_000 });
  await says(page, ".game-title", "can’t hear the radio");
  await page.click(does("alone"));
  await scene(page, "page");
  assert.equal(await page.evaluate(() => window.__preview.with.voice_game_says.what), "alone");
});

test("lost sighs, lays the lost reeds down, shows endGoose and endWithoutNothing", { skip }, async () => {
  const page = await open("model=ready&voicelock=on&game=lost");
  await openFromSettings(page);
  await page.click(does("begin"));
  await page.waitForSelector('.game[data-scene="over"]', { timeout: 28_000 });
  await says(page, ".game-title", "The goose won this time.");
  await page.waitForSelector(".game-goose");
  await says(page, ".game-goose", "would have written nothing");
  assert.equal(await page.$(".game-goose .cafe-without"), null);
});

test("late shows counting until words arrive, and endUnwritten after 10 s", { skip }, async () => {
  const page = await open("model=ready&voicelock=on&game=late");
  await openFromSettings(page);
  await page.click(does("begin"));
  await page.waitForSelector('.game[data-scene="over"]', { timeout: 28_000 });
  await says(page, ".game-body", "Ramble is still writing.");
  assert.ok(await page.isDisabled(does("keep-picture")));
  await says(page, ".game-body", "Ramble understood");
  assert.ok(await page.isEnabled(does("keep-picture")));

  // If writing never finishes, after 10 s endUnwritten says how many pages are missing.
  await page.click(does("leave"));
  await isOn(page, "settings");
  await openFromSettings(page);
  await emit(page, "voice-game", {
    scene: "over", page: 11, of: 12, guests: ["radio"], isNoisy: false, lines: [],
    outcome: { understood: 90, words: 100, unwritten: 0, writing: 2, beaten: ["radio"] },
    problem: null,
  });
  await scene(page, "over");
  await says(page, ".game-body", "Ramble is still writing.");
  const comparisons = await asked(page, "voice_game_over_the_goose");
  await page.waitForFunction(() => document.querySelector(".game-body")?.textContent.includes("could not write 2"), null, { timeout: 13_000 });
  assert.equal(await asked(page, "voice_game_over_the_goose"), comparisons);
  await emit(page, "voice-game", {
    scene: "over", page: 12, of: 12, guests: ["goose"], isNoisy: false, lines: [],
    outcome: { understood: 105, words: 120, unwritten: 0, writing: 0, beaten: ["radio"] },
    problem: null,
  });
  await page.waitForFunction((before) => window.__preview.asked.voice_game_over_the_goose === before + 1, comparisons);
});

test("unplugged pauses with the problem and Continue resumes from the top of the page", { skip }, async () => {
  const page = await open("model=ready&voicelock=on&game=unplugged");
  await openFromSettings(page);
  await page.click(does("begin"));
  await page.waitForSelector('.game[data-scene="paused"]', { timeout: 12_000 });
  assert.equal(await focused(page), "resume", "keyboard lands on Continue");
  await says(page, ".game-title", "Paused. The microphone is closed.");
  await says(page, ".game-problem", "microphone");
  assert.ok(await page.isVisible(".game-pages .pages"));
  await page.click(does("resume"));
  await scene(page, "page");
  assert.equal(await page.evaluate(() => window.__preview.with.voice_game_says.what), "resume");
});

// ---------- Again, Next, and screen reader silence on inked words ----------

test("Again and Next talk to the app, and inking words does not spam the screen reader", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  await openFromSettings(page);
  await emit(page, "voice-game", {
    scene: "page", page: 0, of: 12, guests: [], isNoisy: false, inked: 0, hint: null, wind: 0.2, loud: {}, lines: [], outcome: null, problem: null,
  });
  await scene(page, "page");
  await says(page, "#spoken", "Read aloud");
  await page.evaluate(() => {
    window.spokenLog = [];
    new MutationObserver(() => {
      const text = document.getElementById("spoken").textContent.trim();
      if (text) window.spokenLog.push(text);
    }).observe(document.getElementById("spoken"), { childList: true, characterData: true, subtree: true });
  });
  for (let inked = 1; inked <= 6; inked += 1) {
    await emit(page, "voice-game", {
      scene: "page", page: 0, of: 12, guests: [], isNoisy: false, inked, hint: null, wind: 0.5, loud: {}, lines: [], outcome: null, problem: null,
    });
  }
  await page.waitForTimeout(100);
  assert.deepEqual(await page.evaluate(() => window.spokenLog), [], "not every inked word is announced");
  assert.equal((await page.$$(".game-words .is-ink")).length, 6);

  await page.click(does("again"));
  assert.equal(await page.evaluate(() => window.__preview.with.voice_game_says.what), "again");
  await page.click(does("next"));
  assert.equal(await page.evaluate(() => window.__preview.with.voice_game_says.what), "next");
});

// ---------- leaving in any way calls leave_voice_game once ----------

test("leaving the game in any way calls leave_voice_game once", { skip }, async () => {
  const page = await open("model=ready&voicelock=on");
  const ways = [
    () => page.click(`.game-corner ${does("leave")}`),
    () => page.keyboard.press("Escape"),
    () => page.click(does("place-home")),
    () => emit(page, "window-hidden"),
  ];
  for (const [at, leave] of ways.entries()) {
    await openFromSettings(page);
    await page.click(does("begin"));
    await scene(page, "room");
    await leave();
    await page.waitForSelector('.sheet[data-page="game"]', { state: "detached" });
    assert.equal(await asked(page, "leave_voice_game"), at + 1, `way ${at}`);
  }
});

// ---------- Russian, dark mode, narrow window, Reduce Motion ----------

test("every scene fits in light, dark, narrow, Russian and Reduce Motion without overflow", { skip }, async () => {
  const events = [
    null,
    { scene: "room", page: 0, of: 12, guests: [], isNoisy: false, inked: 0, hint: null, wind: 0, loud: {}, lines: [], outcome: null, problem: null },
    { scene: "comes", guest: "band", beaten: "neighbours", page: 8, of: 12, guests: ["radio", "cafe", "neighbours", "band"], isNoisy: true, inked: 0, hint: "louder", wind: 0, loud: {}, lines: [], outcome: null, problem: null },
    { scene: "missing", guest: "radio", page: 2, of: 12, guests: ["radio"], isNoisy: true, inked: 0, hint: null, wind: 0, loud: {}, lines: [], outcome: null, problem: null },
    { scene: "page", page: 6, of: 12, guests: ["radio", "cafe", "neighbours"], isNoisy: true, inked: 4, hint: "lost.neighbours", wind: 0.4, loud: {}, lines: [], outcome: null, problem: null },
    { scene: "done", verdict: "through", page: 6, of: 12, guests: ["radio", "cafe", "neighbours"], isNoisy: true, inked: 8, hint: null, wind: 0, loud: {}, lines: Array.from({ length: 7 }, (_, at) => ({ verdict: at === 2 ? "lost" : "through", height: 0.8, guests: [], understood: null })), outcome: null, problem: null },
    { scene: "paused", page: 6, of: 12, guests: ["radio", "cafe", "neighbours"], isNoisy: false, inked: 0, hint: null, wind: 0, loud: {}, lines: [], outcome: null, problem: { id: "teach.micMissing" } },
    { scene: "over", page: 11, of: 12, guests: ["radio", "cafe", "neighbours", "band", "goose"], isNoisy: false, inked: 0, hint: null, wind: 0, loud: {}, lines: Array.from({ length: 12 }, () => ({ verdict: "through", height: 0.9, guests: [], understood: null })), outcome: { understood: 151, words: 163, unwritten: 0, writing: 0, beaten: ["radio", "cafe", "neighbours", "band", "goose"] }, problem: null },
  ];
  for (const [language, colorScheme, width, height] of [
    ["en", "light", 1080, 760],
    ["en", "dark", 620, 560],
    ["ru", "light", 620, 560],
    ["ru", "dark", 1080, 760],
  ]) {
    const page = await open(`model=ready&voicelock=on&language=${language}`, { width, height, colorScheme, reducedMotion: "reduce" });
    if (width < 860) await page.click(does("open-list"));
    await openFromSettings(page);
    if (language === "ru") await says(page, ".game-title", "Услышит ли вас Ramble");
    for (const event of events) {
      if (event) {
        await emit(page, "voice-game", event);
        await scene(page, event.scene);
      }
      const overflow = await page.evaluate(() => {
        const box = document.querySelector(".game .scroller");
        return box.scrollWidth - box.clientWidth;
      });
      assert.ok(overflow <= 1, `${language} ${colorScheme} ${width}x${height} ${event?.scene ?? "front"}: sideways ${overflow}`);
    }
    await page.context().close();
  }
});
