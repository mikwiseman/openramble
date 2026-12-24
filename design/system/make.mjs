#!/usr/bin/env node
// Makes the design system from what ships:
//
//   node design/system/make.mjs OUT
//
// writes OUT/project, the files of a Design System artifact: the tokens, one
// style sheet and one script made of the window's own modules, and a page for
// each part. Nothing in it is drawn or typed a second time. What is written by
// hand is beside this file: the book, what each value is for (notes.json), and
// the words about each part (parts/). Needs the network once, for esbuild.

import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ESBUILD = "esbuild@0.28.2";
const TITLE = "Ramble design system";
const NAMESPACE = "Ramble";

const here = fileURLToPath(new URL(".", import.meta.url));
const root = join(here, "../..");
const desktop = join(root, "apps/desktop");
if (!process.argv[2]) throw new Error("Where to? node design/system/make.mjs OUT");
const out = join(resolve(process.argv[2]), "project");
const read = (path) => readFileSync(join(root, path), "utf8");
const readHere = (path) => readFileSync(join(here, path), "utf8");
const write = (path, text) => {
  mkdirSync(dirname(join(out, path)), { recursive: true });
  writeFileSync(join(out, path), text);
};
/** Replaces exactly one place, and says so when the source has become another. */
function once(text, what, by) {
  const parts = text.split(what);
  if (parts.length !== 2) throw new Error(`Found ${parts.length - 1} times and not once: ${what}`);
  return parts.join(typeof by === "function" ? by(what) : by);
}

rmSync(out, { recursive: true, force: true });

// ---------- the values ----------

const tokens = JSON.parse(read("design/tokens.json"));
const notes = JSON.parse(readHere("notes.json"));
const kebab = (name) => name.replace(/([A-Z])/g, (letter) => `-${letter.toLowerCase()}`).replace(/([a-z])(\d)/g, "$1-$2");
const named = (group) => Object.entries(group).filter(([name]) => !name.startsWith("$"));

const THEMES = [
  { id: "light", name: "Light" },
  { id: "dark", name: "Dark" },
  { id: "light-contrast", name: "Light, more contrast" },
  { id: "dark-contrast", name: "Dark, more contrast" },
];
const paints = [...named(tokens.colour).map(([name, value]) => [kebab(name), value]), ...named(tokens.brand).map(([name, value]) => [`brand-${kebab(name)}`, value])];
const left = new Set(notes.leftOut.names);
const paintOf = new Map(paints);
for (const name of [...Object.keys(notes.colour), ...left]) if (!paintOf.has(name)) throw new Error(`notes.json has ${name}, and design/tokens.json has not`);
for (const [name] of paints) if (!left.has(name) && !notes.colour[name]) throw new Error(`notes.json does not say what ${name} is for`);
const colours = Object.entries(notes.colour).map(([name, usage]) => {
  const { light, dark, lightContrast = light, darkContrast = dark } = paintOf.get(name);
  return { name, value: { light, dark, "light-contrast": lightContrast, "dark-contrast": darkContrast }, usage };
});

/** `--w-title: 400 1.75rem/1.2857 var(--text)` in tokens.css, generated from design/tokens.json. */
const tokensCss = read("apps/desktop/ui/tokens.css");
const swift = read("apps/macos/OpenRamble/UI/Tokens.swift");
const windowTypeSwift = swift.match(/enum WindowType \{([\s\S]*?)\n    \}/)[1];
const windowSizeSwift = swift.match(/enum WindowSize \{([\s\S]*?)\n    \}/)[1];
const windowStyles = Object.entries(notes.type).filter(([name]) => !name.startsWith("$")).map(([name, { is, for: usage, sample }]) => {
  const [, weight, size, line] = tokensCss.match(new RegExp(`--${name}: (\\d+) ([\\d.]+)rem/([\\d.]+)`));
  const [, tall, high, tracking] = windowTypeSwift.match(new RegExp(`let ${is} = Role\\(face: \\.\\w+, size: (\\d+), lineHeight: (\\d+), tracking: ([\\d.-]+)`));
  if (Number(size) * 16 !== Number(tall) || Math.round(size * 16 * line) !== Number(high)) throw new Error(`${name} is ${size}rem/${line} on Windows and ${tall}/${high} on the Mac`);
  return { name, fontSize: `${tall}px`, lineHeight: `${high}px`, fontWeight: Number(weight), ...(Number(tracking) && { letterSpacing: `${tracking}em` }), usage, sample };
});
const phoneStyles = Object.entries(notes.phone).filter(([name]) => !name.startsWith("$")).map(([name, usage]) => {
  const { face, iphone: [size, line, tracking] } = tokens.type.roles[name];
  return {
    name: `phone-${kebab(name)}`, ...(face === "system" && { family: "system" }), fontSize: `${size}px`, lineHeight: `${line}px`, fontWeight: tokens.type.faces[face].weight,
    ...(tracking && { letterSpacing: `${tracking}em` }), usage,
  };
});

