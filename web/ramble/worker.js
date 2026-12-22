// The desk behind the page: the model, the engine and the text, off the thread
// that draws. The page sends sound and gets words. Nothing here is stored
// except the model.

import { bring, forget } from "./model.js";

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

/**
 * One thread for each real processor, eight at the most. Where a browser counts
 * more than four, two of them are mostly one, but not on a Mac: there each is
 * real, and eight threads take two thirds of the time of four.
 */
const cores = navigator.hardwareConcurrency || 4;
const THREADS = Math.min(8, cores <= 4 || /^Mac/.test(navigator.platform) ? cores : Math.ceil(cores / 2));

let desk = null;
let opened = null;
/** The engine's program with its threads, and where the model lies in its memory. */
let engine = null;
let place = 0;

/** Lays bytes on the desk for the next call. */
function give(data) {
  const place = desk.ramble_room(data.byteLength);
  new Uint8Array(desk.memory.buffer, place, data.byteLength).set(new Uint8Array(data.buffer ?? data, data.byteOffset ?? 0, data.byteLength));
}
const taken = (length) => new Uint8Array(desk.memory.buffer, desk.ramble_answer(), length);
const said = (length) => text.decode(taken(length));

const sums = { more: (part) => (give(part), desk.ramble_sum_more()), sum: () => said(desk.ramble_sum()) };

/** Waits for a file of the page, but not for ever: a server may never answer. */
const come = (file) => Promise.race([file, new Promise((_, gone) => setTimeout(gone, 60_000, new Error("a file of the page did not come")))]);

/** The text and the sums: 2 MB that come when they are first needed. */
function openDesk() {
  opened ??= come(WebAssembly.instantiateStreaming(fetch(new URL("./ramble_web.wasm", import.meta.url)))).then(
    ({ instance }) => { desk = instance.exports; },
    (error) => {
      opened = null;
      throw error;
    },
  );
  return opened;
}

const memory = () => Object.assign(new Error("out of memory"), { kind: "memory" });

/** Starts the engine's program and its threads, once, and gives the place for the model in its memory. */
async function room(size) {
  if (!engine) {
    const program = RELAXED ? "engine-relaxed" : "engine";
    // Its threads are held by the page's policy too: see `work` in app.js. They
    // bring the program with them: the engine would wait for a thread whose
    // file did not come.
    const [{ default: start }, source] = await come(Promise.all([
      import(new URL(`./${program}.js`, import.meta.url).href),
      fetch(new URL(`./${program}.js`, import.meta.url)).then((answer) => {
        if (!answer.ok) throw new Error(`the server answered ${answer.status}`);
        return answer.arrayBuffer();
      }),
    ]));
    const thread = new Blob([source], { type: "text/javascript" });
    // A browser without 640 MB to give says so in words of its own.
    const made = await come(start({ threads: THREADS, mainScriptUrlOrBlob: URL.createObjectURL(thread) })).catch((error) => {
      throw error instanceof RangeError || /memory/i.test(error.message) ? memory() : error;
    });
    place = made._ramble_room(size);
    engine = made;
  }
  if (!place) throw memory();
  return new Uint8Array(engine.wasmMemory.buffer, place, size);
}

/** Has the engine open the model, which is copied from `file` or lies in its place already. */
async function openEngine(file, model) {
  const { size } = model;
  const bytes = await room(size);
  for (let at = 0; file && at < size; at += PIECE) bytes.set(new Uint8Array(await file.slice(at, at + PIECE).arrayBuffer()), at);
  if (engine._ramble_open(place, size, THREADS)) return;
  const problem = engine.UTF8ToString(engine._ramble_problem());
  if (problem === "out of memory") throw memory();
  // It was whole when it came. The browser has lost a part of it since.
  await forget(model);
  throw Object.assign(new Error(problem), { kind: "damaged" });
}

/** The words in one channel of sound, a piece at a time. */
function hear({ id, sound, rate, dictated }) {
  give(sound);
  const pieces = desk.ramble_listen(rate, dictated);
  const heard = [];
  for (let at = 0; at < pieces; at += 1) {
    const samples = taken(desk.ramble_piece(at));
    const count = samples.byteLength / 4;
    const ears = engine._ramble_samples(count);
    if (!ears) throw memory();
    new Uint8Array(engine.wasmMemory.buffer, ears, samples.byteLength).set(samples);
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
    const told = (received, waiting) => postMessage({ what: "received", received, waiting });
    await openEngine(await bring(model, sums, told, () => room(model.size)), model);
  },
  hear,
  async shape({ words, recipe }) {
    await openDesk();
    give(bytes.encode(words));
    return said(desk.ramble_shape(recipe));
  },
};

/**
 * Ends the threads and lets the engine's memory go: the page is being left. The
 * desk does not close itself: Chromium then keeps an engine now and again.
 */
function leave({ left }) {
  engine?.PThread.terminateAllThreads();
  engine = null;
  Atomics.store(left, 0, 1);
}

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
  if (data.job === "leave") leave(data);
  else if (data.job === "shape") work(data);
  else last = last.then(() => work(data));
});
// The page knows by this that the file is here.
postMessage({ what: "here" });
