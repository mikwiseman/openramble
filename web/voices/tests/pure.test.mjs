// What needs no browser: what is read, the rules of the game, and what is loud enough.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "node:test";

import { wav } from "../keep.js";
import { agreement, crc32, fitting, shareable, zip } from "../parcel.js";
import { comer, expected, areGone, GUESTS, guestsAt, PACE, PAGES, Reader, result, shares, tune, UNDER } from "../game/rules.js";
import { FRAME, mean, measure, trouble } from "../loud.js";
import { choose, nameOf, topic } from "../plan.js";

const read = async (name) => JSON.parse(await readFile(new URL(`../texts/${name}.json`, import.meta.url), "utf8"));
const texts = { ru: { sentences: await read("sentences-ru"), topics: await read("topics-ru") }, en: { sentences: await read("sentences-en"), topics: await read("topics-en") } };
const stories = Object.fromEntries(await Promise.all(["ru", "en"].map(async (one) => [one, await read(`../game/stories-${one}`)])));
const words = await read("words");
const consent = await read("consent");
const offered = await read("offer");

/** As many sentences as a story has pages. */
const WHOLE = (GUESTS.length + 1) * PAGES;

test("nobody reads a sentence twice before all were read once", () => {
  const all = Object.values(texts.en.sentences).flat().length;
  const used = {};
  for (let turn = 0; turn < Math.floor(all / WHOLE); turn += 1) {
    for (const { name, text } of choose(texts.en.sentences, "en", WHOLE, used)) {
      assert.equal(used[name], undefined, text);
      used[name] = 1;
    }
  }
});

test("when everything was read, it goes on with what was read least", () => {
  const used = Object.fromEntries(Object.values(texts.ru.sentences).flat().map((text) => [nameOf("ru", text), 3]));
  const spare = texts.ru.sentences.work[5];
  used[nameOf("ru", spare)] = 2;
  assert.equal(choose(texts.ru.sentences, "ru", WHOLE, used)[0].text, spare);
  const talks = Object.fromEntries(texts.ru.topics.slice(1).map(([text]) => [nameOf("ru", text), 1]));
  assert.equal(topic(texts.ru.topics, "ru", talks).text, texts.ru.topics[0][0]);
});

test("every story has a page for everybody, short enough for one breath of attention, and an open end", () => {
  assert.deepEqual(stories.ru.map(({ id }) => id), stories.en.map(({ id }) => id));
  for (const [language, all] of Object.entries(stories)) for (const { id, title, pages, end } of all) {
    assert.ok(title && pages.length === WHOLE && end.length === 4, `${language} ${id}`);
    for (const page of pages) assert.ok(page.length >= 45 && page.length <= 100, `${language} ${id}: ${page.length} letters in "${page}"`);
    assert.equal(new Set(pages).size, WHOLE);
  }
  for (const table of Object.values(words)) for (const guest of GUESTS) for (const kind of ["comes", "beaten", "lost", "missing"]) assert.ok(table[`${kind}.${guest}`], `${kind}.${guest}`);
});

test("every text is there once and has a name of its own", () => {
  for (const [language, { sentences, topics }] of Object.entries(texts)) {
    const all = [...Object.values(sentences).flat(), ...topics.map(([text]) => text)];
    assert.equal(new Set(all).size, all.length);
    assert.equal(new Set(all.map((text) => nameOf(language, text))).size, all.length);
    assert.ok(topics.every((topic) => topic.length === 4));
  }
});

test("both languages say the same things, and every form of a number", () => {
  const plain = (table) => new Set(Object.keys(table).map((id) => id.split("#")[0]));
  assert.deepEqual(plain(words.ru), plain(words.en));
  for (const [language, table] of Object.entries(words)) {
    const counted = new Set(Object.keys(table).filter((id) => id.includes("#")).map((id) => id.split("#")[0]));
    const forms = new Intl.PluralRules(language).resolvedOptions().pluralCategories;
    for (const id of counted) for (const form of forms) assert.ok(table[`${id}#${form}`], `${language} ${id}#${form}`);
  }
  assert.deepEqual(consent.ru.documents.map(({ id, parts }) => [id, parts.length]), consent.en.documents.map(({ id, parts }) => [id, parts.length]));
});

