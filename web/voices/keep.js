// What is kept on this device: who signed, and every take. IndexedDB, because it
// holds sound and survives a closed page.

let NAME = "ramble-voices";
/** Another page keeps its own things apart. Said before anything is asked of the store. */
export const named = (name) => { NAME = name; };
let opened = null;
let hasOpened = false;
let isLasting = true;

/** False in a window that may keep nothing: what is said there lives as long as the page. */
export const lasts = () => isLasting;

const asked = (request) => !(request instanceof IDBRequest) ? request : new Promise((done, failed) => {
  request.onsuccess = () => done(request.result);
  request.onerror = () => failed(request.error);
});

function base() {
  opened ??= new Promise((done, failed) => {
    const request = indexedDB.open(NAME, 1);
    request.onupgradeneeded = () => {
      request.result.createObjectStore("person");
      request.result.createObjectStore("takes", { keyPath: "id" });
      request.result.createObjectStore("pieces");
    };
    request.onsuccess = () => {
      // Safari may close it behind the page's back: the next question opens it again.
      request.result.onclose = () => { opened = null; };
      // Another window deletes everything: this one lets go of it.
      request.result.onversionchange = () => { opened = null; request.result.close(); };
      hasOpened = true;
      done(request.result);
    };
    request.onerror = () => failed(request.error);
  }).catch(async (error) => {
    if (!hasOpened && await isForbidden(error)) { isLasting = false; return null; }
    opened = null;
    throw error;
  });
  return opened;
}

/** Whether the browser lets this window keep nothing: a small preview, a page inside another in a private window. */
async function isForbidden(error) {
  if (error?.name === "SecurityError") return true;
  // Chrome calls it an unknown error, and is clearer about locks.
  return Boolean(await navigator.locks?.query().then(() => false, (refused) => refused.name === "SecurityError"));
}

/** What is kept there, and stores that answer like those of the database as far as this file asks. */
const memory = { person: new Map(), takes: new Map(), pieces: new Map() };
function inMemory(name) {
  const all = memory[name]; // a key as text: the key and its value
  const among = (range) => [...all.values()].filter(([key]) => !range || range.includes(key));
  return {
    get: (key) => structuredClone(all.get(JSON.stringify(key))?.[1]),
    getAll: (range) => among(range).map(([, value]) => structuredClone(value)),
    put(value, key = value.id) { all.set(JSON.stringify(key), [key, structuredClone(value)]); },
    delete(what) { for (const [key] of what instanceof IDBKeyRange ? among(what) : [[what]]) all.delete(JSON.stringify(key)); },
    clear: () => all.clear(),
  };
}

/** Does `work` with the stores in one piece: all of it is kept, or nothing. */
async function within(stores, mode, work) {
  const database = await base();
  if (!database) return work(...stores.map(inMemory));
  const transaction = database.transaction(stores, mode);
  const whole = new Promise((done, failed) => {
    transaction.oncomplete = done;
    transaction.onabort = transaction.onerror = () => failed(transaction.error);
  });
  whole.catch(() => {});
  const result = await work(...stores.map((name) => transaction.objectStore(name)));
  await whole;
  return result;
}

export const person = () => within(["person"], "readonly", (store) => asked(store.get("me")));
export const savePerson = (value) => within(["person"], "readwrite", (store) => asked(store.put(value, "me")));

const piecesOf = (id) => IDBKeyRange.bound([id, 0], [id, Infinity]);
/** Behind the pieces of a take stands its film, if it has one. */
const filmOf = (id) => [id, "film"];
const allOf = (id) => IDBKeyRange.bound([id, 0], filmOf(id));

export const takes = () => within(["takes"], "readonly", (store) => asked(store.getAll()));
export const saveTake = (take) => within(["takes"], "readwrite", (store) => asked(store.put(take)));
export const savePiece = (id, turn, piece) => within(["pieces"], "readwrite", (store) => asked(store.put(piece, [id, turn])));

/** Takes a take away for good. */
export const drop = (id) => within(["takes", "pieces"], "readwrite", (takes, pieces) => Promise.all([asked(takes.delete(id)), asked(pieces.delete(allOf(id)))]));

/** The take was sent long ago, or room is needed: its sound goes, and what it was stays. */
export const letGo = (take) => within(["takes", "pieces"], "readwrite", (takes, pieces) => Promise.all([asked(takes.put({ ...take, state: "gone" })), asked(pieces.delete(allOf(take.id)))]));

/** The sound of a take, as the bytes it was written in. */
export const pieces = (id) => within(["pieces"], "readonly", (store) => asked(store.getAll(piecesOf(id))));

export const saveFilm = (id, film) => within(["pieces"], "readwrite", (store) => asked(store.put(film, filmOf(id))));
export const film = (id) => within(["pieces"], "readonly", (store) => asked(store.get(filmOf(id))));

/**
 * Deletes all of it, and the file on the disk that it stood in: what is only taken
 * out of a database can be found in its empty pages for a long time.
 */
export async function forget() {
  await within(["person", "takes", "pieces"], "readwrite", (...stores) => Promise.all(stores.map((store) => asked(store.clear()))));
  const database = await base();
  if (!database) return;
  opened = null;
  database.close();
  await new Promise((done) => {
    const request = indexedDB.deleteDatabase(NAME);
    request.onsuccess = request.onerror = request.onblocked = done;
  });
}

/** What the first microphone of a take heard, between -1 and 1, and `lift` dB louder. */
export function firstOf(parts, { channels = 1, bits = 16, lift = 0 }) {
  const [size, whole] = [bits / 8, (channels * bits) / 8];
  const scale = 10 ** (lift / 20) / 2 ** (bits - 1);
  const sound = new Float32Array(parts.reduce((sum, part) => sum + part.byteLength, 0) / whole);
  let at = 0;
  for (const part of parts) {
    const bytes = new DataView(part.buffer ?? part, part.byteOffset ?? 0, part.byteLength);
    for (let from = 0; from + whole <= part.byteLength; from += whole) {
      // The highest byte has the sign. A quiet whisper of a MacBook stands in the lowest one.
      let sample = bytes.getInt8(from + size - 1);
      for (let low = size - 2; low >= 0; low -= 1) sample = sample * 256 + bytes.getUint8(from + low);
      sound[at++] = sample * scale;
    }
  }
  return sound;
}

/** Samples as a WAV file, in parts. */
export function wav(parts, { rate, channels = 1, bits = 16 }) {
  const whole = channels * bits / 8;
  const bytes = parts.reduce((sum, part) => sum + part.byteLength, 0);
  const head = new DataView(new ArrayBuffer(44));
  const word = (at, text) => [...text].forEach((letter, by) => head.setUint8(at + by, letter.charCodeAt(0)));
  word(0, "RIFF");
  head.setUint32(4, 36 + bytes, true);
  word(8, "WAVEfmt ");
  head.setUint32(16, 16, true);
  head.setUint16(20, 1, true);
  head.setUint16(22, channels, true);
  head.setUint32(24, rate, true);
  head.setUint32(28, rate * whole, true);
  head.setUint16(32, whole, true);
  head.setUint16(34, bits, true);
  word(36, "data");
  head.setUint32(40, bytes, true);
  return [head, ...parts];
}
