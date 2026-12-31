// What the page of Reed aloud decides, without a browser: doors, scenes,
// words, buttons, screen reader announcements, and card text.
//
//   node --test apps/desktop/tests/game-rules.test.mjs

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { fill } from "../ui/l10n.mjs";
import * as rules from "../ui/window/game-rules.mjs";
import * as place from "../ui/window/place.mjs";

const here = fileURLToPath(new URL(".", import.meta.url));
const textsDir = [
  process.env.RAMBLE_GAME_TEXTS,
  join(here, "../../../core/ramble-game/texts"),
  join(here, "../../../ramble-game/texts"),
  join(here, "../../../../ramble-game/texts"),
].find((dir) => dir && existsSync(join(dir, "words.json")));
const allWords = textsDir ? JSON.parse(readFileSync(join(textsDir, "words.json"), "utf8")) : null;

const WORDS = allWords?.en ?? {
  again: "Again",
  alone: "Go on without noise",
  "beaten.quiet": "Loud and clear.",
  "beaten.radio": "The radio is jealous.",
  begin: "Begin",
  cardAll: "The goose respects me now.",
  cardSome: "I read to the end.",
  cardWords: "{n} of {of} words, over a goose.",
  "comes.radio": "The radio joins in.",
  counting: "Ramble is still writing.",
  credits: "Music: Josh Woodward, CC BY 4.0, shortened.",
  done: "Done",
  door: "A reading game",
  endAll: "The goose respects you now.",
  endGoose: "The goose won this time.",
  endSome: "You read to the end.",
  endText: "Ramble understood {n} of {of} words.",
  endUnwritten: "It could not write {n} of the pages.",
  endWith: "Over the goose, Ramble wrote",
  endWithout: "Without knowing your voice",
  endWithoutNothing: "Without knowing your voice it would have written nothing.",
  front: "Can Ramble hear you over a goose?",
  frontPrivacy: "Your voice stays on this computer and is gone when you leave the page.",
  frontSpeakers: "It plays noise through your speakers, so take headphones off.",
  frontText: "Read a silly story aloud. After every second page somebody noisier joins in. It takes about two minutes.",
  go: "Continue",
  keepPicture: "Save the picture",
  leave: "Finish",
  listen: "Say nothing for a moment",
  lost: "That one got lost",
  "lost.radio": "The radio was louder. Once more, a little closer.",
  louder: "A little louder, please.",
  "missing.radio": "I can’t hear the radio.",
  missingText: "Turn the sound of this device up.",
  next: "Next",
  nextStory: "Next story",
  nudge: "Your turn: read the words above.",
  paused: "Paused. The microphone is closed.",
  pausedText: "The page starts again from the top.",
  readAloud: "Read aloud",
  roomText: "Talk as you always do. Nobody has to shout here.",
  roomTitle: "First, a quiet room.",
  story: "Your story: {word}",
  through: "That came through",
  title: "Reed aloud",
  trouble: "One moment",
};

const STORY = {
  index: 0,
  count: 6,
  id: "lift",
  title: "The goose in the lift",
  titles: ["The goose in the lift", "Grandma's start-up"],
  pages: [
    "Write to the landlord that there is a goose in the lift.",
    "Add that it isn't aggressive.",
    "Don't call it a problem.",
  ],
  end: ["What happens in the lift?", "What does the landlord say first?"],
  words: WORDS,
};

const say = (id, values) => (values ? fill(WORDS[id] ?? id, values) : (WORDS[id] ?? id));
const line = (sent) => (sent ? `${sent.id}${sent.with ? `: ${JSON.stringify(sent.with)}` : ""}` : "");

// ---------- the two doors ----------

