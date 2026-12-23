"""On the rented machine: TheWhisper writes lessons for across.py.   hear.py MODEL DIR NAME LANG PEOPLE...

Reads DIR/<person>/pool.jsonl and DIR/sound/<person>/, writes DIR/<person>/by-NAME.jsonl by the rules of ../daily-teach. LANG is en, ru or "own": the language that each piece has in
pool.jsonl. Prints counts, never words.
"""
import json
import sys
from collections import Counter
from pathlib import Path

import rules


def main(model, d, name, lang, *people):
    import soundfile as sf
    import torch
    from transformers import WhisperForConditionalGeneration, WhisperProcessor
    ear, d = WhisperProcessor.from_pretrained(model, local_files_only=True), Path(d)
    m = WhisperForConditionalGeneration.from_pretrained(model, local_files_only=True, dtype=torch.float16, use_safetensors=True).cuda().eval()
    for who in people:
        rs, out, why = [json.loads(x) for x in (d / who / "pool.jsonl").read_text(encoding="utf-8").splitlines()], {}, Counter()
        for of in ("en", "ru"):
            some = sorted((r for r in rs if (r["lang"] if lang == "own" else lang) == of), key=lambda r: r["duration"])
            for k in range(0, len(some), 16):
                now = some[k:k + 16]
                x = ear([sf.read(d / "sound" / who / f"{r['id']}.flac", dtype="float32")[0] for r in now], sampling_rate=16000, return_tensors="pt", return_attention_mask=True)
                with torch.no_grad():
                    y = m.generate(x.input_features.cuda().half(), attention_mask=x.attention_mask.cuda(), language=of, task="transcribe", num_beams=1, do_sample=False, max_new_tokens=400)
                for r, t in zip(now, ear.batch_decode(y, skip_special_tokens=True)):
                    reason = rules.drop_reason(t.strip(), r["duration"])
                    why[of, reason or "taught"] += 1
                    if not reason:
                        out[r["id"]] = rules.to_alphabet(t.strip())
        (d / who / f"by-{name}.jsonl").write_text("".join(json.dumps({"id": r["id"], "text": out[r["id"]]}, ensure_ascii=False) + "\n" for r in rs if r["id"] in out), encoding="utf-8")
        print(who, dict(why), flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
