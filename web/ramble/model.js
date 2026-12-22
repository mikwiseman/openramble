// The speech model: downloaded once, when the person asks for it, and kept in
// this browser. This is the only file of the page that asks another server for
// anything, and it only ever asks for this one file. It sends nothing.

const TRIES = [1, 2, 4, 8, 15, 30];
const PIECE = 16 * 1024 * 1024;
/** A connection that brings nothing for so many milliseconds is a lost one. */
const SILENCE = 20_000;

const folder = () => navigator.storage.getDirectory();
/** The name says which model it is, so that another model is another file. */
const nameOf = (model) => `voice-${model.sum.slice(0, 16)}.gguf`;

/** Any model of an earlier version. */
async function removeOthers(home, name) {
  for await (const other of home.keys()) {
    if (other.startsWith("voice-") && !other.startsWith(name)) await home.removeEntry(other).catch(() => {});
  }
}

/** The model kept here, whole and checked, or null. */
export async function kept(model) {
  const home = await folder();
  try {
    await home.getFileHandle(`${nameOf(model)}.checked`);
    const file = await (await home.getFileHandle(nameOf(model))).getFile();
    return file.size === model.size ? file : null;
  } catch {
    return null;
  }
}

/** How much of it has already come. */
export async function begun(model) {
  try {
    return (await (await (await folder()).getFileHandle(nameOf(model))).getFile()).size;
  } catch {
    return 0;
  }
}

/** Forgets the model, for one that turned out to be damaged. */
async function forget(model) {
  const home = await folder();
  for (const name of [`${nameOf(model)}.checked`, nameOf(model)]) await home.removeEntry(name).catch(() => {});
}

/**
 * Brings the model into this browser, going on from where it stopped, and
 * checks every byte. `told` hears how much has come, or that the connection
 * is being waited for. One tab at a time: another tells how far that one is,
 * and finds the model here.
 */
export async function bring(model, sums, told) {
  const watch = setInterval(async () => told(await begun(model), false), 1000);
  const mine = () => {
    clearInterval(watch);
    return receiveAll(model, sums, told);
  };
  return navigator.locks.request("ramble-model", mine).finally(() => clearInterval(watch));
}

async function receiveAll(model, sums, told) {
  const here = await kept(model);
  if (here) return here;
  const home = await folder();
  await removeOthers(home, nameOf(model));
  const { quota = Infinity, usage = 0 } = await navigator.storage.estimate();
  if (quota - usage < model.size - (await begun(model))) throw Object.assign(new Error("no room"), { kind: "full" });

  const handle = await home.getFileHandle(nameOf(model), { create: true });
  const out = await handle.createSyncAccessHandle();
  try {
    for (let tries = 0; out.getSize() < model.size; ) {
      const from = out.getSize();
      try {
        await receive(model, out, told);
      } catch (error) {
        if (error.name === "QuotaExceededError") throw Object.assign(error, { kind: "full" });
        if (error.kind) throw error;
        // Anything that came is a reason to begin counting again.
        tries = out.getSize() > from ? 0 : tries + 1;
        if (tries >= TRIES.length) throw Object.assign(error, { kind: "connection" });
        told(out.getSize(), true);
        await new Promise((go) => setTimeout(go, TRIES[tries] * 1000));
      }
    }
    out.flush();
  } finally {
    out.close();
  }

  const file = await handle.getFile();
  for (let at = 0; at < file.size; at += PIECE) sums.more(await file.slice(at, at + PIECE).arrayBuffer());
  if (sums.sum() !== model.sum) {
    await forget(model);
    throw Object.assign(new Error("damaged"), { kind: "damaged" });
  }
  await home.getFileHandle(`${nameOf(model)}.checked`, { create: true });
  return file;
}

/** One connection, for as long as it lasts. */
async function receive(model, out, told) {
  const from = out.getSize();
  const line = new AbortController();
  let silence = 0;
  const listen = () => {
    clearTimeout(silence);
    silence = setTimeout(() => line.abort(), SILENCE);
  };
  listen();
  try {
    const answer = await fetch(model.address, {
      headers: from ? { Range: `bytes=${from}-` } : {},
      credentials: "omit",
      referrerPolicy: "no-referrer",
      signal: line.signal,
    });
    if (!answer.ok) throw new Error(`the server answered ${answer.status}`);
    let at = answer.status === 206 ? from : 0;
    if (!at) out.truncate(0);
    const reader = answer.body.getReader();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return;
      listen();
      if (at + value.length > model.size) {
        out.truncate(0);
        throw Object.assign(new Error("larger than the model"), { kind: "damaged" });
      }
      out.write(value, { at });
      at += value.length;
      told(at, false);
    }
  } finally {
    clearTimeout(silence);
    line.abort();
  }
}
