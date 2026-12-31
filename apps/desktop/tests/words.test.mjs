// The words of the desktop app, the Android app and the browser version, in
// every language: node --test apps/desktop/tests/words.test.mjs
//
// What a translator or an engineer overlooks and a script can see: a string
// that is missing or still in English, a place for a value that got lost, a
// plural form a language needs, foreign quotes, stray spaces, a long button.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";

const read = (path) => readFileSync(new URL(`../../../${path}`, import.meta.url), "utf8");
const desktop = "apps/desktop/src-tauri/l10n";
const android = "apps/android/app/src/main/res";

/** The quotes of each language, the opening one and the closing one. */
const quotes = {
  bg: "„“", cs: "„“", da: "»«", de: "„“", el: "«»", en: "“”", es: "«»", et: "„“", fi: "””", fr: "«»", he: "״״", hr: "„”", hu: "„”",
  it: "“”", lt: "„“", lv: "„”", mt: "“”", nl: "“”", pl: "„”", pt: "“”", ro: "„”", ru: "«»", sk: "„“", sl: "»«", sv: "””", uk: "«»",
};
const languages = Object.keys(quotes);

/** Android's strings by name, a plural's as `name#form`, with the escapes undone. */
function resources(language) {
  const folder = language === "en" ? "values" : `values-${language === "he" ? "iw" : language}`;
  const file = read(`${android}/${folder}/strings.xml`).replace(/<!--[\s\S]*?-->/g, "");
  const text = (raw) => raw.replace(/\\(.)/g, "$1").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
  const strings = {};
  for (const [, name, more, raw] of file.matchAll(/<string name="([^"]+)"([^>]*)>([\s\S]*?)<\/string>/g)) {
    if (!more.includes('translatable="false"')) strings[name] = text(raw);
  }
  for (const [, name, items] of file.matchAll(/<plurals name="([^"]+)"[^>]*>([\s\S]*?)<\/plurals>/g)) {
    for (const [, form, raw] of items.matchAll(/<item quantity="([^"]+)">([\s\S]*?)<\/item>/g)) strings[`${name}#${form}`] = text(raw);
  }
  return strings;
}

const notes = JSON.parse(read(`${desktop}/notes.json`));
const browser = JSON.parse(read("web/ramble/words.json"));
const tables = {
  desktop: Object.fromEntries(languages.map((code) => [code, JSON.parse(read(`${desktop}/${code}.json`))])),
  android: Object.fromEntries(languages.map((code) => [code, resources(code)])),
  browser,
};
const whole = (id) => id.split("#")[0];
// What a translation may leave out, because it is the same in every language.
const kept = (id) => notes[whole(id)] === "KEEP";

/** Calls `look` with every string of every place and language, and lists what it returns. */
function faults(look) {
  const found = [];
  for (const [place, table] of Object.entries(tables)) {
    for (const code of languages) {
      for (const [id, text] of Object.entries(table[code])) {
        const english = table.en[id] ?? table.en[`${whole(id)}#other`];
        const fault = look({ place, code, id, text, english });
        if (fault) found.push(`${place} ${code} ${id}: ${fault === true ? text : fault}`);
      }
    }
  }
  return found;
}

test("all three places speak the same twenty-six languages", () => {
  assert.equal(languages.length, 26);
  assert.deepEqual(Object.keys(browser).sort(), languages);
  const files = readdirSync(new URL(`../../../${desktop}/`, import.meta.url)).filter((name) => name !== "notes.json");
  assert.deepEqual(files.map((name) => name.replace(".json", "")).sort(), languages);
});

test("every language has every string", () => {
  for (const [place, table] of Object.entries(tables)) {
    const ids = (code) => [...new Set(Object.keys(table[code]).filter((id) => !kept(id)).map(whole))].sort();
    assert.ok(ids("en").length > 15, `${place}: the scan no longer reads the strings`);
    for (const code of languages) assert.deepEqual(ids(code), ids("en"), `${place} ${code}`);
  }
});

test("every place for a value is kept", () => {
  const places = (text) => (text.match(/\{\w+\}|%\d\$[sd]|%%/g) ?? []).sort().join(" ");
  assert.deepEqual(faults(({ text, english }) => english === undefined || places(text) !== places(english)), []);
});

test("a counted string has every form that whole numbers ask for", () => {
  for (const [place, table] of Object.entries(tables)) {
    for (const code of languages) {
      const rules = new Intl.PluralRules(code);
      // "many" of the Romance languages starts at a million: "other" says it well enough.
      const needed = new Set(["other", ...Array.from({ length: 1000 }, (_, n) => rules.select(n))]);
      // Hebrew writes two with its number, in the form of all the others.
      if (code === "he") needed.delete("two");
      for (const id of new Set(Object.keys(table[code]).filter((id) => id.includes("#")).map(whole))) {
        for (const form of needed) assert.ok(`${id}#${form}` in table[code], `${place} ${code} ${id}#${form}`);
      }
    }
  }
});

test("nothing is left in English", () => {
  // Words that really are the same in one language or another, and names.
  const shared = new Set(
    "Auto Backspace Chat Code Email General Guide Home MB Microphone No Normal Original Pause Post Privacy Ramble Return Snippets Spec Standard Start Stop System Version min".split(" "),
  );
  // Hebrew is not a language Ramble hears, so what its reader is asked to say stays English.
  const said = (code, id) => code === "he" && ["try.sentencePhrase", "terms.heardExample"].includes(id);
  const look = ({ code, id, text, english }) =>
    code !== "en" && text === english && !kept(id) && !said(code, id) && id !== "key.paste" &&
    (text.replace(/\{\w+\}|%\d\$[sd]|Voice Lock/g, "").match(/\p{L}{2,}/gu) ?? []).some((word) => !shared.has(word));
  assert.deepEqual(faults(look), []);
});

