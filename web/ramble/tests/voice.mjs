// voice.mjs PATH - puts the model that the built page asks for at PATH, unless
// it is already there. Used by scripts/test-web.sh.

import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { pipeline } from "node:stream/promises";

const path = process.argv[2];
const { instance } = await WebAssembly.instantiate(await readFile(new URL("../dist/ramble_web.wasm", import.meta.url)));
const { memory, ramble_model, ramble_answer } = instance.exports;
const length = ramble_model();
const [address, , sum] = new TextDecoder().decode(new Uint8Array(memory.buffer, ramble_answer(), length)).split("\n");

if (!existsSync(path)) {
  const answer = await fetch(address);
  if (!answer.ok) throw new Error(`${address} answered ${answer.status}`);
  await pipeline(answer.body, createWriteStream(path));
}
const hash = createHash("sha256");
await pipeline(createReadStream(path), hash);
if (hash.digest("hex") !== sum) throw new Error(`${path} is not the model that the page asks for`);
