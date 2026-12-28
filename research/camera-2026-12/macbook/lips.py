"""FLARE, the lip reader of Speechless: its own best sentences, and how well a word fits the mouth."""
import re
from pathlib import Path

import numpy as np

import words


def spoken(word):
    """A written word as the lip reader knows it."""
    out = []
    for q in re.findall(r"[a-z']+|\d+", word.lower().replace("’", "'")):
        if q.isdigit(): out += words.num(q)
        elif (q := q.strip("'")) and q not in words.DROP: out.append(q)
    return out


class Lips:
    def __init__(self, home):
        import flare, torch
        from fast_beam import _attend, _kv
        from flare.small_decoder import SmallDecoder, load_symbols
        from safetensors.torch import load_file
        from sentencepiece import SentencePieceProcessor
        torch.set_grad_enabled(False)
        home = Path(home)
        self.torch, self.keys, self.attend = torch, _kv, _attend
        self.eyes = flare.load(str(home / "flare"), device="cpu")
        saved = load_file(home / "flare/decoder.safetensors")
        self.writer = SmallDecoder(vocab=saved["embed_tokens.weight"].shape[0])
        self.writer.load_state_dict(saved)
        self.writer.float().eval()
        self.number = {w: i for i, w in enumerate(load_symbols(str(home / "speechless/Engine/flare/dict.wrd.txt")))}
        self.piece = {i: w for w, i in self.number.items()}
        self.cutter, self.cut = SentencePieceProcessor(model_file=str(home / "flare/spm.model")), {}

    def look(self, lip, face):
        """Takes in one film. Ask word() and sentences() afterwards."""
        seen = self.eyes.encode(lip, face)[0].float()[None]
        self.length = seen.shape[1]
        self.cross = [self.keys(l.encoder_attn, seen) for l in self.writer.layers]
        self.asked = {}
        self.node = {(): self.step((), 2, None)}

    def step(self, before, piece, memory):
        t, d = self.torch, self.writer
        F = t.nn.functional
        x, new = d.embed_tokens(t.tensor([[piece]])) + d.positions[len(before) + 2], []
        for i, l in enumerate(d.layers):
            n = l.self_attn_layer_norm(x)
            kv = self.keys(l.self_attn, n)
            if memory is not None: kv = tuple(t.cat((a, b), 2) for a, b in zip(memory[i], kv))
            new.append(kv)
            x = x + self.attend(l.self_attn, n, kv)
            x = x + self.attend(l.encoder_attn, l.encoder_attn_layer_norm(x), self.cross[i])
            x = x + l.fc2(F.relu(l.fc1(l.final_layer_norm(x))))
        return new, F.log_softmax(F.linear(d.layer_norm(x)[0, 0], d.embed_tokens.weight).float(), -1).numpy()

    def word(self, before, word):
        """Log chance of this word after those, and the longer row."""
        if word not in self.cut: self.cut[word] = [self.number.get(p, 3) for p in self.cutter.encode(word, out_type=str)]
        if (before, word) not in self.asked:
            total, row = 0.0, before
            for i in self.cut[word]:
                memory, chance = self.node[row]
                total += max(float(chance[i]), -12.0) if i != 3 else -12.0
                row = row + (i,)
                if row not in self.node: self.node[row] = self.step(row, i, memory)
            self.asked[before, word] = max(total, -20.0), row
        return self.asked[before, word]

    def end(self, before): return max(float(self.node[before][1][2]), -12.0)

    def sentences(self, beam=10):
        P, done = [((), 0.0)], []
        for n in range(1, min(110, self.length // 3 + 8) + 1):
            more = []
            for row, s in P:
                if row not in self.node: self.node[row] = self.step(row, row[-1], self.node[row[:-1]][0])
                chance = self.node[row][1].copy()
                chance[[0, 1, 3]] = -99
                more += [(s + float(chance[i]), row, int(i)) for i in np.argpartition(-chance, 2 * beam)[: 2 * beam]]
            more.sort(key=lambda z: -z[0])
            P = []
            for s, row, i in more[: 2 * beam]:
                if i == 2: done.append((s / n, row))
                else: P.append((row + (i,), s))
                if len(P) == beam: break
            if len(done) >= beam or not P: break
        done.sort(key=lambda z: -z[0])
        return ["".join(self.piece[i] for i in row).replace("\u2581", " ").strip() for _, row in done[:beam]]
