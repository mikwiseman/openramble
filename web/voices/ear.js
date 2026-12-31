// Gathers what the microphone gives into pieces of 2,048 samples, one channel,
// and hands them to microphone.js.
registerProcessor(
  "voices-ear",
  class extends AudioWorkletProcessor {
    piece = new Float32Array(2048);
    length = 0;

    process([input]) {
      if (!input.length) return true;
      for (let at = 0; at < input[0].length; at += 1) {
        let sample = 0;
        for (const channel of input) sample += channel[at];
        this.piece[this.length] = sample / input.length;
        this.length += 1;
        if (this.length === this.piece.length) {
          this.port.postMessage(this.piece, [this.piece.buffer]);
          this.piece = new Float32Array(2048);
          this.length = 0;
        }
      }
      return true;
    }
  },
);
