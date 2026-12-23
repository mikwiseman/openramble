"""On the rented machine: four texts of every piece, as spoken and clean, each without and with the word list.   ask.py DIR WEIGHTS URL

The first line of texts.jsonl names the version of the teacher. Prints counts only.
"""
import base64
import hashlib
import json
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# The wordings are the ones the model's card recommends.
ASK = "Audio transcription. Language: as spoken. Wording: {}. Formatting: punctuation and capitalization. Output: transcript only."
SPOKEN = ASK.format("verbatim, including fillers and repetitions")
CLEAN = ASK.format("omit fillers and accidental repetitions; keep the remaining spoken wording unchanged")


def questions(names):
    listed = f" Context terms: {', '.join(names)}." if names else ""
    q = {"spoken": SPOKEN, "clean": CLEAN}
    return {**q, **({k + "_named": v + listed for k, v in q.items()} if listed else {})}


def ask(url, sound, question, seconds):
    """(text, did it stop by itself)"""
    body = {"model": "teacher", "temperature": 0, "seed": 0, "max_tokens": 64 + int(seconds * 25), "chat_template_kwargs": {"enable_thinking": False},
            "skip_special_tokens": False, "spaces_between_special_tokens": False,
            "messages": [{"role": "user", "content": [{"type": "text", "text": question},
                                                      {"type": "audio_url", "audio_url": {"url": "data:audio/wav;base64," + sound}}]}]}
    r = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=300) as a:
        c = json.load(a)["choices"][0]
    return (c["message"]["content"] or "").strip(), c.get("finish_reason") == "stop"


def piece(url, d, p, qs):
    sound = base64.b64encode((d / "wav" / f"{p['id']}.wav").read_bytes()).decode()
    out = {"id": p["id"]}
    try:
        for k, q in qs.items():
            out[k], ended = ask(url, sound, q, p["seconds"])
            if not ended:
                out[k] = ""
                out["cut"] = out.get("cut", False) or k == "spoken"
    except Exception as e:
        return {"id": p["id"], "failed": type(e).__name__}
    return out


def main(d, weights, url):
    d = Path(d)
    pieces = [json.loads(x) for x in (d / "pieces.jsonl").read_text().splitlines()]
    qs = questions(json.loads((d / "names.json").read_text(encoding="utf-8")))
    version = hashlib.sha256(b"".join(f.read_bytes() for f in sorted(Path(weights).glob("*.json")))).hexdigest()[:12]
    with ThreadPoolExecutor(16) as pool:
        got = list(pool.map(lambda p: piece(url, d, p, qs), pieces))
    good = [g for g in got if "failed" not in g]
    (d / "texts.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in [{"version": version}, *good]), encoding="utf-8")
    print(f"{len(good)} of {len(pieces)} pieces have texts")
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:4]))
