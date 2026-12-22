// The microphone of the page: sound is gathered in this tab's memory until the
// person stops, and handed over as one channel.

/**
 * Opens the microphone. The sound comes as the room is: the browser's own
 * noise removal eats quiet words, and the engine was taught on noise.
 */
export async function listen() {
  if (!navigator.mediaDevices?.getUserMedia) throw Object.assign(new Error("no microphone"), { name: "NotFoundError" });
  const context = new AudioContext({ latencyHint: "interactive" });
  let stream;
  try {
    [stream] = await Promise.all([
      navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
      }),
      context.audioWorklet.addModule(new URL("./ear.js", import.meta.url)),
    ]);
    // Firefox never starts it on a computer without a sound device.
    await Promise.race([context.resume(), new Promise((_, gone) => setTimeout(gone, 10_000, new Error("no sound device")))]);
  } catch (error) {
    stream?.getTracks().forEach((track) => track.stop());
    context.close();
    throw error;
  }
  const parts = [];
  let length = 0;
  let level = 0;
  const ear = new AudioWorkletNode(context, "ramble-ear", { numberOfOutputs: 0 });
  ear.port.onmessage = ({ data }) => {
    parts.push(data);
    length += data.length;
    let power = 0;
    for (const sample of data) power += sample * sample;
    // -50 dBFS is a quiet room, -15 a voice close to the microphone: the
    // desktop app's scale. It rises at once and falls within a tenth of a second.
    const now = (10 * Math.log10(power / data.length + 1e-12) + 50) / 35;
    const fall = Math.exp(-data.length / context.sampleRate / 0.08);
    level = Math.max(Math.min(1, Math.max(0, now)), level * fall);
  };
  context.createMediaStreamSource(stream).connect(ear);
  const [track] = stream.getAudioTracks();

  return {
    level: () => level,
    /** Calls `then` if the microphone goes away by itself. */
    lost: (then) => track.addEventListener("ended", then),
    /** Closes the microphone and gives everything it heard. */
    async stop() {
      // The last few milliseconds are still on their way from the other thread.
      await new Promise((go) => setTimeout(go, 60));
      track.stop();
      const rate = context.sampleRate;
      await context.close().catch(() => {});
      const sound = new Float32Array(length);
      let at = 0;
      for (const part of parts) {
        sound.set(part, at);
        at += part.length;
      }
      return { sound, rate };
    },
  };
}

/** The sound of a file, as one channel at the engine's own rate: an hour is 230 MB. */
export async function read(file) {
  const context = new OfflineAudioContext(1, 1, 16_000);
  const decoded = await context.decodeAudioData(await file.arrayBuffer());
  const sound = new Float32Array(decoded.length);
  for (let channel = 0; channel < decoded.numberOfChannels; channel += 1) {
    const samples = decoded.getChannelData(channel);
    for (let at = 0; at < sound.length; at += 1) sound[at] += samples[at] / decoded.numberOfChannels;
  }
  return { sound, rate: decoded.sampleRate };
}