test("spaces and dots are set with care", () => {
  // French has a space before a high mark and inside its quotes: one that does not break the line there.
  const french = /[^\u00a0\u202f][;:!?»](?=\s|$)|«[^\u00a0\u202f]/;
  const look = ({ code, text }) =>
    text !== text.trim() || /\s\s|\.\.\.| [,.;:!?](?:\s|$)/.test(text) || (code === "fr" && french.test(text));
  assert.deepEqual(faults(look), []);
});

test("every language uses its own quotes", () => {
  const look = ({ code, id, text }) =>
    !kept(id) && (/["'‘]/.test(text) || (text.match(/[“”„«»״]/g) ?? []).some((mark) => !quotes[code].includes(mark)));
  // Hebrew's abbreviations are written with the same mark as its quotes.
  assert.deepEqual(faults(look), []);
});

test("a button says it as briefly as its language allows", () => {
  // In the desktop app `pill` makes them, and in the browser they stand in the page.
  // Some stand in a constant first, because what a screen reader says begins with the same word.
  const made = readdirSync(new URL("../ui/window/", import.meta.url)).filter((name) => name.endsWith(".js")).flatMap((name) => {
    const code = read(`apps/desktop/ui/window/${name}`);
    const kept = [...code.matchAll(/\bconst (\w+) = ((?:app\.)?say\.label\([^()]*\));/g)];
    return [...code.matchAll(/\b(?:pill|copyPill)\(\{[^{}]*?\blabel: ((?:app\.)?say\.label\([^()]*\)|\w+\b)/g)]
      .flatMap(([, label]) => (/^\w+$/.test(label) ? kept.filter(([, one]) => one === label).map(([, , said]) => said) : [label]))
      .flatMap((label) => [...label.matchAll(/"([a-z][A-Za-z]*(?:\.[A-Za-z]+)?)"/g)]);
  });
  const standing = [...read("web/ramble/index.html").matchAll(/<button[^>]*data-(?:label|say)="([^"]+)"/g)];
  const buttons = new Set([...made, ...standing].map(([, id]) => id));
  assert.ok(made.length > 40 && standing.length > 5, `the scan no longer finds the buttons: ${made.length} and ${standing.length}`);
  // A third longer than English, and room for the word endings of a short one.
  const long = ({ place, code, id, text, english }) => {
    // Read aloud beside three dots, never drawn; "Lisää" alone also means "Add".
    if (place === "android" && code === "fi" && id === "action_more") return false;
    // Dutch has no shorter word for Undo: Windows says it so too.
    if (code === "nl" && id === "window.undo") return false;
    return (buttons.has(id) || /^action_/.test(id)) && text.length > english.length * 1.3 + 8;
  };
  assert.deepEqual(faults(long), []);
});

test("the Android keyboard picker uses the same translated name as Settings", () => {
  const manifest = read("apps/android/app/src/main/AndroidManifest.xml");
  const service = manifest.match(/<service\b[^>]*OpenRambleImeService"[^>]*>/)?.[0];
  assert.match(service, /android:label="@string\/settings_keyboard_name"/);
});

// A microphone recording is a dictation. With Keep set to Never, even at
// the time limit, the words are offered for copying without a History entry.
test("neither Stop nor the time limit promises to save a recording", () => {
  const saves = {
    en: /kept|keeps/iu,
    bg: /запазен|запазва/iu,
    cs: /uložená|uloží/iu,
    da: /gemt|gemmer/iu,
    de: /erhalten|speichert/iu,
    el: /διατηρηθεί|διατηρεί/iu,
    es: /conservará|conserva/iu,
    et: /jääb alles|säilitab/iu,
    fi: /säilyy|säilyttää/iu,
    fr: /conservé|conserve/iu,
    he: /תישמר|שומר/iu,
    hr: /sačuvana|čuva/iu,
    hu: /megmarad|megtartja/iu,
    it: /conservata|salva/iu,
    lt: /išsaugotas|išsaugo/iu,
    lv: /saglabāts|saglabā/iu,
    mt: /iżommha|jżommha/iu,
    nl: /bewaard|bewaart/iu,
    pl: /zachowane|zachowuje/iu,
    pt: /mantida|salva/iu,
    ro: /păstrată|păstrează/iu,
    ru: /сохранится|сохраняет/iu,
    sk: /uložená|uloží/iu,
    sl: /ohrani/iu,
    sv: /sparas|sparar/iu,
    uk: /збережено|зберігає/iu,
  };
  const promises = [];
  for (const [code, verb] of Object.entries(saves)) {
    for (const id of ["live.endsSoon", "window.stop"]) {
      if (verb.test(tables.desktop[code][id])) promises.push(`${code} ${id}`);
    }
  }
  assert.deepEqual(promises, []);
});

test("search names Settings as it appears in the window", () => {
  const differs = ({ settings, "window.finds": heading }) => !heading.includes(settings);
  assert.deepEqual(languages.filter((code) => differs(tables.desktop[code])), []);
});

test("a memory error points to the retry button in this tab", () => {
  assert.deepEqual(languages.filter((code) => !browser[code]["web.memory"].includes(tables.desktop[code]["voice.retry"])), []);
});

test("the count in Walk and the recording tab use the same word for bookmarks", () => {
  const name = (count) => count.split(/[,:]/)[0].trim();
  const differs = (code) => name(tables.android[code].flags_count) !== name(tables.desktop[code]["recording.moments"]);
  assert.deepEqual(languages.filter(differs), []);
});
