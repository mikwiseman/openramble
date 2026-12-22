// lay.mjs OUT [HOME] - lays out everything of the page but the engines: its own
// files, the look it shares with the desktop app, one table of words per
// language, and page.json, which says what languages there are, which model
// the page asks for, and which build this is. OUT holds ramble_web.wasm already. HOME is the path of the folder on its server, for a server that
// gives the page out at another address than its files.
//
// The page's words are words.json, and every other string it names comes from
// the desktop app's tables, so the same button has the same word in both.

import { createHash } from "node:crypto";
import { cp, mkdir, readdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const desktop = join(here, "../../apps/desktop");
const OWN = ["mark.svg", "cover.jpg", "page.css", "app.js", "worker.js", "model.js", "microphone.js", "ear.js"];
const SHARED = ["tokens.css", "blocks.css", "appearance.js", "field.js", "reeds.js", "l10n.mjs"];
const FONTS = /^Onest-(Regular|Medium|OFL)\./;
const RIGHT = ["he"];

/** The speech model that the built program names: where it is, how large, and its SHA-256. */
async function model(out) {
  const { instance } = await WebAssembly.instantiate(await readFile(join(out, "ramble_web.wasm")));
  const { memory, ramble_model, ramble_answer } = instance.exports;
  const length = ramble_model();
  const [address, size, sum] = new TextDecoder().decode(new Uint8Array(memory.buffer, ramble_answer(), length)).split("\n");
  return { address, size: Number(size), sum };
}

/** One name for all the files as they are: a page that was opened before a change knows it by this. */
async function build(out) {
  const sum = createHash("sha256");
  for (const name of (await readdir(out, { recursive: true })).sort()) {
    if (/\.(js|mjs|wasm|json|css|html)$/.test(name) && name !== "page.json") sum.update(name).update(await readFile(join(out, name)));
  }
  return sum.digest("hex").slice(0, 12);
}

const json = async (path) => JSON.parse(await readFile(path, "utf8"));

/** Every string the page asks for, by its id. */
export async function asked() {
  const text = (await Promise.all(["index.html", "app.js"].map((name) => readFile(join(here, name), "utf8")))).join("\n");
  const ids = [...text.matchAll(/["']([a-z]+\.(?!(?:js|json|css|svg)["'])[A-Za-z]+)["']/g)].map(([, id]) => id);
  const recipes = JSON.parse(/RECIPES = (\[.*?\])/.exec(text)[1]).map((recipe) => `shape.${recipe}`);
  // l10n.mjs asks for this one by itself.
  return new Set([...ids, ...recipes, "voice.progress"]);
}

/** The table of words for every language. */
export async function tables() {
  const own = await json(join(here, "words.json"));
  const ids = await asked();
  const all = {};
  for (const language of Object.keys(own)) {
    const words = { ...(await json(join(desktop, `src-tauri/l10n/${language}.json`))), ...own[language] };
    for (const id of ids) if (!words[id]) throw new Error(`${language}.json has no words for ${id}`);
    all[language] = Object.fromEntries([...ids].map((id) => [id, words[id]]));
  }
  return all;
}

async function lay(out, home = "") {
  await mkdir(join(out, "words"), { recursive: true });
  await mkdir(join(out, "fonts"), { recursive: true });
  for (const name of OWN) await cp(join(here, name), join(out, name));
  const page = await readFile(join(here, "index.html"), "utf8");
  await writeFile(join(out, "index.html"), page.replace(/ (href|src)="(?!https:)/g, ` $1="${home}`));
  for (const name of SHARED) await cp(join(desktop, "ui", name), join(out, name));
  for (const name of await readdir(join(desktop, "ui/fonts"))) {
    if (FONTS.test(name)) await cp(join(desktop, "ui/fonts", name), join(out, "fonts", name));
  }
  const all = await tables();
  for (const [language, words] of Object.entries(all)) await writeFile(join(out, `words/${language}.json`), JSON.stringify(words));
  const facts = { languages: Object.keys(all), right: RIGHT, model: await model(out), build: await build(out) };
  await writeFile(join(out, "page.json"), JSON.stringify(facts));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await lay(...process.argv.slice(2));
