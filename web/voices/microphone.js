// The microphone, open for a whole part of a round. A take is what is heard
// between `begin` and `end`; it goes to the disk while it is spoken, so a page
// that dies loses its last second and no more.

import { decibels, FRAME } from "./loud.js";
import { isMacApp, listen } from "./shell.js";

/** The sound as the room is: what a browser does to it can't be undone later. */
const RAW = { echoCancellation: false, noiseSuppression: false, autoGainControl: false };
/** So much is written to the disk at once, in seconds. */
const PIECE = 1;
/** The last word is still in the air when a person presses the button. */
const AFTER = 350;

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

/** The microphone the browser gives, or the one whose name is like `own`, where a page needs that. */
async function microphone(own) {
  const stream = await navigator.mediaDevices.getUserMedia({ audio: RAW });
  if (!own || own.test(stream.getAudioTracks()[0].label)) return stream;
  // The names are only told after a person allowed the first one.
  const other = (await navigator.mediaDevices.enumerateDevices()).find(({ kind, label }) => kind === "audioinput" && own.test(label));
  stream.getTracks().forEach((track) => track.stop());
  if (!other) throw Object.assign(new Error("another microphone"), { name: "OtherMicrophone" });
  return navigator.mediaDevices.getUserMedia({ audio: { ...RAW, deviceId: { exact: other.deviceId } } });
}

/** The browser's microphone: one channel of 16 bit samples. */
async function browsers(hear, gone, own) {
  if (!navigator.mediaDevices?.getUserMedia) throw Object.assign(new Error("no microphone"), { name: "NotFoundError" });
  const context = new AudioContext({ latencyHint: "interactive" });
  let stream;
  let node;
  try {
    [stream, node] = await Promise.all([microphone(own), ear(context)]);
    // A browser without a sound device never starts it.
    await Promise.race([context.resume(), new Promise((_, gone) => setTimeout(gone, 8_000, new Error("no sound device")))]);
  } catch (error) {
    stream?.getTracks().forEach((track) => track.stop());
    context.close().catch(() => {});
    throw error;
  }
  node.port.onmessage = ({ data }) => hear(data, Int16Array.from(data, (sample) => Math.max(-32768, Math.min(32767, Math.round(sample * 32768)))));
  context.createMediaStreamSource(stream).connect(node);

  const [track] = stream.getAudioTracks();
  const hidden = () => { if (document.hidden && matchMedia("(pointer: coarse)").matches) gone(); };
  track.addEventListener("ended", gone);
  track.addEventListener("mute", gone);
  context.addEventListener("statechange", () => { if (context.state === "interrupted") gone(); });
  // An iPhone closes the microphone of a page that is not on the screen.
  document.addEventListener("visibilitychange", hidden);
  return {
    // A page that asks for one microphone also wants to know what it got, and what the browser changes in it.
    shape: { rate: context.sampleRate, channels: 1, bits: 16, ...(own ? { microphone: track.label, changed: Object.keys(RAW).filter((name) => track.getSettings()[name] === true) } : {}) },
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

  constructor(rate, write) {
    this.rate = rate;
    this.write = write;
  }

  /** `sound` is what is measured, and `kept` the same moment as it is written down. */
  hear(sound, kept) {
    this.parts.push(kept);
    this.waiting += sound.length;
    for (const sample of sound) if (Math.abs(sample) >= 0.999) this.clipped += 1;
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
 * app, a locked screen, a cable. With `own` only a microphone with such a name will do.
 */
export async function open({ lost, own }) {
  const recent = []; // the loudness of the last three seconds
  const running = new Set();
  let isOpen = true;
  let frame = Infinity;
  let sum = 0;
  let count = 0;
  let level = 0;
  let rate = 0;
  let awake;
  const isAwake = new Promise((done) => { awake = done; });

  const hear = (sound, kept) => {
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
    for (const take of running) take.hear(sound, kept);
  };
  const source = await (isMacApp ? listen : browsers)(hear, () => { if (isOpen) lost(); }, own);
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
    /** The loudness of the last `seconds`, frame by frame. */
    recent: (seconds) => recent.slice(-Math.round(seconds / FRAME)),
    forget: () => { recent.length = 0; },
    /**
     * Begins a take. `write(piece, turn)` keeps a second of it, as
     * bytes. Two takes can run at once: the end of one is still in the air
     * when the next one begins.
     */
    begin(write) {
      const take = new Take(rate, write);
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
