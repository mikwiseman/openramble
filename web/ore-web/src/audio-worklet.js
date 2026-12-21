// OpenRamble ORE-Web — 16 kHz mono AudioWorklet capture + 400 ms pre-roll ring buffer.
// Safe to import in both browser AudioWorkletGlobalScope and Node unit tests.

export const ENGINE_SAMPLE_RATE = 16000;
export const PRE_ROLL_MS = 400;
export const PRE_ROLL_SAMPLES = (ENGINE_SAMPLE_RATE * PRE_ROLL_MS) / 1000; // 6400

/**
 * Fixed-capacity FIFO ring buffer holding the most recent `capacity` float32 samples
 * (default 400 ms at 16 kHz = 6,400 samples) so no opening syllable is clipped.
 */
export class PreRollRingBuffer {
  constructor(capacity = PRE_ROLL_SAMPLES) {
    if (!Number.isInteger(capacity) || capacity <= 0) {
      throw new RangeError('capacity must be a positive integer');
    }
    this.capacity = capacity;
    this._buf = new Float32Array(capacity);
    this._writePos = 0;
    this._filled = 0;
  }

  get length() {
    return this._filled;
  }

  push(samples) {
    if (!samples || samples.length === 0) return;
    if (samples.length >= this.capacity) {
      const tail = samples.subarray(samples.length - this.capacity);
      this._buf.set(tail, 0);
      this._writePos = 0;
      this._filled = this.capacity;
      return;
    }
    const firstChunk = Math.min(samples.length, this.capacity - this._writePos);
    this._buf.set(samples.subarray(0, firstChunk), this._writePos);
    const remaining = samples.length - firstChunk;
    if (remaining > 0) {
      this._buf.set(samples.subarray(firstChunk), 0);
    }
    this._writePos = (this._writePos + samples.length) % this.capacity;
    this._filled = Math.min(this.capacity, this._filled + samples.length);
  }

  snapshot() {
    const out = new Float32Array(this._filled);
    if (this._filled === 0) return out;
    if (this._filled < this.capacity) {
      out.set(this._buf.subarray(0, this._filled), 0);
      return out;
    }
    const tailLen = this.capacity - this._writePos;
    out.set(this._buf.subarray(this._writePos), 0);
    out.set(this._buf.subarray(0, this._writePos), tailLen);
    return out;
  }

  clear() {
    this._buf.fill(0);
    this._writePos = 0;
    this._filled = 0;
  }
}

/**
 * Linear resampler converting mono float32 frames from `fromRate` to `toRate`.
 */
export function downsampleLinear(input, fromRate, toRate = ENGINE_SAMPLE_RATE) {
  if (!input || input.length === 0) return new Float32Array(0);
  if (fromRate === toRate) return new Float32Array(input);
  const ratio = fromRate / toRate;
  const outLen = Math.max(1, Math.floor(input.length / ratio));
  const out = new Float32Array(outLen);
  for (let i = 0; i < outLen; i++) {
    const pos = i * ratio;
    const idx = Math.floor(pos);
    const frac = pos - idx;
    const s0 = input[Math.min(idx, input.length - 1)];
    const s1 = input[Math.min(idx + 1, input.length - 1)];
    out[i] = s0 + (s1 - s0) * frac;
  }
  return out;
}

/**
 * Root-mean-square amplitude in `[0, 1]` for live geometric level metering.
 */
export function computeRms(samples) {
  if (!samples || samples.length === 0) return 0;
  let sumSq = 0;
  for (let i = 0; i < samples.length; i++) {
    sumSq += samples[i] * samples[i];
  }
  return Math.sqrt(sumSq / samples.length);
}

if (typeof AudioWorkletProcessor !== 'undefined' && typeof registerProcessor === 'function') {
  class OreCaptureProcessor extends AudioWorkletProcessor {
    constructor() {
      super();
      this._preRoll = new PreRollRingBuffer(PRE_ROLL_SAMPLES);
      this._capturing = false;
      this._sourceRate = typeof sampleRate === 'number' ? sampleRate : 48000;
      this.port.onmessage = (event) => {
        const msg = event.data;
        if (!msg || typeof msg !== 'object') return;
        if (msg.type === 'start') {
          this._capturing = true;
          const pre = this._preRoll.snapshot();
          this.port.postMessage({ type: 'preroll', samples: pre }, [pre.buffer]);
        } else if (msg.type === 'stop') {
          this._capturing = false;
          this._preRoll.clear();
        }
      };
    }

    process(inputs) {
      const input = inputs[0];
      if (!input || input.length === 0 || input[0].length === 0) {
        return true;
      }
      const frames = input[0].length;
      const mono = new Float32Array(frames);
      const channels = input.length;
      for (let i = 0; i < frames; i++) {
        let sum = 0;
        for (let ch = 0; ch < channels; ch++) {
          sum += input[ch][i] || 0;
        }
        mono[i] = sum / channels;
      }

      const pcm16k = downsampleLinear(mono, this._sourceRate, ENGINE_SAMPLE_RATE);
      const rms = computeRms(pcm16k);

      if (this._capturing) {
        this.port.postMessage(
          { type: 'audio', samples: pcm16k, rms, preRollSamples: this._preRoll.length },
          [pcm16k.buffer]
        );
      } else {
        this._preRoll.push(pcm16k);
        this.port.postMessage({ type: 'level', rms, preRollSamples: this._preRoll.length });
      }
      return true;
    }
  }

  registerProcessor('ore-capture-processor', OreCaptureProcessor);
}
