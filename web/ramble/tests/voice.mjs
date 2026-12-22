// voice.mjs PATH - puts the model that the built page asks for at PATH, unless
// it is already there. Used by scripts/test-web.sh.

import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { pipeline } from "node:stream/promises";

const path = process.argv[2];
const { model: { address, sum } } = JSON.parse(await readFile(new URL("../dist/page.json", import.meta.url), "utf8"));

if (!existsSync(path)) {
  const answer = await fetch(address);
  if (!answer.ok) throw new Error(`${address} answered ${answer.status}`);
  await pipeline(answer.body, createWriteStream(path));
}
const hash = createHash("sha256");
await pipeline(createReadStream(path), hash);
if (hash.digest("hex") !== sum) throw new Error(`${path} is not the model that the page asks for`);