test("the two doors open only when voice, both models and language allow it", () => {
  const ready = {
    voiceLock: { enabled: true, modelReady: true, profileReady: true, unreadable: false },
    model: { ready: true, previousReady: false },
    language: "en",
  };
  assert.equal(rules.mayPlay(ready), true);
  assert.equal(rules.mayPlay({ ...ready, language: "ru" }), true);
  assert.equal(rules.mayPlay({ ...ready, voiceLock: { ...ready.voiceLock, enabled: false } }), true, "known voice even when Voice Lock is off");
  assert.equal(rules.mayPlay({ ...ready, model: { ready: false, previousReady: true } }), true, "older speech model still writes");

  for (const blocked of [
    { voiceLock: { ...ready.voiceLock, profileReady: false } },
    { voiceLock: { ...ready.voiceLock, unreadable: true } },
    { voiceLock: { ...ready.voiceLock, modelReady: false } },
    { model: { ready: false, previousReady: false } },
    { language: "de" },
    { language: "he" },
    { language: "fr" },
  ]) {
    assert.equal(rules.mayPlay({ ...ready, ...blocked }), false, JSON.stringify(blocked));
  }
  assert.equal(rules.mayPlay(), false);
});

// ---------- the eight scenes ----------

test("front shows story, speakers, privacy, goose in the reeds and ink Begin", () => {
  const view = rules.viewOf(null, STORY);
  assert.equal(view.scene, "front");
  assert.equal(view.h1, "front");
  assert.deepEqual(view.texts.map(({ key }) => key), ["frontText", "story", "frontSpeakers"]);
  assert.equal(view.small, "frontPrivacy");
  assert.equal(view.face, null);
  assert.equal(view.showPages, false);
  assert.equal(view.showCornerLeave, false);
  assert.equal(view.isLive, false);
  assert.deepEqual(view.stage, { guests: ["goose"], playing: [], peeks: { goose: 0.94 } });
  assert.deepEqual(view.buttons, [
    { id: "begin", kind: "ink", does: "begin", isBusy: false },
    { id: "notNow", kind: "quiet", does: "leave" },
  ]);
  assert.equal(rules.viewOf(null, STORY, { isStarting: true }).buttons[0].isBusy, true);
});

test("room hushes with open microphone, top reeds and no bottom pills", () => {
  const view = rules.viewOf({ scene: "room", page: 0, of: 12, guests: [], isNoisy: false, lines: [] }, STORY);
  assert.equal(view.scene, "room");
  assert.equal(view.face, "hushes");
  assert.equal(view.cue, "listen");
  assert.equal(view.h1, "roomTitle");
  assert.equal(view.text, "roomText");
  assert.equal(view.showPages, true);
  assert.equal(view.showCornerLeave, true);
  assert.equal(view.isLive, true);
  assert.deepEqual(view.buttons, []);
});

test("comes shows the beaten line when present and raises the new guest", () => {
  const view = rules.viewOf({
    scene: "comes", guest: "radio", beaten: "quiet", page: 2, of: 12,
    guests: ["radio"], isNoisy: true, hint: "louder", lines: [],
  }, STORY);
  assert.equal(view.face, "hushes");
  assert.equal(view.cue, "listen");
  assert.equal(view.beaten, "beaten.quiet");
  assert.equal(view.h1, "comes.radio");
  assert.equal(view.hint, "louder");
  assert.deepEqual(view.stage.guests, ["radio"]);
  assert.deepEqual(view.stage.playing, ["radio"]);
  assert.equal(view.isLive, true);

  const withoutBeaten = rules.viewOf({ scene: "comes", guest: "cafe", beaten: null, guests: ["radio", "cafe"], isNoisy: false, lines: [] }, STORY);
  assert.equal(withoutBeaten.beaten, null);
  assert.deepEqual(withoutBeaten.stage.playing, []);
});

test("missing offers one soft pill to go on without noise", () => {
  const view = rules.viewOf({
    scene: "missing", guest: "radio", guests: ["radio"], isNoisy: true, lines: [],
  }, STORY);
  assert.equal(view.face, "sighs");
  assert.equal(view.cue, "trouble");
  assert.equal(view.h1, "missing.radio");
  assert.equal(view.text, "missingText");
  assert.equal(view.showPages, true);
  assert.equal(view.showCornerLeave, true);
  assert.deepEqual(view.buttons, [{ id: "alone", kind: "soft", does: "alone" }]);
  assert.equal(view.isLive, true);
});