const sheet = (name) => read(`apps/desktop/ui/window/${name}`);
function sizes(group) {
  return Object.entries(notes.size[group]).map(([name, { value, token, swift: is, in: where, for: usage }]) => {
    if (token && `${tokens[token].value}px` !== value) throw new Error(`${name} is not ${value} in design/tokens.json`);
    if (is && !windowSizeSwift.includes(`static let ${is}: CGFloat = ${parseFloat(value)}\n`)) throw new Error(`${name} is not ${value} in Tokens.swift`);
    if (where && !sheet(where[0]).includes(where[1])) throw new Error(`${where[0]} has no "${where[1]}" any more`);
    return { name, value, usage };
  });
}
const shadows = Object.entries(notes.shadow).filter(([name]) => !name.startsWith("$")).map(([name, { in: where, light, dark, for: usage }]) => {
  for (const value of [light, dark]) if (value !== "none" && !sheet(where).includes(value)) throw new Error(`${where} has no shadow ${value} any more`);
  return { name, value: { light, dark, "light-contrast": light, "dark-contrast": dark }, usage };
});

const families = { onest: tokens.type.faces.text.stack.replaceAll("'", '"'), system: tokens.type.faces.system.stack.replaceAll("'", '"') };
const fonts = ["Regular", "Medium", "Bold"].map((cut, at) => ({ family: "Onest", file: `fonts/Onest-${cut}.woff2`, weight: String([400, 500, 700][at]), style: "normal" }));
const published = {
  name: TITLE, version: 1,
  color: { themes: THEMES, tokens: colours },
  type: { fonts, families, groups: [{ name: "The window (Mac, Windows, Linux)", family: "onest", styles: windowStyles }, { name: "The phones", family: "onest", styles: phoneStyles }] },
  spacing: { tokens: sizes("space") },
  radius: { tokens: sizes("radius") },
  size: { tokens: sizes("size") },
  shadow: { tokens: shadows },
};
write("tokens.json", `${JSON.stringify(published, null, 2)}\n`);

const themed = (theme) => [...colours, ...shadows].map(({ name, value }) => `  --${name}: ${value[theme]};`).join("\n");
const style = ({ name, fontSize, lineHeight, fontWeight, letterSpacing, family }) =>
  `.${name} { font-family: var(--font-${family ?? "onest"}); font-size: ${fontSize}; line-height: ${lineHeight}; font-weight: ${fontWeight};${letterSpacing ? ` letter-spacing: ${letterSpacing};` : ""} }`;
write("tokens.css", `/* ${TITLE} — generated from tokens.json */
${fonts.map(({ file, weight }) => `@font-face { font-family: "Onest"; src: url("${file}") format("woff2"); font-weight: ${weight}; font-style: normal; font-display: block; }`).join("\n")}
:root, [data-theme="light"] {
${themed("light")}
}
${THEMES.slice(1).map(({ id }) => `[data-theme="${id}"] {\n${themed(id)}\n}`).join("\n")}
:root {
${[...published.spacing.tokens, ...published.radius.tokens, ...published.size.tokens].map(({ name, value }) => `  --${name}: ${value};`).join("\n")}
  --font-onest: ${families.onest};
  --font-system: ${families.system};
}
${[...windowStyles, ...phoneStyles].map(style).join("\n")}
`);
for (const { file } of fonts) {
  mkdirSync(join(out, "fonts"), { recursive: true });
  cpSync(join(desktop, "ui", file), join(out, file));
}

// ---------- the style sheet ----------

