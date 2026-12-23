"""On the rented machine: another teacher's texts, for the lessons of "all-20" and for the held-back speech.   stage.py MODEL DIR...

MODEL is a folder with the plain weights of thewhisper-large-v3-turbo. Writes DIR/<person>/stage.jsonl, by the rules of ../daily-teach, and
DIR/out/<person>-stage.jsonl. Prints counts, never words.
"""
import json
import sys
from collections import Counter
from pathlib import Path

import rules


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def put(p, rs):
    Path(p).write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rs), encoding="utf-8")


def main(model, *folders):
    import soundfile as sf
    import torch
    from transformers import WhisperForConditionalGeneration, WhisperProcessor
    ear = WhisperProcessor.from_pretrained(model, local_files_only=True)
    m = WhisperForConditionalGeneration.from_pretrained(model, local_files_only=True, dtype=torch.float16, use_safetensors=True).cuda().eval()

    def write(d, rs, lang):
        out = {}
        rs = sorted(rs, key=lambda r: r["duration"])
        for k in range(0, len(rs), 16):
            xs = [sf.read(d / r["audio"], dtype="float32")[0] for r in rs[k:k + 16]]
            x = ear(xs, sampling_rate=16000, return_tensors="pt", return_attention_mask=True)
            with torch.no_grad():
                y = m.generate(x.input_features.cuda().half(), attention_mask=x.attention_mask.cuda(), language=lang, task="transcribe", num_beams=1, do_sample=False, max_new_tokens=400)
            out.update({r["id"]: t.strip() for r, t in zip(rs[k:k + 16], ear.batch_decode(y, skip_special_tokens=True))})
        return out

    for d in map(Path, folders):
        for p in sorted(p.parent for p in d.glob("*/learn.jsonl")):
            lang, some, s = "en" if p.name.startswith("E") else "ru", [], 0
            for r in reversed(rows(p / "learn.jsonl")):
                if s >= 21 * 60:
                    break
                s += r["duration"]
                some.append(r)
            said, why, test = write(p, some, lang), Counter(), rows(p / "test.jsonl")
            for r in some:
                r["text"], reason = rules.to_alphabet(said[r["id"]]), rules.drop_reason(said[r["id"]], r["duration"])
                why[reason or "taught"] += 1
                if reason:
                    r["text"] = ""
            put(p / "stage.jsonl", [r for r in some if r["text"]])
            held = write(p, test, lang)
            put(d / "out" / f"{p.name}-stage.jsonl", [{"id": r["id"], "text": held[r["id"]]} for r in test])
            print(p.name, dict(why), len(test), "held-back pieces", flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