test("page inks words by count, reserves hint room and shows two soft pills", () => {
  const view = rules.viewOf({
    scene: "page", page: 0, of: 12, guests: [], isNoisy: false, inked: 4, hint: "nudge", lines: [],
  }, STORY);
  assert.equal(view.face, "talks");
  assert.equal(view.cue, "readAloud");
  assert.equal(view.hasHintRoom, true);
  assert.equal(view.hint, "nudge");
  assert.equal(view.isLive, true);
  assert.deepEqual(view.buttons, [
    { id: "again", kind: "soft", does: "again" },
    { id: "next", kind: "soft", does: "next" },
  ]);
  const words = view.words.filter((one) => one.isWord);
  assert.equal(words.length, 12);
  assert.deepEqual(words.map((one) => one.isInk), [true, true, true, true, false, false, false, false, false, false, false, false]);
  assert.equal(view.words.map((one) => one.text).join(""), STORY.pages[0]);
});

test("done smiles or sighs, then keeps understood words ink and turns missed words pale", () => {
  const beforeWords = rules.viewOf({
    scene: "done", verdict: "through", page: 1, of: 12, inked: 3,
    lines: [{ verdict: "through", height: 0.8, guests: [], understood: null }],
  }, STORY);
  assert.equal(beforeWords.face, "smiles");
  assert.equal(beforeWords.cue, "through");
  assert.equal(beforeWords.pageIndex, 0, "done shows the page that just finished, even if event.page moved on");
  assert.ok(beforeWords.words.filter((one) => one.isWord).every((one) => one.isInk), "all ink while waiting for recognition");
  assert.deepEqual(beforeWords.buttons, []);

  const mask = [true, true, false, true, true, true, false, true, true, true, true, true];
  const afterWords = rules.viewOf({
    scene: "done", verdict: "through", page: 0, of: 12, inked: 12,
    lines: [{ verdict: "through", height: 0.82, guests: [], understood: mask }],
  }, STORY);
  assert.deepEqual(afterWords.words.filter((one) => one.isWord).map((one) => one.isInk), mask);

  const lost = rules.viewOf({
    scene: "done", verdict: "lost", page: 1, of: 12, inked: 2,
    lines: [
      { verdict: "through", height: 0.9, guests: [], understood: mask },
      { verdict: "lost", height: 0.2, guests: [], understood: null },
    ],
  }, STORY);
  assert.equal(lost.face, "sighs");
  assert.equal(lost.cue, "lost");
  assert.equal(lost.pageIndex, 1);
  assert.deepEqual(lost.words.filter((one) => one.isWord).map((one) => one.isInk), [true, true, false, false, false]);
});

test("paused closes the microphone, shows top reeds, ink Continue and any problem", () => {
  const problem = { id: "teach.micMissing" };
  const view = rules.viewOf({
    scene: "paused", page: 3, of: 12, guests: ["radio"], isNoisy: true, lines: [], problem,
  }, STORY);
  assert.equal(view.face, null);
  assert.equal(view.h1, "paused");
  assert.equal(view.text, "pausedText");
  assert.deepEqual(view.problem, problem);
  assert.equal(view.showPages, true);
  assert.equal(view.showCornerLeave, false);
  assert.equal(view.isLive, false);
  assert.deepEqual(view.stage.playing, []);
  assert.deepEqual(view.buttons, [
    { id: "go", kind: "ink", does: "resume", isBusy: false },
    { id: "leave", kind: "quiet", does: "leave" },
  ]);
});

test("end picks endAll, endGoose or endSome from beaten guests", () => {
  assert.equal(rules.endHeading(["radio", "cafe", "neighbours", "band", "goose"]), "endAll");
  assert.equal(rules.endHeading(["radio", "cafe", "neighbours", "band"]), "endGoose");
  assert.equal(rules.endHeading(["radio", "cafe", "goose"]), "endSome");
  assert.equal(rules.endHeading([]), "endSome");
});