/** Pictures become part of the sheet: it is one file. */
const inlined = (css) => css.replace(/url\((?:\.\.\/)?icons\/([\w-]+\.svg)\)/g, (_, name) => `url("data:image/svg+xml,${encodeURIComponent(readFileSync(join(desktop, "ui/icons", name), "utf8").trim()).replaceAll("'", "%27")}")`);
const known = new Set([...colours, ...shadows, ...published.spacing.tokens, ...published.size.tokens].map(({ name }) => name));
// What a page of tokens cannot hold: the faces, the lines, the sizes of the capsule, and every movement.
const rest = read("apps/desktop/ui/tokens.css")
  .replace(/@font-face \{[\s\S]*?\}\n/g, "")
  .replace(/@media \(prefers-color-scheme[\s\S]*$/, "")
  .replace(/:root\.dark \{[\s\S]*$/, ":root.dark { color-scheme: dark; }\n")
  .split("\n")
  .filter((line) => {
    const name = line.match(/^\s+--([\w-]+):/)?.[1];
    return !name || !(known.has(name) || left.has(name) || name.endsWith("-hc"));
  })
  .join("\n");
const SHEETS = [...read("apps/desktop/ui/index.html").matchAll(/rel="stylesheet" href="([^"]+)"/g)].map(([, href]) => href).filter((href) => href !== "tokens.css");
write("components/bundle.css", [`/* The style sheets of the window, as they ship: apps/desktop/ui. Made by design/system/make.mjs. */\n${rest}`, ...SHEETS.map((href) => `/* ---------- ${href} ---------- */\n${inlined(read(`apps/desktop/ui/${href}`))}`), readHere("parts.css")].join("\n"));

// ---------- the script ----------

const work = mkdtempSync(join(tmpdir(), "ramble-design-"));
cpSync(join(desktop, "ui"), join(work, "ui"), { recursive: true });
for (const name of ["bundle.js", "parts.js"]) cpSync(join(here, name), join(work, name));

// The start of the window becomes something that can be called.
const main = readFileSync(join(work, "ui/window/main.js"), "utf8");
const after = main.lastIndexOf("\nimport ");
const body = main.indexOf("\n", after + 1);
writeFileSync(join(work, "ui/window/main.js"), `${main.slice(0, body)}\nexport async function open() {${main.slice(body)}\nreturn frame;\n}\n`);

/** The stand-in for the app's own side, which the tests of the window use, with other made-up words. */
function madeUp() {
  const preview = read("apps/desktop/tests/preview.mjs");
  const [standIn] = preview.match(/^function standIn\([\s\S]*?^}/m);
  const { history, recording, terms, said, microphone } = JSON.parse(readHere("made-up.json"));
  let code = once(standIn, "location.search", "options");
  code = once(code, "function standIn(languages, tables, manifestTotalBytes) {", "function standIn(options, languages, tables, manifestTotalBytes) {");
  code = code.replace(/let history = \[[\s\S]*?\n  \];/, `let history = ${JSON.stringify(history)}.map(([ago, text], at) => ({ id: "said-" + at, at: nowUnix - ago * 60, text, voiceLockSuppressed: false, flags: at === 2 ? [{ id: "bridge", offset_ms: 9000, label: "The bridge", created_at_ms: 1 }] : [] }));`);
  code = code.replace(/let terms = \[[\s\S]*?\n  \];/, `let terms = ${JSON.stringify(terms)}.map(([spoken, written]) => ({ spoken, written }));`);
  code = code.replace(/const SAID = \[.*\];/, `const SAID = ${JSON.stringify(said)};`);
  code = code.replaceAll("USB-C Microphone", microphone).replace("Headset of Nora", "Headset").replaceAll("\\\\mik\\\\", "\\\\you\\\\");
  code = once(code, "const talk = (seconds)", () => {
    const { title, minutesAgo, seconds, lines } = recording;
    const utterances = lines.map(([who, start, end, text], at) => ({ id: `market-${at}`, channel: who ? "system" : "microphone", start, end, text, isFailed: false }));
    return `if (meetings[0]) Object.assign(meetings[0], ${JSON.stringify({ title, duration: seconds, utterances })}, { startedAtUnix: nowUnix - ${minutesAgo * 60}, startedAt: new Date((nowUnix - ${minutesAgo * 60}) * 1000).toISOString() });\n  const talk = (seconds)`;
  });
  // The parts read a few answers at once, and the line of a voice wants one that nobody dictated.
  code = once(code, "window.__preview = {", "answers.made_up_voice = (seconds) => { history.unshift({ id: `voice-${seconds}`, text: \"o\".repeat(seconds * 14) }); const voice = answers.voice_of({ id: `voice-${seconds}` }); history.shift(); return voice; };\n  window.__preview = {\n    answers,");
  const languages = [...read("apps/desktop/src-tauri/src/l10n.rs").matchAll(/language!\("([a-z]+)", "([^"]+)"\)/g)].map(([, code, name]) => ({ code, name }));
  const tables = Object.fromEntries(["en", "de", "ru", "he"].map((code) => [code, JSON.parse(read(`apps/desktop/src-tauri/l10n/${code}.json`))]));
  return `${code}\nconst data = ${JSON.stringify([languages, tables, 731_000_000])};\nconst run = (options) => standIn(options, ...data);\nexport { run as standIn };\n`;
}
writeFileSync(join(work, "made-up.js"), madeUp());

const esbuild = (entry, to, ...more) => execFileSync("npx", ["--yes", ESBUILD, entry, "--bundle", "--format=iife", "--charset=utf8", "--target=es2022", "--minify-whitespace", "--minify-syntax", `--outfile=${to}`, "--log-level=warning", ...more], { cwd: work, stdio: "inherit" });
esbuild("bundle.js", "built.js");
const names = readHere("bundle.js").match(/const PARTS = \[([\s\S]*?)\];/)[1].match(/\w+/g);

// ---------- the parts ----------

/** The parts in the order of the page: the five moves, Settings, what Ramble says, the window, the voice, signs, whole pages. */
const ORDER = [
  "Pill", "ChangeWord", "SwitchRow", "TextTabs", "SideList", "RecordButton", "HomeSentence", "SettingRow", "Field", "Menu", "Question", "KeyCap", "NeedCard", "Note", "Progress",
  "Reeds", "Capsule", "VoiceLine", "Days", "YearPicture", "Signs", "StatusMarks", "Window", "DictationPage", "RecordingPage", "LivePage", "DictionaryPage", "SettingsPage", "RightToLeft",
];
const folders = readdirSync(join(here, "parts"));
if (folders.length !== ORDER.length || ORDER.some((name) => !folders.includes(name))) throw new Error("ORDER in make.mjs and the folders in parts/ are not the same");
for (const name of ORDER) cpSync(join(here, "parts", name), join(out, "components", name), { recursive: true });
/** Fills a place in the preview of a part with what is read from the sources. */
const fill = (name, places) => write(`components/${name}/preview.html`, Object.entries(places).reduce((html, [place, by]) => once(html, place, () => by), readHere(`parts/${name}/preview.html`)));

// The floating block is a page of its own, and its script stands in it.
const take = read("apps/desktop/ui/take.html");
const [, dress] = take.match(/<style>([\s\S]*?)<\/style>/);
const [stage] = take.match(/<main id="stage">[\s\S]*?<\/main>/);
const [, plays] = take.match(/<script type="module">([\s\S]*?)<\/script>/);
writeFileSync(join(work, "ui/take.js"), plays);
esbuild("ui/take.js", join(out, "components/Capsule/take.js"));
fill("Capsule", { "/* take.html: style */": dress, "<!-- take.html: body -->": stage });

const drawn = (path) => read(path).trim().replace(/<\?xml[^>]*>/, "").replace(/<!--[\s\S]*?-->/g, "");
const signs = readdirSync(join(root, "design/icons/signs")).filter((name) => name.endsWith(".svg"));
const cuts = (name) => ["design/icons/signs/line", "design/icons/signs"].filter((folder) => existsSync(join(root, folder, name))).map((folder) => drawn(`${folder}/${name}`));
fill("Signs", { "<!-- signs -->": signs.map((name) => `<figure><span>${cuts(name).join("")}</span>${name.slice(0, -4)}</figure>`).join("\n") });

const MARKS = { ready: "Ready", "turning-on": "Turning on", listening: "Listening", recording: "Recording", writing: "Writing", "needs-you": "Needs you" };
fill("StatusMarks", {
  "<!-- marks -->": Object.entries(MARKS).map(([name, says]) => `<figure${["listening", "recording"].includes(name) ? ' class="is-open"' : ""}>${drawn(`design/marks/states/mark-${name}.svg`)}${says}</figure>`).join("\n"),
});

// The cover has the near row of the app's own reeds, half a second into a sentence.
const { blade, plant, pose, step } = await import(join(desktop, "ui/reeds.js"));
const field = plant({ width: 344, height: 240 });
for (let frame = 0; frame < 75; frame += 1) step(field, 1 / 60, frame < 40 ? 0 : 0.45);
const strokes = [];
const point = (...at) => at.map((value) => value.toFixed(1)).join(" ");
/** What a canvas would draw, as the path of a picture. The round ends are half circles. */
const pen = {
  moveTo: (x, y) => strokes.push(`M${point(x, y)}`),
  quadraticCurveTo: (...at) => strokes.push(`Q${point(...at)}`),
  arc: (x, y, r, from, to) => strokes.push(`A${point(r, r)} 0 0 0 ${point(x + Math.cos(to) * r, y + Math.sin(to) * r)}`),
  closePath: () => strokes.push("Z"),
};
for (const reed of field.reeds.filter(({ depth }) => depth === 2)) {
  const { foot, belly, tip } = pose(field, reed);
  blade(pen, foot, belly, tip, reed.width * 1.8, 0.3);
}
write("components/Cover/preview.html", once(readHere("cover.html"), "<!-- reeds -->", () => strokes.join("")));

// ---------- the pictures ----------

const copy = (from, to) => {
  mkdirSync(dirname(join(out, to)), { recursive: true });
  cpSync(join(root, from), join(out, to));
};
for (const name of signs) {
  copy(`design/icons/signs/${name}`, `assets/Reed Solid/${name}`);
  if (existsSync(join(root, "design/icons/signs/line", name))) copy(`design/icons/signs/line/${name}`, `assets/Reed Line/${name}`);
}
for (const name of Object.keys(MARKS)) copy(`design/marks/states/mark-${name}.svg`, `assets/Marks/mark-${name}.svg`);
copy("web/ramble/mark.svg", "assets/Marks/mark.svg");
copy("apps/desktop/src-tauri/icons/icon.png", "assets/Marks/app-icon.png");

const GROUPS = { Marks: "m", "Reed Line": "s", "Reed Solid": "s" };
for (const group of Object.keys(GROUPS)) write(`assets/${group}/README.md`, readHere(`assets/${group}.md`));

// ---------- the book ----------

/** What the parts say about themselves: `{ part, where, names, file }` for every line of their tables. */
const inCode = ORDER.flatMap((part) =>
  [...readHere(`parts/${part}/README.md`).matchAll(/^\| ([^|]+) \| ((?:`[^`]+`(?:, )?)+) \| `([^`]+)` \|$/gm)].map(([, where, names, file]) => ({ part, where, names, file })));
const PLATFORMS = ["Windows, Linux", "Mac", "iPhone", "Android"];
const cell = (part, platform) =>
  inCode.filter((one) => one.part === part && (one.where.startsWith(platform) || (platform === "iPhone" && one.where.startsWith("Mac, iPhone")) || one.where.startsWith("Everywhere"))).map(({ names, file }) => `${names} in ${file.split("/").at(-1)}`).join("; ");
const map = [`| Part | ${PLATFORMS.join(" | ")} |`, `| --- |${" --- |".repeat(PLATFORMS.length)}`, ...ORDER.map((part) => `| ${part} | ${PLATFORMS.map((one) => cell(part, one)).join(" | ")} |`)].join("\n");
for (const name of readdirSync(join(here, "book"))) write(name, readHere(`book/${name}`).replace("<!-- parts -->", () => map));

const parts = [...names, "Menu", "Question", "Window"].filter((name) => ORDER.includes(name)).sort((one, two) => ORDER.indexOf(one) - ORDER.indexOf(two));
/** A page may write the script into itself, and there these would end it. */
const safe = (script) => script.replaceAll("</script", "<\\/script").replaceAll("<!--", "\\x3C!--");
write("components/bundle.js", `/* @ds-bundle: ${JSON.stringify({ format: 4, namespace: NAMESPACE, components: parts.map((name) => ({ name })) })} */\n${safe(readFileSync(join(work, "built.js"), "utf8"))}`);
cpSync(join(here, "parts.d.ts"), join(out, "components/index.d.ts"));

const now = new Date().toISOString();
write("design-system.json", JSON.stringify({
  v: 3, layout: "files", createdOnFiles: { v: 1, at: now }, title: "Ramble design system", namespace: NAMESPACE, libraries: [], sections: {},
  groups: Object.keys(GROUPS),
  assetGroups: Object.fromEntries(Object.entries(GROUPS).map(([name, tile]) => [name, { name, tile, order: [], files: {} }])),
  blobs: {}, docs: { readme: "project/README.md", sections: [] },
  lastChange: { by: "Claude", at: now, via: "Claude Code", note: "Made from the code" },
}, null, 2));

rmSync(work, { recursive: true });
console.log(`${colours.length} colours, ${windowStyles.length + phoneStyles.length} sizes of type, ${ORDER.length} parts, ${signs.length} signs in ${out}`);
