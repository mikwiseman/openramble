// The way out of this device: one file, which the person sends by themselves.
// Nothing here asks a server. The file is a ZIP that any computer opens, with
// voices.json, which says who it is from and what is in it, a WAV for each
// recording, and an MP4 beside it where a film belongs to it. mac/voices.py takes
// it in.

import { wav } from "./keep.js";
import { isMacApp, share } from "./shell.js";

/** More than this goes into a second file: messengers take 2 GB, and a phone has to hold it. */
export const MOST = 300e6;
/** What fits into one letter: a mail service takes 20 MB, and a file grows by a third on its way. */
export const LETTER = 14e6;

const TABLE = Uint32Array.from({ length: 256 }, (_, one) => {
  for (let bit = 0; bit < 8; bit += 1) one = one & 1 ? (one >>> 1) ^ 0xedb88320 : one >>> 1;
  return one;
});
/** The CRC-32 of the parts, one after another. */
export function crc32(parts) {
  let sum = -1;
  for (const part of parts) for (const byte of new Uint8Array(part.buffer ?? part, part.byteOffset ?? 0, part.byteLength)) sum = (sum >>> 8) ^ TABLE[(sum ^ byte) & 255];
  return ~sum >>> 0;
}

/** A ZIP of `files`, nothing pressed together: each has a name, a body and its crc. */
export function zip(files) {
  const JANUARY_1980 = 0x21;
  const inside = [];
  const list = [];
  let at = 0;
  let listed = 0;
  const numbers = (length, values) => {
    const view = new DataView(new ArrayBuffer(length));
    for (const [place, size, value] of values) view[`setUint${size}`](place, value, true);
    return view;
  };
  for (const { name, body, crc } of files) {
    const called = new TextEncoder().encode(name);
    const shared = (from) => [[from, 16, 20], [from + 8, 16, JANUARY_1980], [from + 10, 32, crc], [from + 14, 32, body.size], [from + 18, 32, body.size], [from + 22, 16, called.length]];
    inside.push(numbers(30, [[0, 32, 0x04034b50], ...shared(4)]), called, body);
    list.push(numbers(46, [[0, 32, 0x02014b50], [4, 16, 20], ...shared(6), [42, 32, at]]), called);
    at += 30 + called.length + body.size;
    listed += 46 + called.length;
  }
  const end = numbers(22, [[0, 32, 0x06054b50], [8, 16, files.length], [10, 16, files.length], [12, 32, listed], [16, 32, at]]);
  return new Blob([...inside, ...list, end], { type: "application/zip" });
}

/**
 * The takes that a guest may share: sentences of the app, read in quiet or against
 * the app's own sounds. In all others there may be somebody who didn't agree, or
 * music that isn't ours.
 */
export const shareable = (takes) => takes.filter(({ kind, state, cut, noise }) => kind === "read" && state === "ready" && !cut && (noise.kind === "none" || noise.from === "this"));

/** `text` with the names in it. */
export const filled = (text, values) => text.replace(/\{(\w+)\}/g, (whole, name) => values[name] ?? whole);

/** All that a person agrees to, as they see it. This is what the file carries. */
export function agreement(words, values) {
  const parts = [...words.parts, [words.more, ""], ...words.details].map(([head, text]) => [head, text].filter(Boolean).join(". "));
  return filled([words.title, words.lead, ...parts, words.tick, words.signs].join("\n\n"), values);
}

/** `round` is for a page whose recordings are for something else than teaching: they keep another name all the way. */
function file(person, word, { round, ...rest }, sounds = []) {
  const name = `ramble-${round ?? "voice"}-${person.slice(0, 4)}-${word}`;
  const letter = round ? { round, ...rest } : rest;
  const written = new TextEncoder().encode(JSON.stringify({ version: 1, person, ...letter }, null, 1));
  const whole = zip([{ name: `${name}/voices.json`, body: new Blob([written]), crc: crc32([written]) }, ...sounds.map((sound) => ({ ...sound, name: `${name}/${sound.name}` }))]);
  return new File([whole], `${name}.zip`, { type: "application/zip" });
}

/** The first of `takes` that fit into one file. */
export function fitting(takes, most = MOST) {
  let bytes = 0;
  const end = takes.findIndex((take) => (bytes += take.seconds * take.rate * (take.channels ?? 1) * (take.bits ?? 16) / 8) > most);
  return end < 0 ? takes : takes.slice(0, Math.max(end, 1));
}

/**
 * A file with `takes`. It also names all recordings that ever left this device,
 * so that the other side notices when a file before this one got lost. `signed`
 * are the papers of somebody who was invited, `agreed` the page of offer.js.
 */
export async function pack({ person, number, signed, agreed, isTry, takes, before, soundOf, filmOf, round }) {
  const sounds = [];
  const about = [];
  for (const { state, sent, ...take } of takes) {
    const parts = wav(await soundOf(take.id), take);
    const [body, crc] = [new Blob(parts), crc32(parts)];
    sounds.push({ name: `${take.id}.wav`, body, crc });
    let { film } = take;
    if (film) {
      const seen = await filmOf(take.id);
      const [body, crc] = [new Blob([seen]), crc32([seen])];
      sounds.push({ name: `${take.id}.mp4`, body, crc });
      film = { ...film, bytes: body.size, crc };
    }
    about.push({ ...take, bytes: body.size, crc, ...(film ? { film } : {}) });
  }
  const all = [...new Set([...before, ...takes.map(({ id }) => id)])];
  return file(person, number, { round, time: new Date().toISOString(), ...(isTry ? { try: true } : {}), signed, agreed, takes: about, all }, sounds);
}

/** The note that asks the other side to delete everything of this person. */
export const farewell = (person, round) => file(person, "delete", { round, time: new Date().toISOString(), delete: true });

/**
 * How a file leaves this device: "share" is the system's own sheet, with AirDrop
 * and messengers. Chromium hands on only kinds of files from a list of its own,
 * and ZIP is not one of them, so there it is saved.
 */
export function way(parcel) {
  if (isMacApp) return "share";
  const isChromium = Boolean(navigator.userAgentData) || /Chrom(e|ium)\//.test(navigator.userAgent);
  return !isChromium && navigator.canShare?.({ files: [parcel] }) ? "share" : "save";
}

/** Gives the file away. Says "share" or "save" for how it went, and null when the person said no. */
export async function give(parcel, saveWords) {
  if (isMacApp) {
    await save(parcel);
    return share(parcel.name, saveWords);
  }
  if (way(parcel) === "share") {
    try {
      await navigator.share({ files: [parcel] });
      return "share";
    } catch (error) {
      if (error.name === "AbortError") return null;
    }
  }
  try {
    await save(parcel);
    return "save";
  } catch (error) {
    if (error.code === "declined") return null;
    throw error;
  }
}

async function save(parcel) {
  // A page of claude.ai can't save by itself and asks for it.
  if (window.claude?.use) return (await window.claude.use("downloads")).save({ filename: parcel.name, data: parcel });
  const address = URL.createObjectURL(parcel);
  const link = Object.assign(document.createElement("a"), { href: address, download: parcel.name });
  link.click();
  setTimeout(() => URL.revokeObjectURL(address), 60_000);
}
