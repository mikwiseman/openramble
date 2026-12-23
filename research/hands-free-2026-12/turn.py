"""Asks Smart Turn v3.2 (pipecat-ai, BSD-2) at every pause: is the thought finished?

    python turn.py MODEL.onnx IN.jsonl OUT.jsonl [K/N]

IN is what `listen` wrote. OUT is the same with a "turn" from 0 to 1 at each
pause: 0.3 s into the silence, on the last 8 seconds, as the model was taught.
The sound features are Whisper's, written out here so that nothing but numpy
and onnxruntime is needed.
"""
import json
import sys
import wave

import numpy as np
import onnxruntime

RATE, SECONDS, FFT, HOP, MELS = 16_000, 8, 400, 160, 80


def mel_filters():
    """The Slaney scale and norm, as in librosa and Whisper."""
    def to_mel(f):
        return np.where(f < 1000, f * 3 / 200, 15 + np.log(np.maximum(f, 1e-9) / 1000) * 27 / np.log(6.4))

    def to_hz(m):
        return np.where(m < 15, m * 200 / 3, 1000 * np.exp((m - 15) * np.log(6.4) / 27))

    edges = to_hz(np.linspace(to_mel(np.array(0.0)), to_mel(np.array(8000.0)), MELS + 2))
    bins = np.linspace(0, RATE / 2, FFT // 2 + 1)
    up = (bins[None] - edges[:-2, None]) / (edges[1:-1] - edges[:-2])[:, None]
    down = (edges[2:, None] - bins[None]) / (edges[2:] - edges[1:-1])[:, None]
    bank = np.maximum(0, np.minimum(up, down))
    return (bank * (2 / (edges[2:] - edges[:-2]))[:, None]).astype(np.float32)


BANK = mel_filters()
WINDOW = np.hanning(FFT + 1)[:-1].astype(np.float32)


def features(sound):
    want = RATE * SECONDS
    sound = sound[-want:]
    sound = np.pad(sound, (want - len(sound), 0))
    sound = (sound - sound.mean()) / np.sqrt(sound.var() + 1e-7)
    padded = np.pad(sound, FFT // 2, mode="reflect").astype(np.float32)
    frames = np.lib.stride_tricks.sliding_window_view(padded, FFT)[::HOP][: want // HOP]
    power = np.abs(np.fft.rfft(frames * WINDOW, axis=1)) ** 2
    logs = np.log10(np.maximum(power @ BANK.T, 1e-10)).T
    logs = np.maximum(logs, logs.max() - 8)
    return ((logs + 4) / 4).astype(np.float32)[None]


def read(path):
    with wave.open(path) as f:
        assert f.getframerate() == RATE and f.getnchannels() == 1 and f.getsampwidth() == 2, path
        return np.frombuffer(f.readframes(f.getnframes()), np.int16).astype(np.float32) / 32768


def main():
    model, source, target = sys.argv[1:4]
    k, n = map(int, (sys.argv[4] if len(sys.argv) > 4 else "0/1").split("/"))
    options = onnxruntime.SessionOptions()
    options.intra_op_num_threads = 1
    options.inter_op_num_threads = 1
    session = onnxruntime.InferenceSession(model, options, providers=["CPUExecutionProvider"])
    name = session.get_inputs()[0].name
    with open(source) as lines, open(target, "w") as out:
        for number, line in enumerate(lines):
            if number % n != k:
                continue
            take = json.loads(line)
            sound = read(take["path"])
            for pause in take["pauses"]:
                at = min(int((pause["start"] + 0.3) * RATE), len(sound))
                pause["turn"] = round(float(np.ravel(session.run(None, {name: features(sound[:at])})[0])[0]), 4)
            out.write(json.dumps(take, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
