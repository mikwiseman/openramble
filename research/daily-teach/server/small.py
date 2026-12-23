"""On the rented machine: the small teachers write the texts, one teacher after the other.   small.py DIR

DIR/small.json says who writes which language, where the weights lie, and the language of every piece ("" if nobody knows it yet). A piece of
unknown language goes to the Russian teacher, which also writes English; if that text has Latin letters alone, the English teacher writes the
piece again. The first line of texts.jsonl names the versions. Prints counts, or the kind and the place of a fault. Never words.
"""
import glob
import hashlib
import json
import os
import sys
import traceback
import wave
from array import array
from pathlib import Path

import rules

SECONDS = 600       # of sound in one go; the card has room for twice that


def folder(place):
    """The newest folder of this name that holds a model. A star may stand for the version."""
    return max((f for f in glob.glob(place) if os.path.exists(os.path.join(f, "config.json"))), key=os.path.getmtime, default=None)


def batches(pieces):
    """Pieces of about the same length together, short ones first."""
    out = [[]]
    for p in sorted(pieces, key=lambda p: p["seconds"]):
        if (len(out[-1]) + 1) * p["seconds"] > SECONDS and out[-1]:
            out.append([])
        out[-1].append(p)
    return [b for b in out if b]


def waves(sounds):
    import numpy
    return [numpy.frombuffer(x, "<i2").astype("float32") / 32768 for x in sounds]


class GigaAM:
    """Two texts come out of one pass; the lesson takes the written one, with marks. It has the same words as the other. It leaves out um and uh."""

    def __init__(self, place, device="cuda"):
        import torch
        from safetensors.torch import load_file
        from transformers import AutoConfig
        from transformers.dynamic_module_utils import get_class_from_dynamic_module
        # transformers 5 would build it without memory, where its sound filters cannot be made: so it is built here and filled by hand
        config = AutoConfig.from_pretrained(place, trust_remote_code=True)
        model = get_class_from_dynamic_module(config.auto_map["AutoModel"], place)(config)
        model.load_state_dict(load_file(os.path.join(place, "model.safetensors")))
        self.torch, self.device, self.model = torch, device, model.to(device).eval().model

    def hear(self, sounds, lang):
        torch, xs = self.torch, waves(sounds)
        long, x = torch.tensor([len(w) for w in xs]), torch.zeros(len(xs), max(map(len, xs)))
        for i, w in enumerate(xs):
            x[i, :len(w)] = torch.from_numpy(w)
        with torch.inference_mode():
            long = long.to(self.device)
            got = self.model._decode(*self.model.forward(x.to(self.device), long, language=None), long, False)["e2e"]
        return [{"spoken": got[i][0].strip()} for i in range(len(xs))]


class Cohere:
    """Asked twice: once for every word as spoken, once without um, uh and repetitions."""

    def __init__(self, place, device="cuda"):
        import torch
        from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor
        self.torch, self.ask = torch, AutoProcessor.from_pretrained(place)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(place, dtype=torch.bfloat16).to(device).eval()

    def hear(self, sounds, lang):
        out = [{} for _ in sounds]
        for key, mode in (("spoken", "verbatim"), ("clean", "clean")):
            q = self.ask.apply_transcription_request(waves(sounds), language=lang, transcript_mode=mode)
            parts = q.get("audio_chunk_index")
            q = {k: v.to(self.model.device, self.model.dtype if v.is_floating_point() else None) for k, v in q.items() if self.torch.is_tensor(v)}
            with self.torch.inference_mode():
                texts = self.ask.decode(self.model.generate(**q), skip_special_tokens=True, audio_chunk_index=parts)
            for o, t in zip(out, texts):
                o[key] = t.strip()
        return out


def load(name, place):
    found = folder(place)
    if not found:
        sys.exit(12)
    return {"gigaam": GigaAM, "cohere": Cohere}[rules.stem(name)](found)


def version(name, place):
    return hashlib.sha256(name.encode() + b"".join(f.read_bytes() for f in sorted(Path(folder(place) or place).glob("*.json")))).hexdigest()[:12]


def sound(d, p):
    with wave.open(str(d / "wav" / f"{p['id']}.wav")) as w:
        return array("h", w.readframes(w.getnframes()))


def write(d, load):
    s = json.loads((d / "small.json").read_text())
    pieces = [json.loads(x) for x in (d / "pieces.jsonl").read_text().splitlines()]
    who, models, texts = s["teachers"], {}, {}

    def ask(lang, some, known=True):
        name = who.get(lang)
        if some and name not in models:
            models[name] = load(name, s["weights"][name])
        for b in batches(some):
            for p, t in zip(b, models[name].hear([sound(d, p) for p in b], lang if known else "")):
                texts[p["id"]] = {"id": p["id"], "by": name, **t}

    of = {lang: [p for p in pieces if s["lang"][p["id"]] == lang] for lang in ("ru", "en", "")}
    ask("ru", of["ru"])
    ask("ru", of[""], known=False)
    ask("en", of["en"] + [p for p in of[""] if who.get("en", who["ru"]) != who["ru"] and rules.side(texts[p["id"]]["spoken"]) == "en"])
    head = {"version": {name: version(name, s["weights"][name]) for name in models}}
    (d / "texts.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in (head, *texts.values())), encoding="utf-8")
    print(f"{len(texts)} of {len(pieces)} pieces have texts")
    return 0 if texts else 16


def main(d, load=load):
    try:
        return write(Path(d), load)
    except Exception as e:      # the text of an error could hold a word, so only its kind and place are shown
        at = traceback.extract_tb(e.__traceback__)[-1]
        print(f"a fault: {type(e).__name__} in {Path(at.filename).name}, line {at.lineno}")
        return 16


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
