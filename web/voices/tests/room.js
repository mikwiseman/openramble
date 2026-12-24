// A room for the tests: it stands in front of the page's own scripts and gives
// them a microphone that hears a speaker, the noise of a room, music from
// another device, and what the page itself plays. `room` turns each of them.
(() => {
  const room = (window.room = { speech: 0.5, hum: 0.0006, other: 0, coupling: 0.5, tracks: [], played: null, asleep: 0 });

  class Player extends EventTarget {
    volume = 1;
    paused = true;
    ended = false;
    loop = false;
    currentTime = 0;
    async play() { this.paused = false; room.played = this; }
    pause() { this.paused = true; }
    removeAttribute() {}
    load() {}
  }
  window.Audio = Player;

  /** The speaker without the long pauses of a speech. */
  function brisk(context, whole) {
    const [heard, frame] = [whole.getChannelData(0), Math.round(whole.sampleRate / 20)];
    const kept = [];
    let still = 0;
    for (let at = 0; at + frame <= heard.length; at += frame) {
      const part = heard.subarray(at, at + frame);
      still = Math.sqrt(part.reduce((sum, one) => sum + one * one, 0) / frame) < 0.02 ? still + 1 : 0;
      if (still < 5) kept.push(part);
    }
    const buffer = context.createBuffer(1, kept.length * frame, whole.sampleRate);
    kept.forEach((part, turn) => buffer.getChannelData(0).set(part, turn * frame));
    return buffer;
  }

  let speech;
  navigator.mediaDevices.getUserMedia = async (wanted) => {
    room.wanted = wanted;
    const asked = performance.now();
    if (room.refuses) throw new DOMException("", room.refuses);
    const context = new AudioContext();
    speech ??= brisk(context, await context.decodeAudioData(await (await fetch("speech.wav")).arrayBuffer()));
    const noise = context.createBuffer(1, context.sampleRate * 2, context.sampleRate);
    const samples = noise.getChannelData(0);
    for (let at = 0; at < samples.length; at += 1) samples[at] = Math.random() * 2 - 1;
    const out = context.createMediaStreamDestination();
    const add = (buffer) => {
      const [source, gain] = [context.createBufferSource(), context.createGain()];
      Object.assign(source, { buffer, loop: true });
      source.connect(gain).connect(out);
      source.start();
      gain.gain.value = 0;
      return gain.gain;
    };
    const [voice, hum, music] = [add(speech), add(noise), add(noise)];
    const opened = performance.now();
    const turn = () => {
      if (performance.now() - opened < room.asleep) { for (const one of [voice, hum, music]) one.value = 0; return; }
      voice.value = room.speech;
      hum.value = room.hum;
      music.value = room.other + (room.played && !room.played.paused ? room.played.volume * room.coupling : 0);
    };
    turn();
    const [track] = out.stream.getAudioTracks();
    room.tracks.push(track);
    // Whether the made-up room itself keeps up: its clock against the real one, and what is in the air.
    const ear = context.createAnalyser();
    context.createMediaStreamSource(out.stream).connect(ear);
    room.sound = () => {
      const now = new Float32Array(ear.fftSize);
      ear.getFloatTimeDomainData(now);
      return { state: context.state, clock: context.currentTime, real: (performance.now() - asked) / 1_000, rate: context.sampleRate, speech: speech.duration, voice: voice.value, loudest: Math.max(...now) };
    };
    const every = setInterval(() => { turn(); if (track.readyState === "ended") { clearInterval(every); context.close(); } }, 20);
    return out.stream;
  };
})();
