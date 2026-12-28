// What the pages do with the language tables: node --test apps/desktop/tests/l10n.test.mjs
//
// The tables themselves (every language fits the English one, the samples are
// what the app really writes, the choice is remembered) are tested where they
// live, in src-tauri/src/l10n.rs. This file tests the window's half, ui/l10n.mjs,
// and that the window and the tables name the same strings: everything in ui/
// and in ui/window/ is read.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import { asked } from "../../../web/ramble/lay.mjs";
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
  assert.equal(say.say("voice.size", { size: "494 MB" }), "494 MB to download");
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

// ---------- the window and the tables name the same strings ----------

/** Every file under `folder` with one of these endings, as `{ name, text }`. A path, not a URL: older Node versions cannot walk folders from a URL. */
const all = (folder, endings) =>
  readdirSync(fileURLToPath(new URL(folder, import.meta.url)), { recursive: true })
    .map((name) => name.replaceAll("\\", "/"))
    .filter((name) => endings.test(name))
    .sort()
    .map((name) => ({ name, text: read(`${folder}${name}`) }));
/** What runs, without what explains it. */
const bare = (code) => code.replace(/<!--[\s\S]*?-->/g, "").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
const text = (files) => files.map((file) => file.text).join("\n");

const pages = all("../ui/", /\.html$/);
const scripts = all("../ui/", /\.m?js$/).map(({ name, text }) => ({ name, text: bare(text) }));
const styles = all("../ui/", /\.css$/);
const window = text([...pages, ...scripts]);
const rust = text(all("../src-tauri/src/", /\.rs$/));
/** The shared core has no sentences, but some ids end in a word of its own, as `devices.${problem}` does. */
const core = text(readdirSync(new URL("../../../core/", import.meta.url)).filter((name) => name.startsWith("ramble-")).flatMap((name) => all(`../../../core/${name}/src/`, /\.rs$/)));

/** The game has a table of its own, in the languages that have stories. */
const game = JSON.parse(read("../../../core/ramble-game/texts/words.json"));
const isOfGame = (name) => /^window\/(?:game|postcard)/.test(name);

const isIn = (table, id) => id in table || `${id}#other` in table;
const groups = [...new Set(Object.keys(english).filter((id) => id.includes(".")).map((id) => id.split(".")[0]))];

test("every string the window names is in the table", () => {
  const named = new Map(); // the id, and a file that names it
  for (const { name, text } of [...pages, ...scripts]) {
    const names = (pattern) => [...text.matchAll(pattern)].forEach(([, id]) => named.set(id, name));
    // In the markup: data-say, data-label, data-say-title and the like.
    names(/data-(?:say|label)(?:-[a-z-]+)?="([^"]+)"/g);
    // In the script: say.say("id"), say.label("id"), say.into(node, "id").
    names(/say\.(?:say|label|count)\(\s*"([^"]+)"/g);
    names(/say\.into\([^,]+,\s*"([^"]+)"/g);
    // Anywhere: a quoted id of one of the table's groups, as in "wizard.sayFirst".
    names(new RegExp(`"((?:${groups.join("|")})\\.(?!m?js")[A-Za-z0-9.]+)"`, "g")); // and not the file shape.mjs
  }
  assert.ok(named.size > 100, `only ${named.size} ids found: the scan no longer reads the window`);
  const holes = [...named].filter(([id]) => !isIn(english, id));
  assert.deepEqual(holes.map(([id, name]) => `${id} (${name})`), []);
});

/** Names that are the same in every language: the app and its address, a file, and what stands on a key. */
const isName = (text) =>
  !/\p{L}{2}/u.test(text) ||
  ["Ramble", "ramble.is", "dictionary.json"].includes(text) ||
  /^\(?(?:(?:Ctrl|Shift|Alt)[+ ])*(?:[A-Z]|F\d+|Arrow(?:Left|Right|Up|Down)|Page(?:Up|Down)|Key[A-Z]|Home|End|Enter|Escape|Tab|Delete|Del|Backspace)\)?$/.test(text.trim());
/** Capitals that no person sees: an event, a form of Unicode, a suffix of a name in the code. */
const TECHNICAL = ["DOMContentLoaded", "Canvas", "NFD", "Damaged", "Text"];

test("the markup has no words of its own, only the app's name and address", () => {
  const markup = text(pages).replace(/<(style|script)\b[\s\S]*?<\/\1>/g, "").replace(/<!--[\s\S]*?-->/g, "");
  const texts = [...markup.matchAll(/>([^<]*)</g)].map(([, text]) => text.trim());
  const heard = [...markup.matchAll(/\s(?:alt|title|placeholder|aria-label)="([^"]*)"/g)].map(([, text]) => text);
  assert.ok(texts.includes("Ramble"), "the scan no longer reads the pages");
  assert.deepEqual([...texts, ...heard].filter((text) => !isName(text)), []);
});