test("a guest's page says the same in both languages, and nothing is left open in it", () => {
  const shape = (page) => Object.entries(page).map(([id, one]) => [id, Array.isArray(one) ? one.length : Object.keys(one).length * (typeof one === "object")]);
  assert.deepEqual(shape(offered.ru), shape(offered.en));
  for (const language of ["ru", "en"]) {
    const text = agreement(offered[language], { who: "W", name: "N", contact: "C", country: "L", count: 3 });
    assert.ok(!/[{}[\]]/.test(text), text);
    assert.ok(text.includes("18"));
  }
});

test("a guest shares only what nobody else is heard in", () => {
  const take = { kind: "read", state: "ready", noise: { kind: "none" } };
  const others = [
    { kind: "talk" }, { state: "open" }, { state: "sent" }, { cut: true },
    { noise: { kind: "song", from: "other" } }, { noise: { kind: "cafe", from: "other" } },
  ].map((change) => ({ ...take, ...change }));
  const ours = { ...take, noise: { kind: "song", from: "this" } };
  assert.deepEqual(shareable([take, ...others, ours]), [take, ours]);
});

const frames = (seconds, level) => Array(Math.round(seconds / FRAME)).fill(level);

test("a sentence that was read is taken, and one that was not is asked for again", () => {
  const text = "Please check the figures in the third table.";
  const spoken = [...frames(0.5, -62), ...frames(2.4, -30), ...frames(0.5, -62)];
  assert.equal(trouble({ levels: spoken, peaks: 0, text }), null);
  assert.equal(trouble({ levels: spoken, peaks: 0.01, text }), "close");
  assert.equal(trouble({ levels: frames(3, -62), peaks: 0, text }), "little");
  assert.equal(trouble({ levels: [...frames(3, -62), ...frames(0.6, -30)], peaks: 0, text }), "little");
  assert.equal(trouble({ levels: frames(3, -120), peaks: 0, text }), "silent");
  assert.equal(trouble({ levels: [], peaks: 0, text }), "silent");
  assert.ok(Math.abs(measure(spoken).spoken - 2.4) < 0.01);
});

test("somebody joins in after every second page, and all together are as loud as they should be", () => {
  assert.deepEqual([0, 1].map((at) => guestsAt(at)), [[], []]);
  assert.deepEqual(Array.from({ length: WHOLE }, (_, at) => comer(at)).filter(Boolean), GUESTS);
  assert.deepEqual(guestsAt(WHOLE - 1), GUESTS);
  const share = shares(GUESTS);
  assert.ok(Math.abs(Math.hypot(...Object.values(share)) - 1) < 1e-9);
  assert.equal(Math.max(...Object.values(share)), share.goose, "the new one stands out");
});

const PAGE = "The residents have voted. Nineteen for the goose, two for the stairs, and one for a second goose.";
/** Lets a reader hear `seconds` of `level` over `noise`. */
const hears = (reader, seconds, level, noise, isQuiet = false) => { for (const one of frames(seconds, level)) if (!reader.verdict) reader.feed(one, noise, isQuiet); return reader; };

test("a page is over when it was read and it is quiet again, for slow readers and for fast ones", () => {
  for (const [pace, noise] of [11, PACE, 19].flatMap((one) => [[one, -62], [one, -44]])) {
    const isQuiet = noise === -62;
    const reader = new Reader(PAGE);
    const long = PAGE.length / pace;
    // Two breaths in the middle of it end nothing.
    for (let part = 0; part < 3; part += 1) {
      hears(reader, long / 3, -30, noise, isQuiet);
      assert.equal(reader.verdict, null);
      if (part < 2) hears(reader, 0.6, noise, noise, isQuiet);
    }
    assert.equal(hears(reader, 2.7, noise, noise, isQuiet).verdict, "through", `${pace} letters a second`);
    if (isQuiet) assert.ok(Math.abs(reader.read - pace) < 0.5, "how fast somebody reads is learned in quiet");
  }
});

