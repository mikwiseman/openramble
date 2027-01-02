// lay.mjs OUT [PLACE.json] - lays out the app: its own files, the look it
// shares with the desktop app, and place.json, which says where it stands.
//
// PLACE.json: { "ru": { "who", "name", "contact", "country" }, "en": { ... } }.
// `who` is the company with its full name and address, `name` its short one, and
// `country` is where the recordings lie, as it is said: "in France", "во Франции".
// Without PLACE.json the app is a try: the consent shows what is still missing,
// and every file says that it comes from a try. "try": true in it says so too.

import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const desktop = join(here, "../../apps/desktop/ui");
const OWN = ["index.html", "page.css", "app.js", "dom.js", "ear.js", "game", "keep.js", "loud.js", "microphone.js", "offer.js", "parcel.js", "plan.js", "shell.js", "signature.js", "texts", "round.js", "round.css", "mirror.js", "whisper", "talk"];
const LOOK = ["tokens.css", "blocks.css", "appearance.js", "field.js", "reeds.js", "window/controls.css", "fonts/Onest-Regular.woff2", "fonts/Onest-Medium.woff2", "fonts/Onest-Bold.woff2", "fonts/Onest-OFL.txt"];

export async function lay(out, place) {
  await rm(out, { recursive: true, force: true });
  await mkdir(out, { recursive: true });
  for (const name of OWN) await cp(join(here, name), join(out, name), { recursive: true });
  for (const name of LOOK) await cp(join(desktop, name), join(out, "look", name), { recursive: true });
  // blocks.css paints the signs, so an address in window/controls.css begins at look/.
  await cp(join(desktop, "icons/il-check.svg"), join(out, "icons/il-check.svg"));
  await cp(join(here, "../ramble/mark.svg"), join(out, "mark.svg"));
  await cp(join(here, "sounds"), join(out, "sounds"), { recursive: true });
  const facts = place ?? { try: true };
  if (place) {
    // Nobody signs a paper with a hole in it.
    for (const language of ["ru", "en"]) for (const name of ["who", "name", "contact", "country"]) if (!place[language]?.[name]) throw new Error(`the consent needs ${language}.${name}`);
  }
  await writeFile(join(out, "place.json"), JSON.stringify(facts));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [out, place] = process.argv.slice(2);
  await lay(out, place && JSON.parse(await readFile(place, "utf8")));
}
