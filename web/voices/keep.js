// What is kept on this device: who signed, and every take. IndexedDB, because it
// holds sound and survives a closed page.

const NAME = "ramble-voices";
let opened = null;

const asked = (request) => new Promise((done, failed) => {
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
      done(request.result);
    };
    request.onerror = () => { opened = null; failed(request.error); };
  });
  return opened;
}

/** Does `work` with the stores in one piece: all of it is kept, or nothing. */
async function within(stores, mode, work) {
  const transaction = (await base()).transaction(stores, mode);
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

export const takes = () => within(["takes"], "readonly", (store) => asked(store.getAll()));
export const saveTake = (take) => within(["takes"], "readwrite", (store) => asked(store.put(take)));
export const savePiece = (id, turn, piece) => within(["pieces"], "readwrite", (store) => asked(store.put(piece, [id, turn])));

/** Takes a take away for good. */
export const drop = (id) => within(["takes", "pieces"], "readwrite", (takes, pieces) => Promise.all([asked(takes.delete(id)), asked(pieces.delete(piecesOf(id)))]));

/** The take was sent long ago, or room is needed: its sound goes, and what it was stays. */
export const letGo = (take) => within(["takes", "pieces"], "readwrite", (takes, pieces) => Promise.all([asked(takes.put({ ...take, state: "gone" })), asked(pieces.delete(piecesOf(take.id)))]));

/** The sound of a take, as the bytes it was written in. */
export const pieces = (id) => within(["pieces"], "readonly", (store) => asked(store.getAll(piecesOf(id))));

export const forget = () => within(["person", "takes", "pieces"], "readwrite", (...stores) => Promise.all(stores.map((store) => asked(store.clear()))));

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
