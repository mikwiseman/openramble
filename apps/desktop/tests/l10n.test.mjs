// What the pages do with the language tables: node --test apps/desktop/tests/l10n.test.mjs
//
// The tables themselves (every language fits the English one, the samples are
// what the app really writes, the choice is remembered) are tested where they
// live, in src-tauri/src/l10n.rs. This file tests the pages' half, ui/l10n.mjs,
// and that the pages and the tables name the same strings.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import { dayBefore, fill, formOf, labelCase, words } from "../ui/l10n.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const english = JSON.parse(read("../src-tauri/l10n/en.json"));
const russian = JSON.parse(read("../src-tauri/l10n/ru.json"));

/** The page the app's side would send for a language. */
const page = (language, strings, more = {}) => ({
  language,
  locale: language,
  direction: language === "he" ? "rtl" : "ltr",
  strings: { ...english, ...strings },
  languages: [],
  ...more,
});
// Intl puts a no-break space between a number and its unit.
const plain = (text) => text.replace(/[\u00a0\u202f\u2009]/g, " ");

test("labels keep the translator’s spelling, casing and shortcut names", () => {
  for (const label of ["Download", "Start at sign-in", "Voice Lock", "Right Ctrl", "Загрузить", "İndir"]) {
    assert.equal(labelCase(label), label);
  }
});

test("a label is a state or an action, so it does not trail off", () => {
  assert.equal(labelCase("Writing…"), "Writing");
  assert.equal(labelCase(" Writing..."), "Writing");
});

test("a value goes into its named place, as it was written", () => {
  assert.equal(fill("{received} of {total}", { total: "639 MB", received: "211" }), "211 of 639 MB");
  assert.equal(fill("{a}{a}", { a: "{b}", b: "no" }), "{b}{b}");
  // A hole can be seen, and a name an object happens to have is not a value.
  assert.equal(fill("a {missing} b { c", { x: "y" }), "a {missing} b { c");
  assert.equal(fill("{toString}", {}), "{toString}");
});

test("a label preserves translated words and inserted values", () => {
  const say = words(page("en", {}));
  assert.equal(say.say("wizard.downloadNote", { size: "494 MB" }), "One 494 MB download. No account.");
  assert.match(say.label("take.copied", { shortcut: "Ctrl+V" }), /Ctrl\+V/);
  assert.equal(say.label("take.listening"), "Listening");
});

test("in a right-to-left language each value keeps its own direction", () => {
  const say = words(page("he", {}));
  assert.equal(say.say("take.onClipboard", { shortcut: "Ctrl+V" }), english["take.onClipboard"].replace("{shortcut}", "⁨Ctrl+V⁩"));
  // Left to right, nothing is added.
  assert.equal(words(page("en", {})).say("take.onClipboard", { shortcut: "Ctrl+V" }), "Copied. Press Ctrl+V to paste.");
});

test("a language without a string says it in English, and an unknown id shows", () => {
  const say = words(page("sv", {}));
  assert.equal(say.say("cancel"), english.cancel);
  assert.equal(say.say("no.such.string"), "no.such.string");
  assert.equal(words(page("ru", russian)).say("cancel"), russian.cancel);
});

// No string in the app depends on a number yet, so the scheme is tested on a
// table of its own: one entry per form, named as Intl.PluralRules names it.
const counted = {
  en: { "files#one": "{n} file", "files#other": "{n} files" },
  ru: { "files#one": "{n} файл", "files#few": "{n} файла", "files#many": "{n} файлов", "files#other": "{n} файла" },
};

test("a number picks the form its language uses", () => {
  const form = (language, n) => formOf(counted[language], "files", n, language);
  assert.deepEqual([1, 2, 5, 21].map((n) => form("en", n)), ["files#one", "files#other", "files#other", "files#other"]);
  assert.deepEqual(
    [1, 2, 4, 5, 11, 12, 21, 22, 25, 101, 1.5].map((n) => form("ru", n)),
    ["one", "few", "few", "many", "many", "many", "one", "few", "many", "one", "other"].map((name) => `files#${name}`),
  );
});

