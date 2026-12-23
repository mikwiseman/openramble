// voice.mjs PATH - puts the model that the built page asks for at PATH, unless
// it is already there. Used by scripts/test-web.sh.

import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, existsSync, renameSync, rmSync, statSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { pipeline } from "node:stream/promises";
import { setTimeout } from "node:timers/promises";

const path = process.argv[2];
const { model: { address, sum } } = JSON.parse(await readFile(new URL("../dist/page.json", import.meta.url), "utf8"));

// A busy server or a cut line does not end the run: it goes on where it stopped.
async function download(address, path, triesLeft = 5) {
  const have = existsSync(path) ? statSync(path).size : 0;
  try {
    const answer = await fetch(address, { headers: have ? { Range: `bytes=${have}-` } : {} });
    if (!answer.ok) throw Object.assign(new Error(`${address} answered ${answer.status}`), { final: answer.status < 500 && answer.status !== 429 });
    await pipeline(answer.body, createWriteStream(path, { flags: answer.status === 206 ? "a" : "w" }));
  } catch (error) {
    if (error.final || !triesLeft) throw error;
    console.log(`the model: ${error.message}, once more from byte ${existsSync(path) ? statSync(path).size : 0}`);
    await setTimeout(10_000);
    await download(address, path, triesLeft - 1);
  }
}

if (!existsSync(path)) {
  rmSync(`${path}.part`, { force: true });
  await download(address, `${path}.part`);
  renameSync(`${path}.part`, path);
}
const hash = createHash("sha256");
await pipeline(createReadStream(path), hash);
if (hash.digest("hex") !== sum) throw new Error(`${path} is not the model that the page asks for`);
