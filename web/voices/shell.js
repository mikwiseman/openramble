// The Mac app (apps/voices-mac) shows these same pages in a window of its own and
// gives them two things that a browser doesn't have: the three microphones of a
// MacBook side by side, and the Mac's share menu. Everywhere else this is unused.

const shell = globalThis.webkit?.messageHandlers?.voices;
export const isMacApp = Boolean(shell);

/** One request to the app. It says no with the name of an error, as a browser would. */
const ask = (what) => shell.postMessage(what).catch((error) => { throw Object.assign(new Error(String(error)), { name: String(error?.message ?? error) }); });

/**
 * The Mac's microphones, as whole 24 bit samples with the channels side by side.
 * They come as the body of an answer that ends when the microphone does.
 */
export async function listen(hear, gone) {
  // The three are quieter than the sound a Mac usually gives: `lift` dB are added to what is measured, never to what is kept.
  const { rate, channels, lift, model } = await ask({ ask: "listen" });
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
      for (let at = 0; at < frames; at += 1) {
        const from = at * size;
        sound[at] = (((bytes[from] | (bytes[from + 1] << 8) | (bytes[from + 2] << 16)) << 8) >> 8) * scale;
      }
      hear(sound, bytes.slice(0, frames * size));
    }
  })().catch(gone);
  return { shape: { rate, channels, bits: 24, model }, close: () => { reader.cancel().catch(() => {}); ask({ ask: "stop" }).catch(() => {}); } };
}

/**
 * The Mac's share menu for a file that the page has just handed to the app, with
 * "Save the file" on top. Says "share", "save", or null when it was closed.
 */
export const share = (name, save) => ask({ ask: "share", name, save });