test("end handles counting, the 10-second timeout, unwritten pages and the two goose texts", () => {
  const baseOver = {
    scene: "over", page: 11, of: 12, guests: rules.GUESTS, isNoisy: false, lines: [],
    outcome: { understood: 120, words: 140, unwritten: 0, writing: 2, beaten: rules.GUESTS },
  };
  const counting = rules.viewOf(baseOver, STORY);
  assert.equal(counting.h1, "endAll");
  assert.equal(counting.isCounting, true);
  assert.deepEqual(counting.count, { id: "counting" });
  assert.equal(counting.unwritten, null);
  assert.equal(counting.showPages, false);
  assert.equal(counting.showCornerLeave, false);
  assert.equal(counting.small, "credits");
  assert.equal(counting.isLive, false);
  assert.deepEqual(counting.buttons, [
    { id: "nextStory", kind: "ink", does: "next-story", isBusy: false },
    { id: "keepPicture", kind: "soft", does: "keep-picture", isDisabled: true },
    { id: "done", kind: "quiet", does: "leave" },
  ]);

  const timedOut = rules.viewOf(baseOver, STORY, { isTimedOut: true });
  assert.equal(timedOut.isCounting, false);
  assert.deepEqual(timedOut.count, { id: "endText", values: { n: 120, of: 140 } });
  assert.deepEqual(timedOut.unwritten, { id: "endUnwritten", values: { n: 2 } });
  assert.equal(timedOut.buttons[1].isDisabled, false);

  const allUnwritten = rules.viewOf({
    ...baseOver,
    outcome: { understood: 0, words: 0, unwritten: 12, writing: 0, beaten: [] },
  }, { ...STORY, end: "Single closing line." });
  assert.equal(allUnwritten.count, null);
  assert.deepEqual(allUnwritten.unwritten, { id: "endUnwritten", values: { n: 12 } });

  assert.equal(rules.gooseTexts(null), null);
  assert.equal(rules.gooseTexts({ withVoice: "   ", without: "anything" }), null);
  assert.deepEqual(rules.gooseTexts({ withVoice: "We accept the second goose.", without: "Accept goose." }), {
    withLabel: "endWith", withText: "We accept the second goose.",
    withoutLabel: "endWithout", withoutText: "Accept goose.",
  });
  assert.deepEqual(rules.gooseTexts({ withVoice: "We accept the second goose.", without: " ... " }), {
    withLabel: "endWith", withText: "We accept the second goose.",
    withoutLabel: "endWithoutNothing", withoutText: "",
  });
});

// ---------- screen reader ----------

