#!/usr/bin/env python3
"""The Mac's telling apart of voices, step by step, on any computer.

    voices.py MODELS MEETING.wav OUT.turns

CoreMLSpeakerDiarizer.swift runs two networks through Core ML. The same two are public
as ONNX files, and this follows the Swift line by line up to the turns, which
SpeakerClustering.swift then groups. MODELS holds
  segmentation.onnx  onnx-community/pyannote-segmentation-3.0, onnx/model.onnx (MIT)
  voice.onnx         Wespeaker/wespeaker-voxceleb-resnet34-LM (CC BY 4.0)
Needs numpy, onnx, onnxruntime and kaldi-native-fbank.

A turn is 258 little-endian floats: start, end, and 256 numbers of the voice.
"""
import os
import sys
import wave

import kaldi_native_fbank as kaldi
import numpy as np
import onnx
import onnxruntime
from onnx.utils import extract_model

WINDOW, HOP, FRAMES, LEAST = 160_000, 80_000, 589, 18
# The classes of the segmentation, and who of three speaks in each.
WHO = {1: (0,), 2: (1,), 3: (2,), 4: (0, 1), 5: (0, 2), 6: (1, 2)}


def session(path):
    options = onnxruntime.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    return onnxruntime.InferenceSession(path, options)


def loudness_of_bands(sound):
    options = kaldi.FbankOptions()
    options.frame_opts.dither = 0
    options.frame_opts.window_type = "hamming"
    options.mel_opts.num_bins = 80
    options.energy_floor = 0
    bank = kaldi.OnlineFbank(options)
    bank.accept_waveform(16_000, (sound * 32_768).tolist())
    bank.input_finished()
    bands = np.stack([bank.get_frame(i) for i in range(bank.num_frames_ready)])
    return (bands - bands.mean(0)).astype(np.float32)


def main(models, path, out):
    with wave.open(path) as file:
        assert (file.getframerate(), file.getnchannels(), file.getsampwidth()) == (16_000, 1, 2)
        sound = np.frombuffer(file.readframes(file.getnframes()), np.int16).astype(np.float32) / 32_768
    # The network for voices up to its pooling, which gets a mask here: only the
    # moments in which this person speaks alone count.
    whole = f"{models}/voice.onnx"
    frames = f"{models}/voice-frames.onnx"
    if not os.path.exists(frames):
        extract_model(whole, frames, ["feats"], ["343"])
    weights = {w.name: onnx.numpy_helper.to_array(w) for w in onnx.load(whole).graph.initializer}
    matrix, bias = weights["model.seg_1.weight"], weights["model.seg_1.bias"]
    segmentation, voice = session(f"{models}/segmentation.onnx"), session(frames)

    turns = []
    start, total = 0, len(sound)
    while start < total:
        length = min(WINDOW, total - start)
        real = min(FRAMES, int(np.ceil(length / WINDOW * FRAMES)))
        window = np.zeros(WINDOW, np.float32)
        window[:length] = sound[start:start + length]
        classes = segmentation.run(None, {"input_values": window[None, None]})[0][0][:real].argmax(1)
        speaks, alone = np.zeros((3, FRAMES), bool), np.zeros((3, FRAMES), bool)
        for number, people in WHO.items():
            for person in people:
                speaks[person, :real] |= classes == number
                if len(people) == 1:
                    alone[person, :real] |= classes == number
        present = [person for person in range(3) if speaks[person].sum() >= LEAST]
        if present:
            # The last window hears the last ten seconds instead of silence.
            place = min(start, max(0, total - WINDOW))
            heard = np.zeros(WINDOW, np.float32)
            part = sound[place:place + WINDOW]
            heard[:len(part)] = part
            deep = voice.run(None, {"feats": loudness_of_bands(heard)[None]})[0][0]
            deep = deep.reshape(-1, deep.shape[-1])
            at = np.floor(np.arange(FRAMES) + 0.5 - (start - place) / (WINDOW / FRAMES)).astype(int)
            for person in present:
                source = alone[person] if alone[person].sum() >= LEAST else speaks[person]
                mask = np.where((at >= 0) & (at < real), source[np.clip(at, 0, FRAMES - 1)], False).astype(float)
                mask = mask[(np.arange(deep.shape[1]) * FRAMES / deep.shape[1]).astype(int)]
                much = mask.sum() + 1e-8
                mean = (deep * mask).sum(1) / much
                spread = (((deep - mean[:, None]) ** 2 * mask).sum(1) / (much - (mask**2).sum() / much + 1e-8) + 1e-7) ** 0.5
                numbers = np.concatenate([mean, spread]) @ matrix.T + bias
                numbers /= np.linalg.norm(numbers)
                edges = np.diff(np.concatenate([[0], speaks[person, :real].astype(int), [0]]))
                for first, last in zip(np.where(edges == 1)[0], np.where(edges == -1)[0]):
                    if last - first >= 10:
                        begin = start / 16_000 + first * 10 / FRAMES
                        end = min(total / 16_000, start / 16_000 + last * 10 / FRAMES)
                        turns.append(np.concatenate([[begin, end], numbers]).astype("<f4"))
        if start + WINDOW >= total:
            break
        start += HOP
    turns.sort(key=lambda turn: turn[0])
    np.concatenate(turns).tofile(out)
    print(path, len(turns), "turns")


if __name__ == "__main__":
    main(*sys.argv[1:])
