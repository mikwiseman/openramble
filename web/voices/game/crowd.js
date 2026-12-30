// The guests as sound: each plays a file of its own from this device, all of
// them together as loud as they are told. What is played is known at every
// moment, so the game can tell a voice from it.

import { decibels } from "../loud.js";
import { shares } from "./rules.js";

/** What each of them plays: see sounds/SOURCES.md. */
const files = (language) => ({ radio: ["song-1", "song-2"], cafe: ["cafe"], neighbours: [`talk-${language}`], band: ["band"], goose: ["goose"] });
/** What a recording calls them. Singing and talking hold a voice, the others don't. */
export const KIND = { radio: "song", cafe: "cafe", neighbours: "talk", band: "band", goose: "goose" };
/** Enough for a noise in a room, and a third of the memory. */
const RATE = 22_050;
/** Nobody comes or goes from one moment to the next. */
const FADE = 0.5;

export function crowd(language) {
  const context = new AudioContext();
  const all = context.createGain();
  const ear = context.createAnalyser();
  all.gain.value = 0;
  ear.fftSize = 2048;
  all.connect(ear).connect(context.destination);
  const samples = new Float32Array(ear.fftSize);
  const loudness = (meter) => {
    meter.getFloatTimeDomainData(samples);
    let sum = 0;
    for (const sample of samples) sum += sample * sample;
    return decibels(sum / samples.length);
  };

  context.resume(); // while the press that began the game still counts
  const list = files(language);
  const sounds = new Map();
  const load = (name) => {
    if (!sounds.has(name)) {
      const file = list[name][Math.floor(Math.random() * list[name].length)];
      sounds.set(name, (async () => {
        const answer = await fetch(new URL(`../sounds/${file}.mp3`, import.meta.url));
        if (!answer.ok) throw new Error(`no sound for ${name}`);
        return { file, buffer: await new OfflineAudioContext(1, 1, RATE).decodeAudioData(await answer.arrayBuffer()) };
      })());
      sounds.get(name).catch(() => sounds.delete(name));
    }
    return sounds.get(name);
  };

  const playing = new Map(); // name: { source, gain, meter, file, long, began, from }
  let volume = 0;

  const ramp = (gain, value, seconds) => {
    gain.cancelScheduledValues(context.currentTime);
    gain.setValueAtTime(gain.value, context.currentTime);
    gain.linearRampToValueAtTime(value, context.currentTime + seconds);
  };

  return {
    /** Fetches somebody's sound before it is needed. */
    load,
    wake: () => context.resume(),
    /** Lets exactly `names` play. */
    async enter(names) {
      const came = await Promise.all(names.map(load));
      const share = shares(names);
      for (const [name, one] of playing) if (!names.includes(name)) { ramp(one.gain.gain, 0, FADE); one.source.stop(context.currentTime + FADE); playing.delete(name); }
      names.forEach((name, turn) => {
        if (!playing.has(name)) {
          const { buffer, file } = came[turn];
          const [source, gain, meter] = [context.createBufferSource(), context.createGain(), context.createAnalyser()];
          Object.assign(source, { buffer, loop: true });
          meter.fftSize = 2048;
          gain.gain.value = 0;
          source.connect(gain).connect(all);
          source.connect(meter);
          // Every game begins somewhere else in the song.
          const from = Math.random() * buffer.duration * 0.7;
          source.start(0, from);
          playing.set(name, { source, gain, meter, file, long: buffer.duration, began: context.currentTime, from });
        }
        ramp(playing.get(name).gain.gain, share[name], FADE);
      });
    },
    /** How loud all of them are, 0...1. */
    volume(value, seconds = 0.15) {
      if (value !== undefined) { volume = value; ramp(all.gain, value, seconds); }
      return volume;
    },
    /** How loud what leaves this device is now, in dB. */
    played: () => loudness(ear),
    /** How loud one of them is now for the eye, 0...1. */
    loud(name) {
      const one = playing.get(name);
      return one && volume ? Math.min(1, Math.max(0, (loudness(one.meter) + 38) / 28)) : 0;
    },
    /** What plays now, and the place in each file: the clean sound can be found again. */
    place: () => [...playing].map(([name, one]) => ({
      kind: KIND[name], file: one.file, share: Math.round(one.gain.gain.value * 1000) / 1000,
      at: Math.round(((one.from + context.currentTime - one.began) % one.long) * 100) / 100,
    })),
    close() {
      ramp(all.gain, 0, FADE);
      setTimeout(() => context.close().catch(() => {}), FADE * 1000 + 100);
    },
  };
}