test("a form the table does not have falls to the other one", () => {
  // Hebrew has a form for two; a table that gives only `one` and `other` still answers.
  assert.equal(formOf(counted.en, "files", 2, "he"), "files#other");
  assert.equal(formOf(counted.en, "files", 1, "he"), "files#one");
});

test("the counted string is said with its number in the language's own digits", () => {
  const ru = words(page("ru", counted.ru));
  assert.equal(ru.count("files", 1), "1 файл");
  assert.equal(ru.count("files", 3), "3 файла");
  assert.equal(plain(ru.count("files", 12500)), "12 500 файлов");
  const en = words(page("en", counted.en));
  assert.equal(en.count("files", 1), "1 file");
  assert.equal(en.count("files", 12500), "12,500 files");
});

test("sizes are written in the language's own units", () => {
  assert.equal(plain(words(page("en", {})).size(639_000_000)), "639 MB");
  assert.equal(plain(words(page("ru", russian)).size(639_000_000)), "639 МБ");
  assert.equal(plain(words(page("en", {})).size(1_250_000_000)), "1.25 GB");
  assert.equal(plain(words(page("ru", russian)).size(1_250_000_000)), "1,25 ГБ");
  assert.equal(words(page("en", {})).size(0), "");
});

test("a time is written in the language's own units", () => {
  assert.equal(plain(words(page("en", {})).minutes(0.5)), "30 sec");
  assert.equal(plain(words(page("en", {})).minutes(45.4)), "45 min");
  assert.equal(plain(words(page("en", {})).minutes(60)), "60 min");
  assert.equal(plain(words(page("en", {})).minutes(72)), "1.2 hr");
  assert.equal(plain(words(page("ru", russian)).minutes(45)), "45 мин");
  assert.equal(plain(words(page("ru", russian)).minutes(72)), "1,2 ч");
});

test("a day is named the way the language names it, today with its own word", () => {
  const day = new Date(2026, 11, 3, 12);
  assert.equal(words(page("en", {}, { locale: "en-US" })).day(day, "short"), "Dec 3");
  assert.equal(words(page("en", {}, { locale: "en-US" })).day(day, "long"), "Thursday, December 3");
  assert.equal(words(page("ru", russian)).day(day, "long"), "Четверг, 3 декабря");
  assert.equal(words(page("en", {})).today(), "Today");
  assert.equal(words(page("ru", russian)).today(), "Сегодня");
});

test("a day in History has a name, a weekday, or a year", () => {
  const now = new Date(2026, 11, 22, 9);
  const heading = (language, strings, date) => words(page(language, strings)).dayHeading(date.getTime() / 1000, now);
  assert.equal(heading("en", {}, new Date(2026, 11, 22, 0, 1)), "Today");
  assert.equal(heading("en", {}, new Date(2026, 11, 21, 23, 59)), "Yesterday");
  assert.equal(heading("ru", russian, new Date(2026, 11, 21, 23, 59)), "Вчера");
  assert.equal(heading("en", {}, new Date(2026, 11, 20, 12)), "Sunday, December 20");
  assert.equal(plain(heading("ru", russian, new Date(2025, 11, 3, 12))), "3 декабря 2025 г.");
  assert.equal(words(page("ru", russian)).time(new Date(2026, 11, 22, 17, 5).getTime() / 1000), "17:05");
});

test("the days of the numbers go back over months and years", () => {
  const written = (date) => [date.getFullYear(), date.getMonth() + 1, date.getDate()];
  assert.deepEqual(written(dayBefore(20270101, 0)), [2027, 1, 1]);
  assert.deepEqual(written(dayBefore(20270101, 1)), [2026, 12, 31]);
  assert.deepEqual(written(dayBefore(20280301, 1)), [2028, 2, 29]);
  assert.deepEqual(written(dayBefore(20261222, 83)), [2026, 9, 30]);
});

