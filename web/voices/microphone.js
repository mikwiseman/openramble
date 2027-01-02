// The microphone, open for a whole part of a round. A take is what is heard
// between `begin` and `end`; it goes to the disk while it is spoken, so a page
// that dies loses its last second and no more.

import { decibels, EDGE, FRAME } from "./loud.js";
import { isMacApp, listen } from "./shell.js";

/** The sound as the room is: what a browser does to it can't be undone later. */
const RAW = { echoCancellation: false, noiseSuppression: false, autoGainControl: false };
/** So much is written to the disk at once, in seconds. */
const PIECE = 1;
/** The last word is still in the air when a person presses the button. */
export const AFTER = 350;

/** The worklet, also where a page may only run what it holds itself. */
async function ear(context) {
  const address = new URL("./ear.js", import.meta.url);
  try {
    await context.audioWorklet.addModule(address);
  } catch {
    const text = await (await fetch(address)).text();
    const own = URL.createObjectURL(new Blob([text], { type: "text/javascript" }));
    await context.audioWorklet.addModule(own);
    URL.revokeObjectURL(own);
  }
  return new AudioWorkletNode(context, "voices-ear", { numberOfOutputs: 0 });
}

/** The browser's microphone: one channel of 16 bit samples. */
async function browsers(hear, gone) {
  if (!navigator.mediaDevices?.getUserMedia) throw Object.assign(new Error("no microphone"), { name: "NotFoundError" });
  const context = new AudioContext({ latencyHint: "interactive" });
  let stream;
  let node;
  try {
    [stream, node] = await Promise.all([navigator.mediaDevices.getUserMedia({ audio: RAW }), ear(context)]);
    // A browser without a sound device never starts it.
    await Promise.race([context.resume(), new Promise((_, gone) => setTimeout(gone, 8_000, new Error("no sound device")))]);
  } catch (error) {
    stream?.getTracks().forEach((track) => track.stop());
    context.close().catch(() => {});
    throw error;
  }
  node.port.onmessage = ({ data }) => hear(data, Int16Array.from(data, (sample) => Math.max(-32768, Math.min(32767, Math.round(sample * 32768)))), data.reduce((sum, sample) => sum + (Math.abs(sample) >= EDGE), 0));
  context.createMediaStreamSource(stream).connect(node);

  const [track] = stream.getAudioTracks();
  const hidden = () => { if (document.hidden && matchMedia("(pointer: coarse)").matches) gone(); };
  track.addEventListener("ended", gone);
  track.addEventListener("mute", gone);
  context.addEventListener("statechange", () => { if (context.state === "interrupted") gone(); });
  // An iPhone closes the microphone of a page that is not on the screen.
  document.addEventListener("visibilitychange", hidden);
  return {
    shape: { rate: context.sampleRate, channels: 1, bits: 16 },
    close() {
      document.removeEventListener("visibilitychange", hidden);
      track.stop();
      context.close().catch(() => {});
    },
  };
}

/** What one take has heard so far. */
class Take {
  parts = [];
  waiting = 0;
  samples = 0;
  clipped = 0;
  turn = 0;
  written = [];
  /** Its loudness, frame by frame. */
  levels = [];

  constructor(rate, write, limit) {
    this.limit = limit * rate;
    this.rate = rate;
    this.write = write;
  }

  /** `sound` is what is measured, and `kept` the same moment as it is written down. `clipped` of its samples hit the end of the scale. */
  hear(sound, kept, clipped) {
    // The last buffer can straddle the hard end of a timed talk.
    const left = this.limit - this.samples - this.waiting;
    if (left <= 0) return;
    if (left < sound.length) {
      kept = kept.subarray(0, left * kept.length / sound.length);
      sound = sound.subarray(0, left);
    }
    this.parts.push(kept);
    this.waiting += sound.length;
    this.clipped += clipped;
    if (this.waiting >= this.rate * PIECE) this.flush();
  }

