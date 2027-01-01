"""OpenRamble's own speech model in MLX, read from the app's model file. Text can be written with it, and a loss can be sent back through its blocks.

The arithmetic is that of engine/src (ore_mel.c, ore_encoder.c, ore_decoder.c), one clip at a time, so there is no padding and no mask. One thing differs: the
8-bit weights are unfolded to floats and meet float values, where the engine rounds the values to 8 bits as well. The mel numbers come from numpy in double
precision, as in the engine: nothing is taught before them.

A clip is computed with Voice Lock on if it comes with a "who": (the 256 numbers of the voice to listen to, for every 80 ms the 4 numbers of ore_speaker.h that
say how much it sounds like that voice). crowd.py makes both with the engine. Without a "who" the lock is off.
"""
import math
import sys
from pathlib import Path

import mlx.core as mx
import numpy as np

sys.path.append(str(Path(__file__).resolve().parents[2] / "daily-teach"))
from fold import table

F32, F16, Q8 = 0, 1, 8
MARK = "\u2581"         # opens a word


class File:
    """Tensors of the model file as float32, the slowest size first. The file stays on the disk; only what is asked for is read."""

    def __init__(self, path):
        self.places, self.says = table(path)
        self.bytes = np.memmap(path, np.uint8, "r")

    def __call__(self, name):
        sizes, kind, at = self.places[name]
        n = math.prod(sizes)
        if kind == Q8:
            groups = self.bytes[at:at + n // 32 * 34].reshape(-1, 34)
            x = groups[:, 2:].view(np.int8) * np.ascontiguousarray(groups[:, :2]).view("<f2").astype("f4")
        else:
            size, form = {F32: (4, "<f4"), F16: (2, "<f2")}[kind]
            x = np.frombuffer(self.bytes[at:at + n * size], form).astype("f4")
        return x.reshape(sizes[::-1])


def filters(says):
    """The mel filters (Slaney's scale and area) and the window."""
    rate, size, long, mels = (says["stt.frontend." + k] for k in ("sample_rate", "n_fft", "win_length", "num_mels"))
    step, edge = math.log(6.4) / 27, 1000 / (200 / 3)
    mel = lambda hz: hz / (200 / 3) if hz < 1000 else edge + math.log(hz / 1000) / step
    ends = np.linspace(mel(says["stt.frontend.f_min"]), mel(says["stt.frontend.f_max"]), mels + 2)
    hz = np.where(ends < edge, ends * 200 / 3, 1000 * np.exp(step * (ends - edge)))[:, None]
    f = np.arange(size // 2 + 1) * rate / size
    up, down = (f - hz[:-2]) / (hz[1:-1] - hz[:-2]), (hz[2:] - f) / (hz[2:] - hz[1:-1])
    window, side = np.zeros(size), (size - long) // 2
    window[side:side + long] = .5 - .5 * np.cos(2 * np.pi * np.arange(long) / (long - 1))
    return np.maximum(0, np.minimum(up, down)) * 2 / (hz[2:] - hz[:-2]), window


def times(x, w):
    """x through a weight of the file. The engine rounds x to 8 bits first; test_model.py puts that in here to show that nothing else differs."""
    return x @ w.T


def norm(x, w, name):
    return mx.fast.layer_norm(x, w[name + ".weight"], w[name + ".bias"], 1e-5)


def forward(x, w, name):
    h = times(norm(x, w, "norm_" + name), w[name + ".linear1.weight"])
    return times(h * mx.sigmoid(h), w[name + ".linear2.weight"])


def attend(x, w, heads, real=None):
    *clips, t, d = x.shape
    x = norm(x, w, "norm_attn")
    q, k, v = (times(x, w[f"attn.linear_{c}.weight"]).reshape(*clips, t, heads, -1).swapaxes(-3, -2) for c in "qkv")
    p = w["places"]         # what the attention knows of the distances cap-1 ... -(cap-1); this clip needs t-1 ... -(t-1)
    p = p[:, (p.shape[1] + 1) // 2 - t:][:, :2 * t - 1]
    near = (q + w["attn.pos_bias_v"][:, None]) @ p.swapaxes(1, 2)       # row i, column j: distance t-1-j, wanted is i-k for value k
    near = mx.pad(near, [*((0, 0) for _ in near.shape[1:]), (1, 0)]).reshape(*clips, heads, 2 * t, t)[..., 1:, :].reshape(*clips, heads, t, 2 * t - 1)[..., :t]
    score = ((q + w["attn.pos_bias_u"][:, None]) @ k.swapaxes(-2, -1) + near) * (d // heads) ** -.5
    if real is not None:
        score = mx.where(real[:, None, None], score, mx.array(-6e4, score.dtype))
    out = mx.softmax(score, axis=-1, precise=True) @ v
    return times(out.swapaxes(-3, -2).reshape(*clips, t, d), w["attn.linear_out.weight"])


def convolve(x, w, real=None):
    a, b = mx.split(times(norm(x, w, "norm_conv"), w["conv.pointwise1.weight"]), 2, axis=-1)
    taps = w["conv.depthwise.weight"]
    n, t = len(taps), x.shape[-2]
    x = a * mx.sigmoid(b)
    x = x if real is None else x * real[..., None]
    x = mx.pad(x, [*((0, 0) for _ in x.shape[2:]), (n // 2, n // 2), (0, 0)])
    x = sum(x[..., i:i + t, :] * taps[i] for i in range(n)) * w["bn.scale"] + w["bn.shift"]
    return times(x * mx.sigmoid(x), w["conv.pointwise2.weight"])


def lock(x, w, who):
    """Voice Lock's layer in front of a block: a scale and a shift that follow from the voice, and in the first 16 blocks others for each frame. apply_speaker_cond."""
    voice, curve = who
    h = voice @ w["lock.film.w1"].T + w["lock.film.b1"]         # half floats in the file, so nothing is rounded here
    scale, shift = mx.split((h * mx.sigmoid(h)) @ w["lock.film.w2"].T + w["lock.film.b2"], 2)
    scale = mx.tanh(scale)
    if "lock.fddt.w" in w:
        now = curve[mx.minimum(mx.arange(len(x)), len(curve) - 1)]
        more, move = mx.split(now @ w["lock.fddt.w"].T + w["lock.fddt.b"], 2, axis=-1)
        scale, shift = scale + mx.tanh(more), shift + move
    return x * (1 + scale) + shift


def block(x, w, heads, who=None, real=None):
    """One of the encoder's blocks: x and what comes out are [frames, 1024]. Several clips at once are [clips, frames, 1024], and real says which frames hold sound."""
    if who is not None:
        x = lock(x, w, [y.astype(x.dtype) for y in who])
    x = x + .5 * forward(x, w, "ff1")
    x = x + attend(x, w, heads, real)
    x = x + convolve(x, w, real)
    return norm(x + .5 * forward(x, w, "ff2"), w, "norm_out")


class Model:
    """dtype: of the encoder's blocks. What stands before and after them always runs in float32."""

    def __init__(self, path, dtype=mx.float32, longest=376):
        self.file, self.dtype, self.longest = File(path), dtype, longest
        says = self.file.says
        if says["stt.parakeet.encoder.length_masking"] != "kestrel" or says["stt.parakeet.encoder.xscaling"] or says["stt.parakeet.encoder.use_bias"]:
            raise SystemExit("not the kind of model this code computes")
        self.blocks, self.d, self.heads = (says["stt.parakeet.encoder." + k] for k in ("n_layers", "d_model", "n_heads"))
        self.blank, self.durations = says["tokenizer.ggml.blank_token_id"], says["stt.parakeet.tdt.durations"]
        self.pieces = says["tokenizer.ggml.tokens"]
        self.number = {p: i for i, p in reversed(list(enumerate(self.pieces)))}
        self.mels, self.window = filters(says)
        names = [n for n in self.file.places if n.startswith(("enc.pre_encode.", "pred.", "joint."))]
        self.w = {n: mx.array(self.file(n)) for n in names}
        for i in (0, 2, 3, 5, 6):       # (out, in, time, frequency) in the file, (out, time, frequency, in) here
            self.w[f"enc.pre_encode.conv.{i}.weight"] = self.w[f"enc.pre_encode.conv.{i}.weight"].transpose(0, 2, 3, 1)

    # ---- the encoder ----

    def mel(self, pcm):
        """[frames, 128]. pcm: 16,000 values a second, -1 to 1."""
        size, hop = len(self.window), self.file.says["stt.frontend.hop_length"]
        pcm = np.asarray(pcm, "f8")
        x = np.append(pcm[0], pcm[1:] - self.file.says["stt.frontend.pre_emphasis"] * pcm[:-1])
        x = np.lib.stride_tricks.sliding_window_view(np.pad(x, size // 2), size)[::hop] * self.window
        x = np.log((np.abs(np.fft.rfft(x)) ** 2).astype("f4") @ self.mels.T + 2 ** -24).astype("f4").astype("f8")
        real = x[:len(pcm) // hop]      # the last frame is padding
        x = (x - real.mean(0)) / (real.std(0, ddof=1) + 1e-5)
        x[len(real):] = 0
        return x.astype("f4")

    def front(self, pcm):
        """What enters the first block, [frames, 1024], in float32."""
        return self.enter(self.mel(pcm), len(pcm) // self.file.says["stt.frontend.hop_length"])

    def enter(self, mel, real):
        """The same from the mel numbers, of which `real` frames hold sound: three steps that halve the time, then the way to 1,024 values."""
        w = lambda i, x, **k: mx.conv2d(x, self.w[f"enc.pre_encode.conv.{i}.weight"], **k) + self.w[f"enc.pre_encode.conv.{i}.bias"]
        cut = lambda x, n: mx.where(mx.arange(x.shape[1])[None, :, None, None] < n, x, 0)       # frames past the sound are zero at these places
        n1 = (real - 1) // 2 + 1
        n2 = (n1 - 1) // 2 + 1
        n3 = (n2 - 1) // 2 + 1
        if not 0 < n3 <= self.longest:
            raise SystemExit("a clip must have sound, and at most 30 seconds of it")
        step = dict(stride=2, padding=1)
        x = cut(mx.maximum(w(0, mx.array(mel)[None, :, :, None], **step), 0), n1)
        x = mx.maximum(w(3, cut(w(2, x, groups=x.shape[-1], **step), n2)), 0)
        x = mx.maximum(w(6, cut(w(5, x, groups=x.shape[-1], **step), n3)), 0)
        x = x[0, :n3].swapaxes(1, 2)
        return times(x.reshape(len(x), -1), self.w["enc.pre_encode.out.weight"]) + self.w["enc.pre_encode.out.bias"]

    def block(self, i):
        """The weights of block i, ready for block()."""
        here, there = f"enc.blocks.{i}.", f"enc.layers.{i}.spk_"
        w = {n[len(here):]: self.file(n) for n in self.file.places if n.startswith(here)}
        w |= {"lock." + n[len(there):]: self.file(n) for n in self.file.places if n.startswith(there)}
        w["bn.scale"] = w["conv.bn.weight"] / np.sqrt(w.pop("conv.bn.running_var") + 1e-5)
        w["bn.shift"] = w.pop("conv.bn.bias") - w.pop("conv.bn.running_mean") * w["bn.scale"]
        w = {n: x[:, 0].T if "depthwise" in n else x[..., 0] if "pointwise" in n else x for n, x in w.items() if n != "conv.bn.weight"}
        far = np.arange(self.longest - 1, -self.longest, -1)[:, None] * np.exp(-math.log(10000) / self.d * np.arange(0, self.d, 2))
        far = mx.array(np.stack([np.sin(far), np.cos(far)], -1).reshape(len(far), self.d).astype("f4"))
        places = times(far, mx.array(w.pop("attn.linear_pos.weight"))).reshape(len(far), self.heads, -1).swapaxes(0, 1)
        w = {n: mx.array(x).astype(self.dtype) for n, x in (*w.items(), ("places", places))}
        mx.eval(w)
        return w

    def through(self, xs, blocks, whos=None):
        """Several clips through some blocks, without gradient. The weights of one block at a time are in memory."""
        for i in blocks:
            w = self.block(i)
            for k, x in enumerate(xs):
                xs[k] = block(x.astype(self.dtype), w, self.heads, whos and whos[k])
                mx.eval(xs[k])
        return xs

    # ---- the text ----

    def ids(self, text):
        """The pieces of a text as the model writes them, or None if it holds something the model cannot write. As encode_term in ore_decoder.c."""
        now = [MARK, *" ".join(text.replace("\u2026", "...").split()).replace(" ", MARK)]
        if len(now) == 1:
            return []
        while True:
            pairs = [(self.number.get(a + b, len(self.pieces)), i) for i, (a, b) in enumerate(zip(now, now[1:]))]
            best, i = min(pairs, default=(len(self.pieces), 0))
            if best == len(self.pieces):
                break
            now[i:i + 2] = [now[i] + now[i + 1]]
        out = [self.number.get(p) for p in now]
        return None if None in out else out

    def text(self, ids):
        return "".join(self.pieces[i] for i in ids if not self.pieces[i].startswith("<|")).replace(MARK, " ").strip()

    def lstm(self, x, state):
        """One step of the network that knows the words so far. x: [640]."""
        out = []
        for i, (h, c) in enumerate(state):
            g = times(x, self.w[f"pred.lstm.{i}.Wx"]) + times(h, self.w[f"pred.lstm.{i}.Wh"]) + self.w[f"pred.lstm.{i}.bias"]
            take, keep, new, show = mx.split(g, 4)
            c = mx.sigmoid(keep) * c + mx.sigmoid(take) * mx.tanh(new)
            x = h = mx.sigmoid(show) * mx.tanh(c)
            out.append((h, c))
        return x, out

    def start(self):
        zero = mx.zeros(self.file.says["stt.parakeet.predictor.hidden"])
        return self.lstm(zero, [(zero, zero)] * self.file.says["stt.parakeet.predictor.n_layers"])

    def past(self, ids):
        """[len(ids) + 1, 640]: the words' side of the joint network, before the first piece and after each."""
        x, state = self.start()
        out = [x]
        for i in ids:
            x, state = self.lstm(self.w["pred.embed.weight"][i], state)
            out.append(x)
            mx.eval(x, state)
        return times(mx.stack(out), self.w["joint.pred.weight"]) + self.w["joint.pred.bias"]

    def heard(self, enc):
        """[frames, 640]: the sound's side of the joint network."""
        return enc.astype(mx.float32) @ self.w["joint.enc.weight"].T + self.w["joint.enc.bias"]

    def joint(self, heard, past, cells=None):
        """The scores of 8,193 pieces (the last one is blank) and of the 5 durations. cells: which frames and pieces these are; nothing here asks for it."""
        y = times(mx.maximum(heard + past, 0), self.w["joint.out.weight"]) + self.w["joint.out.bias"]
        return y[..., :self.blank + 1], y[..., self.blank + 1:]

    def write(self, enc):
        """The ids of the likeliest piece at every step, as decode_greedy in ore_decoder.c without taught words."""
        side = lambda x: times(x, self.w["joint.pred.weight"]) + self.w["joint.pred.bias"]
        heard, out, t, still = self.heard(enc), [], 0, 0
        x, state = self.start()
        past, left = side(x), 10 * len(heard)
        while t < len(heard) and left:
            piece, far = (int(mx.argmax(y)) for y in self.joint(heard[t], past))
            left, far = left - 1, self.durations[far]
            if piece != self.blank:
                out.append(piece)
                x, state = self.lstm(self.w["pred.embed.weight"][piece], state)
                past = side(x)
                mx.eval(past, state)
            still += 1
            if far or piece == self.blank or still >= 10:
                t, still = t + (far or 1), 0
        return out


def sound(path):
    """A WAV file of 16,000 values a second, 16 bits, one channel."""
    import wave
    with wave.open(str(path)) as w:
        if (w.getframerate(), w.getsampwidth(), w.getnchannels()) != (16000, 2, 1):
            raise SystemExit("a WAV file must have 16,000 values a second, 16 bits and one channel")
        return np.frombuffer(w.readframes(w.getnframes()), "<i2").astype("f4") / 32768
