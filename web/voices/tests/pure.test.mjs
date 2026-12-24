// What needs no browser: the plan of a round, and what is loud enough.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "node:test";

import { wav } from "../keep.js";
import { agreement, crc32, fitting, shareable, zip } from "../parcel.js";
import { FRAME, isGone, judge, mean, measure, trouble } from "../loud.js";
import { PART, nameOf, round, topic } from "../plan.js";

const read = async (name) => JSON.parse(await readFile(new URL(`../texts/${name}.json`, import.meta.url), "utf8"));
const texts = { ru: { sentences: await read("sentences-ru"), topics: await read("topics-ru") }, en: { sentences: await read("sentences-en"), topics: await read("topics-en") } };
const words = await read("words");
const consent = await read("consent");
const offered = await read("offer");

test("a round is quiet, music, loud, and a talk, half in each language", () => {
  const steps = round({ texts, languages: ["ru", "en"], used: {} });
  assert.deepEqual(steps.map((step) => step.kind), [...Array(PART).fill("read"), "music", ...Array(PART).fill("read"), "talk"]);
  for (const loud of [false, true]) {
    const part = steps.filter((step) => step.kind === "read" && step.loud === loud);
    assert.equal(part.filter((step) => step.language === "ru").length, PART / 2);
    assert.equal(part.length, PART);
  }
});

test("nobody reads a sentence twice before all were read once", () => {
  const all = Object.values(texts.en.sentences).flat().length;
  const used = {};
  for (let turn = 0; turn < Math.floor(all / (2 * PART)) - 2; turn += 1) {
    for (const step of round({ texts, languages: ["en"], used, talks: turn })) {
      if (step.kind === "music") continue;
      assert.equal(used[step.name], undefined, step.text);
      used[step.name] = 1;
    }
  }
});

test("when everything was read, the round goes on with what was read least", () => {
  const used = Object.fromEntries(Object.values(texts.ru.sentences).flat().map((text) => [nameOf("ru", text), 3]));
  const spare = texts.ru.sentences.work[5];
  used[nameOf("ru", spare)] = 2;
  const steps = Array.from({ length: 40 }, () => round({ texts, languages: ["ru"], used })).flat();
  assert.ok(steps.some((step) => step.text === spare));
});

test("the language of a talk changes with every talk", () => {
  assert.deepEqual([0, 1, 2].map((talks) => topic(texts, ["ru", "en"], {}, talks).language), ["ru", "en", "ru"]);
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
    const text = agreement(offered[language], { who: "W", contact: "C", country: "L", count: 3 });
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

test("music is loud enough when it is level with a quiet voice", () => {
  const quiet = { voice: -32, room: -62 };
  assert.equal(judge({ ...quiet, now: -61 }), "none");
  assert.equal(judge({ ...quiet, now: -48 }), "weak");
  assert.equal(judge({ ...quiet, now: -38 }), "good");
  assert.equal(judge({ ...quiet, now: -30 }), "good");
  assert.equal(judge({ ...quiet, now: -22 }), "strong");
  // A phone that lifts nothing hears everything 22 dB lower: the same answer.
  assert.equal(judge({ voice: -54, room: -84, now: -60 }), "good");
  assert.ok(isGone({ before: -36, room: -60 }));
  assert.ok(!isGone({ before: -36, room: -45 }));
  assert.ok(Math.abs(mean([-30, -30, -30]) + 30) < 1e-9);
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