  flush() {
    if (!this.waiting) return;
    const piece = new Uint8Array(this.parts.reduce((sum, part) => sum + part.byteLength, 0));
    let at = 0;
    for (const part of this.parts) {
      piece.set(new Uint8Array(part.buffer, part.byteOffset, part.byteLength), at);
      at += part.byteLength;
    }
    this.samples += this.waiting;
    this.parts = [];
    this.waiting = 0;
    const written = this.write(piece, this.turn++);
    // The end of the take waits for them all, and hears of a full disk there.
    written.catch(() => {});
    this.written.push(written);
  }

  get seconds() { return (this.samples + this.waiting) / this.rate; }
  /** The part of the samples that hit the end of the scale. */
  get peaks() { return this.clipped / Math.max(1, this.samples + this.waiting); }
}

/**
 * Opens it. `lost()` is called when the microphone goes away by itself: a call, another
 * app, a locked screen, a cable. `isSeen` opens the Mac app's camera with it.
 */
export async function open({ lost, isSeen = false }) {
  const recent = []; // the loudness of the last three seconds
  const running = new Set();
  let isOpen = true;
  let frame = Infinity;
  let sum = 0;
  let count = 0;
  let level = 0;
  let rate = 0;
  let heard = 0; // samples since it was opened, also those that nobody keeps
  let awake;
  const isAwake = new Promise((done) => { awake = done; });

  const hear = (sound, kept, clipped) => {
    heard += sound.length;
    if (!isOpen || !rate) return;
    if (awake) {
      if (sound.every((sample) => sample === 0)) return;
      awake();
      awake = null;
    }
    let power = 0;
    for (const sample of sound) {
      power += sample * sample;
      sum += sample * sample;
      count += 1;
      if (count === frame) {
        const now = decibels(sum / frame);
        recent.push(now);
        if (recent.length > 3 / FRAME) recent.shift();
        for (const take of running) take.levels.push(now);
        sum = count = 0;
      }
    }
    // -60 is a quiet room, -20 a voice close by, on a phone that lifts nothing.
    const now = Math.min(1, Math.max(0, (decibels(power / sound.length) + 60) / 40));
    level = Math.max(now, level * Math.exp(-sound.length / rate / 0.08));
    for (const take of running) take.hear(sound, kept, clipped);
  };
  const source = await (isMacApp ? listen : browsers)(hear, () => { if (isOpen) lost(); }, isSeen);
  rate = source.shape.rate;
  frame = Math.round(rate * FRAME);
  // A microphone gives nothing at all while it wakes up, a wireless one for a
  // second or two, and nobody should speak into that. One that is switched off
  // stays like this: then the page goes on, and says that it heard nothing.
  await Promise.race([isAwake, new Promise((done) => setTimeout(done, 4_000))]);
  awake = null;

  return {
    /** How a take is written down: `rate`, `channels` and `bits`. */
    shape: source.shape,
    level: () => level,
    /** So many seconds of sound have arrived since it was opened. */
    heard: () => heard / rate,
    /** The loudness of the last `seconds`, frame by frame. */
    recent: (seconds) => recent.slice(-Math.round(seconds / FRAME)),
    forget: () => { recent.length = 0; },
    /**
     * Begins a take. `write(piece, turn)` keeps a second of it, as
     * bytes. Two takes can run at once: the end of one is still in the air
     * when the next one begins.
     */
    begin(write, limit = Infinity) {
      const take = new Take(rate, write, limit);
      /** Where it begins in all that was heard, in seconds: a film is laid beside it by that. */
      take.from = heard / rate;
      running.add(take);
      return Object.assign(take, {
        /** Ends it, `after` milliseconds from now. All of it is on the disk when this comes back. */
        async end(after = AFTER) {
          if (after) await new Promise((go) => setTimeout(go, after));
          running.delete(take);
          take.flush();
          await Promise.all(take.written);
        },
        /** Ends it for nothing: it was read again. */
        async leave() {
          running.delete(take);
          await Promise.allSettled(take.written);
        },
      });
    },
    close() {
      isOpen = false;
      source.close();
    },
  };
}