test("the code has no words of its own", () => {
  const found = [];
  let seen = 0;
  for (const { name, text } of scripts) {
    const words = (pattern, isFine) => {
      for (const match of text.matchAll(pattern)) {
        const [, quoted, built] = match;
        seen += 1;
        const said = (quoted ?? built).replace(/\$\{[^}]*\}/g, "").trim();
        if (!isName(said) && !isFine(said, match.index) && !(isOfGame(name) && said in game.en)) found.push(`${said} (${name})`);
      }
    };
    const string = String.raw`(?:"((?:[^"\\\n]|\\.)*)"|\x60((?:[^\x60\\]|\\.)*)\x60)`;
    // Where something is written for a person to read or to hear, only an id may stand.
    const isId = (said) => isIn(english, said) || said.includes("say.");
    words(new RegExp(String.raw`(?:\b(?:label|title|text|lead|hint|yes|placeholder|alt|textContent|ariaLabel)|"aria-(?:label|description|valuetext|roledescription)")\s*[:=]\s*${string}`, "g"), isId);
    words(new RegExp(String.raw`"aria-(?:label|description|valuetext|roledescription)",\s*${string}`, "g"), isId);
    // What `make` puts into an element, behind its name and its attributes.
    words(new RegExp(String.raw`\bmake\("[a-z0-9]+", \{[^{}]*(?:\{[^{}]*\}[^{}]*)*\}, ${string}`, "g"), () => false);
    // And a sentence begins with a capital, wherever it stands.
    words(new RegExp(string, "g"), (said, at) => {
      if (!/^\p{Lu}\p{L}/u.test(said) || TECHNICAL.includes(said)) return true;
      // Only the key comparison or modifier query itself, never text written to the page.
      return name === "window/keys.mjs" && ["Process", "AltGraph", "Dead"].includes(said) &&
        /(?:\bkey === |\.getModifierState\?\.\()$/.test(text.slice(0, at));
    });
  }
  assert.ok(seen > 1000, `only ${seen} strings found: the scan no longer reads the code`);
  assert.deepEqual([...new Set(found)], []);
  // Nor has a style, which could write some beside an element.
  const written = styles.flatMap(({ name, text }) => [...bare(text).matchAll(/\bcontent:\s*(["'])(.*?)\1/g)].map(([, , said]) => `${said} (${name})`));
  assert.deepEqual(written.filter((said) => /\p{L}{2}/u.test(said.replace(/ \(.*\)$/, ""))), []);
  // An error arrives as a sentence's id, and `line` says it. What the system says of it may stand in that sentence.
  const raw = [...pages, ...scripts].flatMap(({ name, text }) => (text.match(/(?<!detail: )(?:String\((?:error|problem)\)|\b(?:error|problem)\.message)/g) ?? []).map((said) => `${said} (${name})`));
  assert.deepEqual(raw, []);
});

/** Ids that are built from a value, as `key.${id}`, `commands.${name}.en` and in Rust "key.{}": what stands before it and what behind. */
const built = (code) => [...code.matchAll(/[`"]([A-Za-z][A-Za-z.]*\.)(?:\$\{[^}]*\}|\{[a-z_]*\})([A-Za-z.]*)[`"]/g)].map(([, before, behind]) => ({ before, behind }));
const isBuiltFrom = ({ before, behind }, id) => id.length > before.length + behind.length && id.startsWith(before) && id.endsWith(behind);

test("every id built from a value has its strings", () => {
  const ids = Object.keys(english).map((id) => id.split("#")[0]);
  // `key.${id}`, `privacy.keep.${id}`, `appearance.${id}` and the like.
  const all = built(window);
  assert.ok(all.length >= 4, "the scan no longer finds the ids built from values");
  const holes = all.filter((one) => ![...ids, ...Object.keys(game.en)].some((id) => isBuiltFrom(one, id)));
  assert.deepEqual(holes.map(({ before, behind }) => `${before}…${behind}`), []);
});

test("the game says the same things in each of its languages, and says all of them", () => {
  const slots = (table) => Object.fromEntries(Object.entries(table).map(([id, text]) => [id, (text.match(/\{\w+\}/g) ?? []).sort()]));
  for (const table of Object.values(game)) assert.deepEqual(slots(table), slots(game.en));
  const code = text(scripts.filter(({ name }) => isOfGame(name)));
  const made = built(code);
  // The hints come from the app by their names: see Hint in core/ramble-game.
  const isHint = (id) => id.startsWith("lost.") || ["louder", "nudge", "nudgeLoud", "silent", "tooClose", "heardLittle"].includes(id);
  assert.deepEqual(Object.keys(game.en).filter((id) => !isHint(id) && !code.includes(`"${id}"`) && !code.includes(`.${id}`) && !made.some((one) => isBuiltFrom(one, id))), []);
});

test("every string in the table is used by the window, the app's own side or the browser version", async () => {
  const sources = window + rust;
  const inBrowser = await asked();
  const builds = built(sources);
  /** The part of an id that comes from a value has a name somewhere too: "30d", `rightControl:`, `NothingToInsert`. */
  const isNamed = (part) => new RegExp(`(?<![A-Za-z0-9])${part.replaceAll(".", "\\.")}(?![A-Za-z0-9])`, "i").test(sources + core);
  const unused = Object.keys(english).filter((id) => {
    // A counted string is named without the form its number asks for.
    const whole = id.split("#")[0];
    if (sources.includes(`"${whole}"`) || inBrowser.has(id)) return false;
    return !builds.some((one) => isBuiltFrom(one, whole) && isNamed(whole.slice(one.before.length, whole.length - one.behind.length)));
  });
  assert.deepEqual(unused, []);
});