test("the months of a picture are named once each, with their year", () => {
  // Russian has a short dash in one version of ICU and a long one in another.
  const months = (language, from, to) =>
    plain(words(page(language, {})).months(dayBefore(from, 0), dayBefore(to, 0))).replace("—", "–");
  assert.equal(months("en", 20260101, 20261222), "Jan – Dec 2026");
  assert.equal(months("en", 20251201, 20261122), "Dec 2025 – Nov 2026");
  assert.equal(months("en", 20261201, 20261222), "December 2026");
  assert.equal(months("ru", 20261201, 20261222), "Декабрь 2026 г.");
  assert.equal(months("ru", 20260101, 20261222), "Янв. – дек. 2026 г.");
  assert.equal(months("ru", 20251201, 20261122), "Дек. 2025 г. – нояб. 2026 г.");
  assert.equal(months("cs", 20260101, 20261222), "Leden – prosinec 2026");
  assert.equal(months("fi", 20260101, 20261222).replace(/ ?– ?/, "–"), "Tammi–joulu 2026");
});

test("progress names the unit once when both figures share it", () => {
  assert.equal(plain(words(page("en", {})).progress(211_000_000, 639_000_000)), "211 of 639 MB");
  assert.equal(plain(words(page("ru", russian)).progress(211_000_000, 639_000_000)), "211 из 639 МБ");
  assert.equal(plain(words(page("en", {})).progress(900_000_000, 1_250_000_000)), "900 MB of 1.25 GB");
  assert.equal(plain(words(page("en", {})).progress(211_000_000, 0)), "211 MB");
});

test("a date is written the way the chosen language and the system's region write it", () => {
  // 9 December 2026, noon in Greenwich: the same day in every time zone a runner has.
  const noon = 1796817600;
  const year = (language, more) => words(page(language, {}, more)).when(noon);
  assert.match(year("ru"), /9 дек\. 2026/);
  assert.match(year("en", { locale: "en-US" }), /Dec 9, 2026/);
  assert.match(year("en", { locale: "en-GB" }), /9 Dec 2026/);
  // A tag Intl cannot read falls back to the language itself.
  assert.match(year("en", { locale: "not a tag" }), /Dec 9, 2026/);
});

test("the hours of a thousand rows are written with one format", () => {
  const made = [];
  const { DateTimeFormat } = Intl;
  Intl.DateTimeFormat = new Proxy(DateTimeFormat, {
    construct: (Kind, values) => {
      made.push(values);
      return new Kind(...values);
    },
  });
  try {
    const say = words(page("en", {}, { locale: "en-GB" }));
    const hours = Array.from({ length: 1000 }, (_, at) => say.time(1796817600 + at * 60));
    assert.equal(new Set(hours).size, 1000);
    assert.equal(made.length, 1);
    say.when(1796817600);
    say.when(1796817660);
    assert.equal(made.length, 2);
  } finally {
    Intl.DateTimeFormat = DateTimeFormat;
  }
});

test("a language the browser has no dates for gets numbers, never another language's month names", () => {
  // Chrome, and so WebView2, carries no Maltese dates: Intl writes "Dec 9, 2026".
  const supported = Intl.DateTimeFormat.supportedLocalesOf;
  Intl.DateTimeFormat.supportedLocalesOf = (tags) => [tags].flat().filter((tag) => !tag.startsWith("mt"));
  try {
    assert.match(words(page("mt", {})).when(1796817600), /^2026-12-09 \d\d:\d\d$/);
    assert.match(words(page("ru", {})).when(1796817600), /9 дек\. 2026/);
    const months = (from, to) => words(page("mt", {})).months(dayBefore(from, 0), dayBefore(to, 0));
    assert.deepEqual([months(20260101, 20261222), months(20261201, 20261222)], ["2026-01 – 2026-12", "2026-12"]);
  } finally {
    Intl.DateTimeFormat.supportedLocalesOf = supported;
  }
});

// ---------- the pages and the tables name the same strings ----------

const ui = (ending) =>
  readdirSync(new URL("../ui/", import.meta.url))
    .filter((name) => name.endsWith(ending))
    .map((name) => read(`../ui/${name}`))
    .join("\n");
