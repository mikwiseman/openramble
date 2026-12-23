"""On the rented machine: teaches the base model one person's lessons three times.   learn.py DIR SCRIPTS

DIR/learn.jsonl {"id", "audio", "duration", "text"} and DIR/wav. SCRIPTS: the folder of the training code, only read.
DIR/out/s1.f16 s2.f16 s3.f16: the three trainings, 65,536 numbers each (see fold.py). DIR/out/known.jsonl: what the model writes with their average for the
public clips of SCRIPTS/harm.jsonl, so that the Mac can compare its engine with this code. Prints counts, or the kind and the place of a fault. Never words.
"""
import json
import sys
import traceback
from collections import Counter
from pathlib import Path

RATE, PASSES, SEEDS = .001, 3, (1, 2, 3)        # the gentle setting the training code's own tests of 22 December 2026 ended with


def rows(path):
    return [json.loads(x) for x in Path(path).read_text(encoding="utf-8").splitlines()]


def pairs(d, form):
    """The lessons in the form of our training lists. A text that cannot be right for its sound teaches nothing."""
    out, why = [], Counter()
    for r in rows(d / "learn.jsonl"):
        text, reason = form(r["text"], r["duration"])
        why[reason] += 1
        if text:
            out.append(({"id": r["id"], "audio_path": str(d / r["audio"]), "offset": 0.0, "duration": r["duration"]}, text))
    return out, why


def plain(p):
    """scale 0, shift 0, scale 1, ... as bytes"""
    return b"".join(p[f"{i}|in|{x}"].numpy().astype("<f2").tobytes() for i in range(len(p) // 2) for x in ("scale", "shift"))


def main(d, scripts):
    sys.path.append(str(scripts))
    import run_people
    import voice_addon
    from addon import AddOn
    run_people.OUT = d          # it looks there for a file that says stop
    lessons, why = pairs(d, voice_addon.list_form)
    bench, states = run_people.Bench(), []
    for seed in SEEDS:
        for _, add in bench.teach("code", lessons, RATE, PASSES, seed=seed):
            states.append(add.state()["p"])
            (d / f"out/s{seed}.f16").write_bytes(plain(states[-1]))
    add = AddOn(bench.model.encoder, "code").load({"kind": "code", "p": {k: sum(s[k].float() for s in states) / len(states) for k in states[0]}}).attach()
    said = bench.write(rows(Path(scripts) / "harm.jsonl"))
    add.detach_from_model()
    if bench.fingerprint() != bench.first:
        raise RuntimeError
    (d / "out/known.jsonl").write_text("".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in said.items()), encoding="utf-8")
    print(f"taught {len(lessons)} pieces of {sum(why.values())}, {sum(r['duration'] for r, _ in lessons) / 60:.1f} min")


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), sys.argv[2])
    except BaseException as e:      # the text of an error could hold a word, so only its kind and place are shown
        at = traceback.extract_tb(e.__traceback__)[-1]
        print(f"a fault: {type(e).__name__} in {Path(at.filename).name}, line {at.lineno}")
        sys.exit(18)