test("half a page is lost, noise alone is nothing, and an empty page waits", () => {
  assert.equal(hears(hears(new Reader(PAGE), 2, -30, -44), 3, -44, -44).verdict, "lost");
  assert.equal(hears(new Reader(PAGE), 20, -43, -44).verdict, null);
  assert.equal(hears(new Reader(PAGE), 20, -60, -62, true).verdict, null);
  const reader = hears(new Reader(PAGE), 3, -30, -44);
  assert.ok(reader.inked > 6 && reader.inked < reader.words);
  assert.ok(hears(new Reader(PAGE), 20, -30, -44).inked < reader.words, "the last word waits");
});

test("a page that was read louder stands taller", () => {
  const height = (level) => hears(new Reader(PAGE), 6, level, -44).height;
  assert.ok(height(-24) > height(-32) && height(-32) > height(-40));
  assert.ok(height(-24) <= 1 && height(-40) > 0);
});

test("the noise finds its own loudness in two steps, on any computer", () => {
  for (const way of [-30, -12, 3]) for (const guest of GUESTS) {
    const [room, voice] = [-62, -32];
    let volume = 0.14;
    const hear = () => 10 * Math.log10(10 ** (room / 10) + 10 ** ((-17 + 20 * Math.log10(volume) + way) / 10));
    for (let turn = 0; turn < 3; turn += 1) volume = tune({ heard: hear(), room, voice, volume, under: UNDER[guest] }).volume;
    const wanted = voice - UNDER[guest];
    if (volume < 1) assert.ok(Math.abs(hear() - wanted) < 1.5, `${guest} over ${way}: ${hear()}`);
    else assert.ok(-17 + way < wanted + 1, "it plays as loud as it can");
  }
  assert.equal(tune({ heard: -61, room: -62, voice: -32, volume: 1, under: 10 }).isThere, false);
});

test("sound that was turned off is noticed, and a pause in a song isn't", () => {
  const wanted = expected([-34, -36, -90], -8, -62);
  assert.ok(Math.abs(wanted + 42) < 0.5, "the loudest of the last moments counts, because sound arrives late");
  assert.ok(areGone({ heard: frames(1.2, -62), wanted, room: -62 }));
  assert.ok(!areGone({ heard: frames(1.2, -46), wanted, room: -62 }));
  assert.ok(!areGone({ heard: frames(1.2, -62), wanted: expected([-90], -8, -62), room: -62 }));
});

test("beaten is who was there while a page came through", () => {
  const lines = Array.from({ length: WHOLE }, (_, at) => ({ verdict: at === 10 || at === 11 || at === 4 ? "lost" : "through", height: 0.5 }));
  assert.deepEqual(result(lines), { through: WHOLE - 3, of: WHOLE, beaten: ["radio", "cafe", "neighbours", "band"] });
});

test("the WAV holds every sample", async () => {
  const parts = [Int16Array.of(1, -2, 32767), Int16Array.of(-32768)];
  const bytes = Buffer.from(await new Blob(wav(parts, { rate: 48_000 })).arrayBuffer());
  assert.equal(bytes.length, 52);
  assert.equal(bytes.toString("latin1", 0, 4) + bytes.toString("latin1", 8, 16), "RIFFWAVEfmt ");
  assert.equal(bytes.readUInt32LE(24), 48_000);
  assert.equal(bytes.readUInt32LE(40), 8);
  assert.deepEqual([44, 46, 48, 50].map((at) => bytes.readInt16LE(at)), [1, -2, 32767, -32768]);
});

test("a file is a ZIP with the right sums, and a long evening goes into several", async () => {
  const words = new TextEncoder().encode("123456789");
  assert.equal(crc32([words.subarray(0, 4), new DataView(words.buffer, 4)]), 0xcbf43926);
  const bytes = Buffer.from(await zip([{ name: "a/1.txt", body: new Blob([words]), crc: 0xcbf43926 }]).arrayBuffer());
  assert.equal(bytes.readUInt32LE(14), 0xcbf43926);
  assert.equal(bytes.toString("latin1", 30, 46), "a/1.txt123456789");
  assert.equal(bytes.readUInt32LE(bytes.length - 6), 46, "where the list begins");
  const talk = { seconds: 300, rate: 48_000 };
  assert.deepEqual([fitting([talk, talk, talk], 60e6).length, fitting([talk], 1e6).length, fitting([talk, talk], 60e6).length], [2, 1, 2]);
});
