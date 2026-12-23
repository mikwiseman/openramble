"""On a Mac: does a big teacher earn its download over a small one? Everything here runs on one Mac, on public speakers. Prints counts and times, never words.

teachers.py write HOW MODEL SOUND DIR NAME PEOPLE...   a teacher writes the held-back speech, DIR/out/<person>-by-NAME.jsonl, and the lessons, DIR/<person>/by-NAME.jsonl, by the
                                                       rules of ../daily-teach. HOW is "mlx" (a folder with config.json and weights.safetensors of a Whisper model, mlx-whisper)
                                                       or "cpp" (a GGUF file, transcribe-cpp; "cpu": the same on two
                                                       threads of the processor). "--held-back" at the end leaves the lessons for later. SOUND holds <person>/<piece>.wav, 16 kHz, one channel.
teachers.py same DIR NAME FULL PEOPLE...               wrong words of the copy beside those of the full size, DIR/out/<person>-FULL.jsonl
teachers.py own DIR NAMES PEOPLE...                    the teachers' own wrong words (names with commas), for each language and person
teachers.py rule DIR SMALL BIG PEOPLE...               the rule of README.md: DIR/out/<person>-plain.jsonl is 5.1, <person>-taught-NAME.jsonl the version that NAME taught

DIR/<person>/test.jsonl (id, duration, human, perhaps talk) is the held-back speech, DIR/<person>/pool.jsonl (id, duration) the newest 21 minutes of lessons.
"""
import json
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(1, str(Path(__file__).resolve().parent.parent / "daily-teach"))
import rules  # noqa: E402

ALL, EACH = .3, .6                  # a small copy is as good as the full size: more wrong words of 100, together and in each language
FEWER, OF = 3, .75                  # a big teacher earns its download: points of change against 5.1, and for how many of the people


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def put(p, rs):
    Path(p).parent.mkdir(parents=True, exist_ok=True)
    Path(p).write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rs), encoding="utf-8")


def lang(who):
    return "en" if who.startswith("E") else "ru"


def ear(how, model):
    """Gives (sound, language) -> text."""
    if how == "mlx":
        import mlx.core as mx
        from mlx_whisper import audio, decoding, load_models
        m = load_models.load_model(model, dtype=mx.float16)

        def hear(x, of):
            mel = audio.pad_or_trim(audio.log_mel_spectrogram(x, n_mels=m.dims.n_mels, padding=audio.N_SAMPLES), audio.N_FRAMES, axis=-2).astype(mx.float16)
            return decoding.decode(m, mel, decoding.DecodingOptions(language=of, temperature=0.0, without_timestamps=True)).text
        return hear
    import transcribe_cpp
    transcribe_cpp.set_log_callback(lambda *a: None)
    m = transcribe_cpp.Model(model, backend="cpu" if how == "cpu" else "auto")
    s, more = m.session(n_threads=2 if how == "cpu" else 0), {"transcript_style": "verbatim"} if m.supports("transcript_style") else {}
    return lambda x, of: s.run(x, language=of, timestamps="none", **more).text


def write(how, model, sound, d, name, *people):
    import soundfile as sf
    t = time.time()
    hear = ear(how, model)
    print(f"{name}: ready after {time.time() - t:.1f} s", flush=True)
    for who in (p for p in people if not p.startswith("--")):
        for part in ("test",) if "--held-back" in people else ("test", "pool"):
            there = Path(d, "out", f"{who}-by-{name}.jsonl") if part == "test" else Path(d, who, f"by-{name}.jsonl")
            if there.exists() or not Path(d, who, f"{part}.jsonl").exists():
                continue
            out, n, t = {}, 0.0, time.time()
            rs = rows(Path(d, who, f"{part}.jsonl"))
            for r in rs:
                x, rate = sf.read(Path(sound, who, f"{r['id']}.wav"), dtype="float32")
                assert rate == 16000 and x.ndim == 1 and abs(len(x) / rate - r["duration"]) < .02
                out[r["id"]] = hear(x, lang(who)).strip()
                n += r["duration"]
            print(f"{name} {who} {part}: {len(rs)} pieces, {n / 60:.1f} min in {time.time() - t:.1f} s, {sum(not x for x in out.values())} empty", flush=True)
            if part == "test":
                put(there, [{"id": i, "text": x} for i, x in out.items()])
                continue
            why = Counter(rules.drop_reason(out[r["id"]], r["duration"]) or "taught" for r in rs)
            put(there, [{"id": r["id"], "audio": f"{r['id']}.wav", "duration": r["duration"], "text": rules.to_alphabet(out[r["id"]])}
                        for r in rs if not rules.drop_reason(out[r["id"]], r["duration"])])
            print(f"{name} {who} lessons:", dict(why), flush=True)


def groups(people):
    return [g for g in [("all", list(people))] + [(k, [p for p in people if lang(p) == k]) for k in ("en", "ru")] if g[1]]


def total(d, version, some):
    import score
    return tuple(map(sum, zip(*(score.count(Path(d), p, version) for p in some))))


def same(d, name, full, *people):
    more = {}
    for g, some in groups(people):
        (a, n), (b, _) = total(d, full, some), total(d, f"by-{name}", some)
        more[g] = 100 * (b - a) / n
        print(f"{g}: full size {100 * a / n:.2f} of 100, {name} {100 * b / n:.2f}, {more[g]:+.2f} ({n} words)")
    print(name, "is as good as the full size" if more["all"] <= ALL and all(more.get(g, 0) <= EACH for g in ("en", "ru")) else "is not as good as the full size")


def own(d, names, *people):
    for name in names.split(","):
        have = [p for p in people if Path(d, "out", f"{p}-by-{name}.jsonl").exists()]
        for g, some in groups(have)[1:]:
            a, n = total(d, f"by-{name}", some)
            print(f"{name}, {g}: {100 * a / n:.2f} of 100;", ", ".join("{} {:.1f}".format(p, 100 * a / n) for p in some for a, n in [total(d, f"by-{name}", [p])]))


def rule(d, small, big, *people):
    plain = {p: total(d, "plain", [p])[0] for p in people}
    change = lambda name, some: 100 * (sum(total(d, f"taught-{name}", [p])[0] for p in some) / sum(plain[p] for p in some) - 1)
    for g, some in groups(people)[1:]:
        a, b = change(small, some), change(big, some)
        better = sum(total(d, f"taught-{big}", [p])[0] < total(d, f"taught-{small}", [p])[0] for p in some)
        print(f"{g}: taught by {small} {a:+.1f}%, by {big} {b:+.1f}%; {big} better for {better} of {len(some)};",
              f"{big} earns its download" if a - b >= FEWER and better >= OF * len(some) else f"{small} is enough")


if __name__ == "__main__":
    {"write": write, "same": same, "own": own, "rule": rule}[sys.argv[1]](*sys.argv[2:])
