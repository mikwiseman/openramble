// A room for the tests: it stands in front of the page's own scripts and gives
// them a microphone that hears a speaker, the noise of a room, and what the page
// itself plays. `room` turns each of them; with `coupling` 0 the page plays into
// headphones.
(() => {
  const room = (window.room = { speech: 0, hum: 0.0006, coupling: 0.5, tracks: [], asleep: 0, clock: () => performance.now() / 1_000 });

  // Whatever a page of this browser sends to its loudspeakers arrives in this room.
  const loudspeakers = new Map(); // a context: what it plays, as a stream
  const connect = AudioNode.prototype.connect;
  AudioNode.prototype.connect = function (to, ...more) {
    if (to instanceof AudioDestinationNode) {
      if (!loudspeakers.has(this.context)) loudspeakers.set(this.context, this.context.createMediaStreamDestination());
      connect.call(this, loudspeakers.get(this.context));
      room.plugIn?.();
    }
    return connect.call(this, to, ...more);
  };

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
    const [voice, hum] = [add(speech), add(noise)];
    const page = context.createGain();
    connect.call(page, out);
    const plugged = new Set();
    room.plugIn = () => {
      for (const { stream } of loudspeakers.values()) {
        if (!plugged.has(stream) && context.state !== "closed") connect.call(context.createMediaStreamSource(stream), page);
        plugged.add(stream);
      }
    };
    room.plugIn();
    const opened = performance.now();
    const turn = () => {
      if (performance.now() - opened < room.asleep) { for (const one of [voice, hum, page.gain]) one.value = 0; return; }
      voice.value = room.speech;
      hum.value = room.hum;
      page.gain.value = room.coupling;
    };
    turn();
    const [track] = out.stream.getAudioTracks();
    room.tracks.push(track);
    room.clock = () => context.currentTime;
    const every = setInterval(() => { turn(); if (track.readyState === "ended") { clearInterval(every); context.close(); } }, 20);
    return out.stream;
  };
})();