const pages = ui(".html");
// A page and the scripts it loads: both name strings.
const scripted = `${pages}\n${ui(".js")}`;
// A path, not a URL: older Node versions cannot walk folders from a URL.
const rust = readdirSync(fileURLToPath(new URL("../src-tauri/src/", import.meta.url)), { recursive: true })
  .filter((name) => name.endsWith(".rs"))
  .map((name) => read(`../src-tauri/src/${name}`))
  .join("\n");
const ids = Object.keys(english);
const groups = [...new Set(ids.filter((id) => id.includes(".")).map((id) => id.split(".")[0]))];

test("every string a page names is in the table", () => {
  const named = new Set();
  // In the markup: data-say, data-label, data-say-title and the like.
  for (const [, id] of scripted.matchAll(/data-(?:say|label)(?:-[a-z-]+)?="([^"]+)"/g)) named.add(id);
  // In the script: say.say("id"), say.label("id"), say.into(node, "id").
  for (const [, id] of scripted.matchAll(/say\.(?:say|label|count)\(\s*"([^"]+)"/g)) named.add(id);
  for (const [, id] of scripted.matchAll(/say\.into\([^,]+,\s*"([^"]+)"/g)) named.add(id);
  // Anywhere: a quoted id of one of the table's groups, as in "wizard.sayFirst".
  for (const [, id] of scripted.matchAll(new RegExp(`"((?:${groups.join("|")})\\.[A-Za-z0-9.]+)"`, "g"))) named.add(id);

  assert.ok(named.size > 100, `only ${named.size} ids found: the scan no longer reads the pages`);
  const holes = [...named].filter((id) => !(id in english) && !(`${id}#other` in english));
  assert.deepEqual(holes, []);
});

test("a page has no words of its own, only the app's name and address", () => {
  const markup = pages.replace(/<(style|script)\b[\s\S]*?<\/\1>/g, "").replace(/<!--[\s\S]*?-->/g, "");
  const texts = [...markup.matchAll(/>([^<]*)</g)].map(([, text]) => text.trim());
  const heard = [...markup.matchAll(/\s(?:alt|title|placeholder|aria-label)="([^"]*)"/g)].map(([, text]) => text);
  assert.ok(texts.length > 100, "the scan no longer reads the pages");
  assert.deepEqual([...new Set([...texts, ...heard])].filter((text) => /\p{L}{2}/u.test(text)), ["Ramble", "ramble.is"]);
  // An error arrives as a sentence's id, and `line` says it.
  assert.doesNotMatch(pages, /String\(error\)|error\.message/);
});

test("every id built from a value has its strings", () => {
  // `key.${code}`, `take.${ending}`, `said.cleanup.${speech}` and the like.
  const built = [...pages.matchAll(/`([A-Za-z.]+\.)\$\{/g)].map(([, prefix]) => prefix);
  assert.ok(built.length >= 4, "the scan no longer finds the ids built from values");
  for (const prefix of built) {
    assert.ok(ids.some((id) => id.startsWith(prefix)), `nothing in the table begins with ${prefix}`);
  }
  // The samples the guide shows, by the names the page gives them.
  for (const [, sample] of pages.matchAll(/"((?:correction|fillers|address)\.(?:en|ru))"/g)) {
    assert.ok(`said.${sample}` in english && `typed.${sample}` in english, sample);
  }
});

test("every string in the table is used by a page or by the app's own side", () => {
  const sources = scripted + ui(".mjs") + rust;
  const builtFrom = [...sources.matchAll(/[`"]([A-Za-z.]+\.)(?:\$\{|\{\})/g)].map(([, prefix]) => prefix);
  const unused = ids.filter((id) => {
    // A counted string is named without the form its number asks for.
    if (sources.includes(`"${id.split("#")[0]}"`)) return false;
    if (builtFrom.some((prefix) => id.startsWith(prefix))) return false;
    // The guide's samples are named without their `said.` and `typed.`.
    const sample = id.replace(/^(?:said|typed)\./, "");
    return sample === id || !pages.includes(`"${sample}"`);
  });
  assert.deepEqual(unused, []);
});