test("screen reader hears cue and page, never every inked word", () => {
  const ctx = { say, line };
  const front = rules.viewOf(null, STORY);
  assert.equal(rules.announceOf(null, front, ctx), null);
  const frontErr = rules.viewOf(null, STORY, { problem: { id: "teach.micMissing" } });
  assert.equal(rules.announceOf(front, frontErr, ctx), "teach.micMissing");
  assert.equal(rules.announceOf(frontErr, frontErr, ctx), null, "same error is not repeated");

  const room = rules.viewOf({ scene: "room", lines: [] }, STORY);
  assert.match(rules.announceOf(front, room, ctx), /Say nothing for a moment\. First, a quiet room\./);
  assert.equal(rules.announceOf(room, room, ctx), null);

  const p0 = rules.viewOf({ scene: "page", page: 0, inked: 0, lines: [] }, STORY);
  assert.equal(rules.announceOf(room, p0, ctx), `Read aloud. ${STORY.pages[0]}`);
  // Words turning to ink must stay silent for a screen reader.
  let prev = p0;
  for (let inked = 1; inked <= 11; inked += 1) {
    const next = rules.viewOf({ scene: "page", page: 0, inked, lines: [] }, STORY);
    assert.equal(rules.announceOf(prev, next, ctx), null, `inked=${inked}`);
    prev = next;
  }
  const nudged = rules.viewOf({ scene: "page", page: 0, inked: 0, hint: "nudge", lines: [] }, STORY);
  assert.equal(rules.announceOf(p0, nudged, ctx), WORDS.nudge);
  assert.equal(rules.announceOf(nudged, nudged, ctx), null);

  const done = rules.viewOf({ scene: "done", verdict: "through", page: 0, lines: [{ verdict: "through", height: 0.8, understood: null }] }, STORY);
  assert.equal(rules.announceOf(prev, done, ctx), WORDS.through);
  const doneWritten = rules.viewOf({ scene: "done", verdict: "through", page: 0, lines: [{ verdict: "through", height: 0.9, understood: [true, true] }] }, STORY);
  assert.equal(rules.announceOf(done, doneWritten, ctx), null, "arriving understood words do not interrupt");

  const comes = rules.viewOf({ scene: "comes", guest: "radio", beaten: "quiet", guests: ["radio"], isNoisy: true, lines: [] }, STORY);
  assert.equal(rules.announceOf(done, comes, ctx), "Say nothing for a moment. Loud and clear. The radio joins in.");

  const paused = rules.viewOf({ scene: "paused", lines: [], problem: { id: "teach.micMissing" } }, STORY);
  assert.equal(rules.announceOf(comes, paused, ctx), "Paused. The microphone is closed. teach.micMissing");

  const overCounting = rules.viewOf({
    scene: "over", guests: rules.GUESTS, lines: [],
    outcome: { understood: 100, words: 120, unwritten: 0, writing: 1, beaten: rules.GUESTS.slice(0, 4) },
  }, STORY);
  assert.equal(rules.announceOf(done, overCounting, ctx), "The goose won this time. Ramble is still writing.");
  const overDone = rules.viewOf({
    scene: "over", guests: rules.GUESTS, lines: [],
    outcome: { understood: 151, words: 163, unwritten: 0, writing: 0, beaten: rules.GUESTS },
  }, STORY);
  assert.equal(rules.announceOf(overCounting, overDone, ctx), "The goose respects you now. Ramble understood 151 of 163 words.");
});

// ---------- postcard & place ----------

test("postcard text follows beaten guests and understood words", () => {
  const all = rules.cardContent({
    outcome: { understood: 151, words: 163, beaten: rules.GUESTS },
    story: STORY,
    lines: [{ verdict: "through", height: 0.9 }],
    say,
  });
  assert.deepEqual(all.words, {
    head: "The goose respects me now.",
    text: "151 of 163 words, over a goose.",
    game: "Reed aloud",
  });
  const some = rules.cardContent({
    outcome: { understood: 0, words: 0, beaten: ["radio"] },
    story: STORY,
    lines: [],
    say,
  });
  assert.equal(some.words.head, "I read to the end.");
  assert.equal(some.words.text, "");
});

test("game is a passing page without the Record button", () => {
  const game = { name: "game" };
  assert.equal(place.isPassing(game), true);
  assert.equal(place.isAlone(game), false);
  assert.equal(place.hasRecordButton(game), false);
  assert.equal(place.yieldsToAStart(game), false);
  assert.equal(place.yieldsToAnEnd(game), false);
  // Opened from the passing voice lesson returns to where the lesson was opened.
  const fromSettings = place.go(place.go(place.go(place.start, { name: "settings" }), { name: "voice" }), game);
  assert.deepEqual(place.leave(fromSettings).page, { name: "settings" });
});

// ---------- texts, tokens and untouched drawings ----------

test("every word key the game uses exists in English and Russian", { skip: !allWords && "ramble-game/texts/words.json not found" }, () => {
  const keys = [
    "again", "alone", "begin", "cardAll", "cardSome", "cardWords", "counting", "credits",
    "done", "door", "endAll", "endGoose", "endSome", "endText", "endUnwritten", "endWith",
    "endWithout", "endWithoutNothing", "front", "frontPrivacy", "frontSpeakers", "frontText",
    "go", "keepPicture", "leave", "listen", "lost", "missingText", "next", "nextStory", "notNow",
    "paused", "pausedText", "readAloud", "roomText", "roomTitle", "story", "through", "title", "trouble",
    ...rules.GUESTS.flatMap((guest) => [`comes.${guest}`, `missing.${guest}`, `beaten.${guest}`, `lost.${guest}`]),
    "beaten.quiet",
  ];
  for (const lang of ["en", "ru"]) {
    const missing = keys.filter((key) => !(key in allWords[lang]));
    assert.deepEqual(missing, [], lang);
    assert.ok(rules.storyLabel(allWords[lang].story).length > 3, lang);
  }
});

