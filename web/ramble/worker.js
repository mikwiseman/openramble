// The desk behind the page: the model, the engine and the text, off the thread
// that draws. The page sends sound and gets words. Nothing here is stored
// except the model.

import { bring } from "./model.js";

const text = new TextDecoder();
const bytes = new TextEncoder();
const PIECE = 16 * 1024 * 1024;

/** Whether this browser has relaxed vectors: one small program that uses them. */
const RELAXED = WebAssembly.validate(
  new Uint8Array([
    0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 15, 1, 13, 0, 65, 1, 253, 15, 65, 2, 253, 15,
    253, 128, 2, 11,
  ]),
);

/** Half of the logical processors, and all of them where there are only a few. */
const cores = navigator.hardwareConcurrency || 4;
const THREADS = cores <= 4 ? cores : Math.min(8, Math.ceil(cores / 2));

let desk = null;
let opened = null;
let engine = null;

/** Lays bytes on the desk for the next call. */
function give(data) {
  const place = desk.ramble_room(data.byteLength);
  new Uint8Array(desk.memory.buffer, place, data.byteLength).set(new Uint8Array(data.buffer ?? data, data.byteOffset ?? 0, data.byteLength));
}
const taken = (length) => new Uint8Array(desk.memory.buffer, desk.ramble_answer(), length);
const said = (length) => text.decode(taken(length));

const sums = { more: (part) => (give(part), desk.ramble_sum_more()), sum: () => said(desk.ramble_sum()) };

/** The text and the sums: 2 MB that come when they are first needed. */
function openDesk() {
  opened ??= WebAssembly.instantiateStreaming(fetch(new URL("./ramble_web.wasm", import.meta.url))).then(
    ({ instance }) => { desk = instance.exports; },
    (error) => {
      opened = null;
      throw error;
    },
  );
  return opened;
}

/** Puts the model into the engine's memory and starts its threads. */
async function openEngine(file) {
  const program = new URL(RELAXED ? "./engine-relaxed.js" : "./engine.js", import.meta.url).href;
  const { default: start } = await import(program);
  // Its threads are held by the page's policy too: see `work` in app.js.
  const thread = new Blob([`import ${JSON.stringify(program)};`], { type: "text/javascript" });
  const made = await start({ threads: THREADS, mainScriptUrlOrBlob: URL.createObjectURL(thread) });
  const place = made._ramble_room(file.size);
  if (!place) throw new Error("out of memory");
  for (let at = 0; at < file.size; at += PIECE) {
    const part = new Uint8Array(await file.slice(at, at + PIECE).arrayBuffer());
    new Uint8Array(made.wasmMemory.buffer, place, file.size).set(part, at);
  }
  if (!made._ramble_open(place, file.size, THREADS)) throw new Error(made.UTF8ToString(made._ramble_problem()));
  engine = made;
}

/** The words in one channel of sound, a piece at a time. */
function hear({ id, sound, rate, dictated }) {
  give(sound);
  const pieces = desk.ramble_listen(rate, dictated);
  const heard = [];
  for (let at = 0; at < pieces; at += 1) {
    const samples = taken(desk.ramble_piece(at));
    const count = samples.byteLength / 4;
    const place = engine._ramble_samples(count);
    if (!place) throw new Error("out of memory");
    new Uint8Array(engine.wasmMemory.buffer, place, samples.byteLength).set(samples);
    const words = engine._ramble_hear(count);
    if (!words) throw new Error(engine.UTF8ToString(engine._ramble_problem()));
    heard.push(engine.UTF8ToString(words).trim());
    postMessage({ what: "piece", id, part: (at + 1) / pieces });
  }
  give(bytes.encode(heard.filter(Boolean).join(" ")));
  return said(desk.ramble_write());
}

const jobs = {
  /** Has the model here, from this browser or from its server, and the engine ready. */
  async bring({ model }) {
    await openDesk();
    const file = await bring(model, sums, (received, waiting) => postMessage({ what: "received", received, waiting }));
    await openEngine(file).catch((error) => { throw Object.assign(error, { kind: "engine" }); });
  },
  hear,
  async shape({ words, recipe }) {
    await openDesk();
    give(bytes.encode(words));
    return said(desk.ramble_shape(recipe));
  },
};

async function work(data) {
  try {
    postMessage({ what: "done", id: data.id, answer: await jobs[data.job](data) });
  } catch (error) {
    postMessage({ what: "failed", id: data.id, kind: error.kind ?? "other", detail: String(error.message ?? error) });
  }
}

// One job after another, in the order they were asked for: words that were said
// while the model is on its way wait for it. A shape needs no engine.
let last = Promise.resolve();
addEventListener("message", ({ data }) => {
  if (data.job === "shape") work(data);
  else last = last.then(() => work(data));
});
