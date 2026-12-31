// The Mac app (apps/voices-mac) shows these same pages in a window of its own and
// gives them what a browser doesn't have: the three microphones of a MacBook side
// by side, a film that keeps time with them, and the Mac's share menu. Everywhere
// else this is unused.

import { EDGE } from "./loud.js";

const shell = globalThis.webkit?.messageHandlers?.voices;
export const isMacApp = Boolean(shell);

/** One request to the app. It says no with the name of an error, as a browser would. */
const ask = (what) => shell.postMessage(what).catch((error) => { throw Object.assign(new Error(String(error)), { name: String(error?.message ?? error) }); });

/**
 * The Mac's microphones, as whole 24 bit samples with the channels side by side.
 * They come as the body of an answer that ends when the microphone does. `hear` also
 * learns in how many frames one of them hit the end of its scale. With
 * `isSeen` the camera opens as well, which only the whisper round's app may do.
 */
export async function listen(hear, gone, isSeen) {
  // The three are quieter than the sound a Mac usually gives: `lift` dB are added to what is measured, never to what is kept.
  const { rate, channels, lift, model } = await ask({ ask: "listen", ...(isSeen ? { look: true } : {}) });
  const reader = (await fetch(new URL("./ear", import.meta.url))).body.getReader();
  const size = channels * 3;
  const scale = 10 ** (lift / 20) / 8_388_608;
  let rest = new Uint8Array(0);
  (async () => {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return gone();
      const bytes = new Uint8Array(rest.length + value.length);
      bytes.set(rest);
      bytes.set(value, rest.length);
      const frames = Math.floor(bytes.length / size);
      rest = bytes.slice(frames * size);
      if (!frames) continue;
      const sound = new Float32Array(frames);
      let clipped = 0;
      for (let at = 0; at < frames; at += 1) {
        let loudest = 0;
        for (let channel = channels - 1; channel >= 0; channel -= 1) {
          const from = at * size + channel * 3;
          const sample = ((bytes[from] | (bytes[from + 1] << 8) | (bytes[from + 2] << 16)) << 8) >> 8;
          loudest = Math.max(loudest, Math.abs(sample));
          // The first of them is measured.
          sound[at] = sample * scale;
        }
        if (loudest >= EDGE * 8_388_608) clipped += 1;
      }
      hear(sound, bytes.slice(0, frames * size), clipped);
    }
  })().catch(gone);
  return { shape: { rate, channels, bits: 24, lift, model }, close: () => { reader.cancel().catch(() => {}); ask({ ask: "stop" }).catch(() => {}); } };
}

/** What the camera sees now: a small picture, null before the first one, and whether a face is in it. */
export async function look() {
  const answer = await fetch(new URL("./eye", import.meta.url));
  return { picture: answer.status === 200 ? await answer.blob() : null, isFaceThere: answer.headers.get("Face") === "yes" };
}

/** Where this moment will stand in the sound, in seconds since the microphones opened. It arrives a little later. */
export const now = () => ask({ ask: "now" });

/** From now on the camera's pictures are kept. */
export const film = () => ask({ ask: "film" });

/**
 * Ends the film. `about` has its first picture as `began`, in seconds since the
 * microphones opened, `seconds`, `pictures`, `width`, `height`, and `faces`, the
 * share of its pictures with a face. `body` is the MP4.
 */
export async function cut() {
  const about = await ask({ ask: "cut" });
  return { about, body: await (await fetch(new URL("./film", import.meta.url))).arrayBuffer() };
}

/**
 * The Mac's share menu for a file that the page has just handed to the app, with
 * "Save the file" on top. Says "share", "save", or null when it was closed, and
 * throws when the file went nowhere.
 */
export async function share(name, save) {
  const how = await ask({ ask: "share", name, save });
  if (how === "failed") throw new Error("the file went nowhere");
  return how;
}

/** The app deletes the files that it was handed. A browser keeps none. */
export const forgetFiles = async () => { if (isMacApp) await ask({ ask: "forget" }); };