test("game.css uses tokens only and introduces no raw colour or rogue font size", () => {
  const css = readFileSync(new URL("../ui/window/game.css", import.meta.url), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
  assert.doesNotMatch(css, /#[0-9a-f]{3,8}\b/i, "no raw hex colour");
  assert.doesNotMatch(css, /\brgba?\s*\(/i, "no raw rgb/rgba colour");
  const sizes = [...css.matchAll(/font-size\s*:\s*([^;]+);/g)].map(([, value]) => value.trim());
  assert.deepEqual(sizes.filter((value) => value !== "1.875rem"), [], "only font-size already in setup.css");
});

test("folk.js and stage.js match web/voices/game except for their imports", () => {
  const webDir = join(here, "../../../web/voices/game");
  if (!existsSync(join(webDir, "folk.js"))) return;
  const stripImports = (path) => readFileSync(path, "utf8").replace(/^import\b[^\n]*\n/gm, "");
  for (const name of ["folk.js", "stage.js"]) {
    assert.equal(stripImports(new URL(`../ui/window/${name}`, import.meta.url)), stripImports(join(webDir, name)), name);
  }
});

// ---------- Whisper round and Two Languages round ----------

test("Two Languages round is offered only to somebody who dictates in two supported languages", () => {
  assert.equal(rules.twoLanguagePair([]), null);
  assert.equal(rules.twoLanguagePair(["en-US"]), null);
  assert.equal(rules.twoLanguagePair(["en-US", "en-GB"]), null);
  assert.equal(rules.twoLanguagePair(["en-US", "de-DE"]), null);
  assert.deepEqual(rules.twoLanguagePair(["en-US", "ru-RU"]), { from: "en", to: "ru" });
  assert.deepEqual(rules.twoLanguagePair(["ru_RU", "en_GB"]), { from: "ru", to: "en" });

  assert.deepEqual(rules.availableRounds({ dictationLanguages: ["en-US"] }), ["noise", "whisper"]);
  assert.deepEqual(rules.availableRounds({ dictationLanguages: ["en-US", "ru-RU"] }), ["noise", "whisper", "twoLanguages"]);
});

test("Whisper round keeps the goose asleep and never loses because of missed ASR words", () => {
  const set = {
    id: "library",
    title: "The sleeping library",
    pages: [{ id: "whisper-en-01", text: "Walk past the sleeping badger." }],
  };
  const front = rules.viewOf(null, set, { round: "whisper" });
  assert.equal(front.scene, "front");
  assert.equal(front.h1, "whisperFront");
  assert.deepEqual(front.stage, { guests: ["goose"], playing: [], peeks: {} });

  const whisperPage = rules.viewOf({
    round: "whisper", scene: "page", take: 1, of: 12, page: 0,
    delivery: "whispered", reedsAsleep: true, inked: 2, lines: [],
  }, set);
  assert.equal(whisperPage.face, "hushes");
  assert.equal(whisperPage.cue, "whisperNow");
  assert.deepEqual(whisperPage.stage.peeks, {});

  const wokePage = rules.viewOf({
    round: "whisper", scene: "page", take: 1, of: 12, page: 0,
    delivery: "whispered", reedsAsleep: false, inked: 2, hint: "whisperHint.woke", lines: [],
  }, set);
  assert.deepEqual(wokePage.stage.peeks, { goose: 0.94 });
  assert.equal(wokePage.hint, "whisperHint.woke");

  // Even when recognizer misses every single word, a slept whisper keeps all words ink and reed upright.
  const doneSlept = rules.viewOf({
    round: "whisper", scene: "done", verdict: "slept", take: 1, of: 12, page: 0, inked: 5,
    lines: [{ page: 0, delivery: "whispered", verdict: "slept", height: 0.92, understood: [false, false, false, false, false] }],
  }, set);
  assert.equal(doneSlept.cue, "whisperSlept");
  assert.equal(doneSlept.lines[0].verdict, "through");
  assert.ok(doneSlept.words.filter((one) => one.isWord).every((one) => one.isInk));

  const over = rules.viewOf({
    round: "whisper", scene: "over", of: 12, lines: [],
    outcome: { slept: 6, totalPages: 6, whisperWordsCaught: 19 },
  }, set);
  assert.equal(over.h1, "whisperEndAll");
  assert.deepEqual(over.count, { id: "whisperEndCount", values: { n: 6, of: 6 } });
  assert.deepEqual(over.bonusCount, { id: "whisperEndCaught", values: { n: 19 } });
});

test("the goose can wake up on every page", { skip: !allWords }, () => {
  const view = rules.viewOf({ round: "whisper", scene: "over", outcome: { slept: 0, totalPages: 6 } });
  assert.equal(view.count.values.n, 0);
  for (const language of ["en", "ru"]) {
    const words = allWords[language];
    assert.equal(words[view.h1], `${words.whisperWoke}.`);
  }
});

test("Two Languages round shows language pair tag, switch counts and screen reader summary", () => {
  const set = {
    id: "tuesday",
    title: "A very busy Tuesday",
    from: "en",
    to: "ru",
    pages: [{ id: "two-en-ru-01", text: "Tell my brother I am almost there, просто лифт стоит.", switchWord: 7 }],
  };
  const front = rules.viewOf(null, set, { round: "twoLanguages" });
  assert.equal(front.h1, "twoFront");
  assert.deepEqual(front.texts.map(({ key }) => key), ["twoFrontText", "twoSet"]);

  const page = rules.viewOf({
    round: "twoLanguages", scene: "page", page: 0, of: 6, from: "en", to: "ru", inked: 4, lines: [],
  }, set);
  assert.equal(page.cue, "twoCue");
  assert.equal(page.languageTag, "EN · RU");

  const over = rules.viewOf({
    round: "twoLanguages", scene: "over", page: 6, of: 6, from: "en", to: "ru", lines: [],
    outcome: { understood: 72, words: 84, switchesFollowed: 6, totalPages: 6, unwritten: 0, writing: 0 },
  }, set);
  assert.equal(over.h1, "twoEndAll");
  assert.deepEqual(over.bonusCount, { id: "twoEndSwitches", values: { n: 6, of: 6 } });
  const spoken = rules.announceOf(page, over, { say, line });
  assert.match(spoken, /Ramble kept up with every switch/);
  assert.match(spoken, /followed 6 of 6 language switches/);
});

test("Whisper and Two Languages decks exist with 12 pages per language and matching word keys", { skip: !textsDir && "ramble-game/texts not found" }, () => {
  for (const name of ["whisper-en.json", "whisper-ru.json", "two-en-ru.json", "two-ru-en.json"]) {
    const sets = JSON.parse(readFileSync(join(textsDir, name), "utf8"));
    assert.equal(sets.length, 2, name);
    const pages = sets.flatMap((s) => s.pages);
    assert.equal(pages.length, 12, name);
    for (const page of pages) {
      assert.ok(page.id && page.text && !page.text.includes("!"), `${name}:${page.id}`);
    }
  }
  const extraKeys = [
    "round", "round.noise", "round.whisper", "round.twoLanguages",
    "whisperFront", "whisperFrontText", "whisperSet", "whisperSayAloud", "whisperNow",
    "whisperSpoken", "whisperSlept", "whisperWoke", "whisperHint.woke", "whisperHint.nudge",
    "whisperEndAll", "whisperEndSome", "whisperEndCount", "whisperEndCaught", "whisperNextSet",
    "twoFront", "twoFrontText", "twoSet", "twoCue", "twoEndAll", "twoEndSome", "twoEndSwitches", "twoNextSet",
  ];
  for (const lang of ["en", "ru"]) {
    const missing = extraKeys.filter((k) => !(k in allWords[lang]));
    assert.deepEqual(missing, [], lang);
  }
});
