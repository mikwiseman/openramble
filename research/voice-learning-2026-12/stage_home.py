"""On a Mac: the same teacher as in stage.py as an 8-bit copy, with MLX. No new training.

stage_home.py read MODEL SOUND DIR PEOPLE...    MODEL holds config.json and weights.safetensors, SOUND <person>/wav/<piece>.wav or .flac. Writes the texts of the held-back
                                                speech, DIR/out/<person>-stage8.jsonl, and of the pieces of "stage-20", DIR/out/<person>-pieces8.jsonl.
stage_home.py count DIR PEOPLE...               the rule: as good as the full size with at most .3 more wrong words of 100 on the held-back speech of all people together, and
                                                at most .6 more in each language.
Prints counts and times, never words.
"""
import json
import sys
import time
from pathlib import Path

ALL, EACH = .3, .6


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def lang(who):
    return "en" if who.startswith("E") else "ru"


def read(model, sound, d, *people):
    import mlx.core as mx
    import soundfile as sf
    from mlx_whisper import audio, decoding, load_models
    d, sound, t = Path(d), Path(sound), time.time()
    m = load_models.load_model(model, dtype=mx.float16)
    print(f"ready after {time.time() - t:.1f} s", flush=True)
    heard = took = 0.0
    for who in people:
        for name, part in (("test", "stage8"), ("stage", "pieces8")):
            if not (d / who / f"{name}.jsonl").exists() or (d / "out" / f"{who}-{part}.jsonl").exists():
                continue
            out, n, t = [], 0.0, time.time()
            for r in rows(d / who / f"{name}.jsonl"):
                f = next(f for x in (".wav", ".flac") if (f := sound / who / "wav" / f"{r['id']}{x}").exists())
                x, rate = sf.read(f, dtype="float32")
                assert rate == 16000 and x.ndim == 1 and abs(len(x) / rate - r["duration"]) < .02
                mel = audio.log_mel_spectrogram(x, n_mels=m.dims.n_mels, padding=audio.N_SAMPLES)
                y = decoding.decode(m, audio.pad_or_trim(mel, audio.N_FRAMES, axis=-2).astype(mx.float16),
                                    decoding.DecodingOptions(language=lang(who), temperature=0.0, without_timestamps=True))
                out.append({"id": r["id"], "text": y.text.strip()})
                n += r["duration"]
            s = time.time() - t
            heard, took = heard + n, took + s
            (d / "out" / f"{who}-{part}.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in out), encoding="utf-8")
            print(f"{who} {name}: {len(out)} pieces, {n / 60:.1f} min in {s:.0f} s, {sum(not r['text'] for r in out)} empty", flush=True)
    if heard:
        print(f"an hour of speech takes {3600 * took / heard:.0f} s; at most {mx.get_peak_memory() / 1e9:.2f} GB for MLX", flush=True)


def count(d, *people):
    import score
    d, more = Path(d), {}
    for name, some in [("all", people)] + [(g, [p for p in people if lang(p) == g]) for g in ("en", "ru")] + [(p, [p]) for p in people]:
        if some:
            (a, n), (b, _) = (tuple(map(sum, zip(*(score.count(d, p, v) for p in some)))) for v in ("stage", "stage8"))
            more[name] = 100 * (b - a) / n
            print(f"{name}: full size {100 * a / n:.2f} of 100, 8-bit {100 * b / n:.2f}, {more[name]:+.2f} ({n} words)")
    print("as good as the full size" if more["all"] <= ALL and all(more.get(g, 0) <= EACH for g in ("en", "ru")) else "not as good as the full size, by the rule")
    for g in ("en", "ru"):
        n = w = 0
        for p in people:
            if lang(p) == g and (d / "out" / f"{p}-pieces8.jsonl").exists():
                full = {r["id"]: r["text"] for r in rows(d / p / "stage.jsonl")}
                for r in rows(d / "out" / f"{p}-pieces8.jsonl"):
                    x = score.wrong(r["text"], full[r["id"]])
                    w, n = w + x[0], n + x[1]
        if n:
            print(f"lessons, {g}: {100 * w / n:.2f} of 100 words written otherwise than at full size ({n} words)")


if __name__ == "__main__":
    {"read": read, "count": count}[sys.argv[1]](*sys.argv[2:])
