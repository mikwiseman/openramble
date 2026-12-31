#!/usr/bin/env python3
"""The whole day with 25 made-up people: does the count find what was planted?

    python3 -B rehearse.py FOLDER

FOLDER is a new one for all that is made. Nobody's voice and no real sentence is in it: the sound is noise, the
sentences are words of other sentences thrown together, and the apps are lists of
mistakes. Each story goes the real way: files arrive, voices.py takes them in,
prepare.py, the server of the page, the reader's lines, the judge, count.py.
"""
import io
import json
import statistics
import subprocess
import sys
import threading
import urllib.request
import uuid
import wave
import zipfile
import zlib
from pathlib import Path

import numpy as np

import serve
from count import NAMES, RAMBLE, UNTAUGHT
from prepare import KINDS, room_of

HERE = Path(__file__).resolve().parent
VOICES = HERE.parents[1] / "web/voices/mac/voices.py"
WORDS = """write short plan week hardest thing monday energy read honestly whether someone understand headlines calm funny
nothing happens whole seconds press button cut everything need thank date agreed find broke first decide fix yesterday
list mark open new person know minute paragraph explaining investor check figures table rows swapped delete move files
separate folder archive difference between plans tell others market better client answered evening remind morning call
second slides otherwise story falls apart middle instructions page pictures clear steps prepare questions interview""".split()

# ---- Made-up mistakes, spread as people spread them: a few sentences are lost, most are nearly right.

OF_LOST = 0.7      # so much of all mistakes sits in sentences that are lost as a whole
ALIKE = 0.7        # so much of that luck belongs to the person, the rest to the single sentence


def made_up(g, lengths: np.ndarray, rates: np.ndarray, alike: float = ALIKE) -> np.ndarray:
    """Wrong words for every row, person and sentence. `lengths` are the words of each sentence
    (person, sentence), `rates` the share of wrong words that is planted (row, person, sentence)."""
    lost = np.where(rates > 0.6, 1.1, 0.72)      # wrong words for each word of a lost sentence, with the invented ones
    chance = np.clip(OF_LOST * rates / lost, 1e-9, 1 - 1e-9)
    heard = (1 - OF_LOST) * rates / (1 - chance)
    line = np.vectorize(statistics.NormalDist().inv_cdf, otypes=[float])
    kinds, back = np.unique(chance, return_inverse=True)
    person = g.normal(size=(*rates.shape[:2], 1))
    luck = np.sqrt(alike) * person + np.sqrt(1 - alike) * g.normal(size=rates.shape)
    is_lost = luck < line(kinds)[back].reshape(rates.shape)
    return g.binomial(2 * lengths[None], np.where(is_lost, lost, heard) / 2)


# ---- Made-up people

def take_of(g, at: int, chosen: str, texts: list) -> dict:
    """What round.js writes down about a take."""
    kind, room = KINDS[at], "quiet" if at < 6 else "softer" if at < 9 else "even"
    under = round(float(g.uniform(*{"softer": (4.1, 12), "even": (-4, 3.9)}.get(room, (0, 0)))), 1)
    noise = {"kind": "none"} if room == "quiet" else {"kind": "talkers", "room": room, "talkers": -45.0, "under": under}
    return {"id": str(uuid.UUID(bytes=g.bytes(16), version=4)), "version": 1, "app": "mac", "round": "whisper", "set": chosen, "turn": 0,
            "language": "en", "time": "2027-01-05T10:00:00.000Z", "device": "mac", "rate": 48000, "channels": 3, "bits": 24, "lift": 28,
            "kind": kind, "room": room, "text": texts[at], "at": at, "name": "en-madeup", "noise": noise, "asked": 0,
            "seconds": 0.3, "pitched": 0.1, "above": 12.0, "loudness": {"voice": -40.0, "room": -60.0, "spoken": 0.2, "clipped": 0},
            "film": {"began": -0.01, "seconds": 0.3, "pictures": 9, "width": 640, "height": 480, "faces": 1}}


def sound_of(g, take: dict) -> bytes:
    """Its microphones hear noise, as quiet as a MacBook's three give it, in 24 bits."""
    samples = (g.normal(0, 0.002, (int(take["rate"] * take["seconds"]), take["channels"])) * 2**23).astype("<i4")
    file = io.BytesIO()
    with wave.open(file, "wb") as out:
        out.setnchannels(take["channels"])
        out.setsampwidth(3)
        out.setframerate(take["rate"])
        out.writeframes(samples.view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
    return file.getvalue()


def slips(g, takes: list) -> list:
    """Now and then a phone stands too far away, or the recorder found something wrong twice."""
    for take in takes[6:12]:
        if g.random() < 0.05:
            take["noise"]["under"] += 9
        if g.random() < 0.05:
            take.update(trouble="unseen", asked=2)
    return takes


def person(g, folder: Path, number: int) -> dict:
    """One file as parcel.js makes it. Gives its letter."""
    texts = ["Read aloud.", "Whispered."] + [" ".join(g.choice(WORDS, g.integers(8, 16), False)) for _ in range(10)] + [""]
    who = str(uuid.UUID(bytes=g.bytes(16), version=4))
    takes = slips(g, [take_of(g, at, "abcd"[number % 4], texts) for at in range(len(KINDS))])
    file = folder / f"ramble-whisper-{who[:4]}-1.zip"
    with zipfile.ZipFile(file, "w") as made:
        for take in takes:
            for body, about, ending in ((sound_of(g, take), take, "wav"), (b"no film", take["film"], "mp4")):
                about.update(bytes=len(body), crc=zlib.crc32(body))
                made.writestr(f"{file.stem}/{take['id']}.{ending}", body)
        signed = {"version": "2026-12-30", "language": "en", "name": f"Made-up {number}", "publish": True,
                  "documents": [{"id": "comparison", "title": "Consent", "text": "made up", "time": "2027-01-05T10:00:00.000Z"}]}
        letter = {"version": 1, "person": who, "round": "whisper", "time": "2027-01-05T10:10:00.000Z", "try": True,
                  "signed": signed, "takes": takes, "all": [take["id"] for take in takes]}
        made.writestr(f"{file.stem}/voices.json", json.dumps(letter))
    return letter


# ---- Made-up apps

def typed(g, sentence: str, wrong: int) -> str:
    """The sentence with exactly so many mistakes: words that nobody knows, and invented ones behind."""
    words = sentence.split()
    if words and wrong == len(words):
        return ""
    for n, place in enumerate(g.permutation(len(words))[:wrong]):
        words[place] = f"zz{n}"
    return " ".join(words + [f"yy{n}" for n in range(wrong - len(sentence.split()))])


def story(folder: Path, people: int, rates: dict, seed: int = 1) -> tuple:
    """`rates` are the wrong words of 100 for each row, softer and as loud together. Gives the result and what was planted."""
    g = np.random.default_rng(seed)
    downloads, shelf, out = folder / "downloads", folder / "people", folder / "round"
    downloads.mkdir(parents=True)
    letters = [person(g, downloads, number) for number in range(people)]
    # Somebody who is never counted reads the practice sound, with a luck of their own.
    practises = person(np.random.default_rng(90), downloads, people)["person"]
    run(VOICES, "--folder", shelf, "--whispers", "receive", "--downloads", downloads, "--try")
    number = next(one.stem for one in (shelf / "people").glob("*.json") if json.loads(one.read_text())["person"] == practises)
    (shelf / "left-out.txt").write_text(f"{number} reads the practice sound\n")
    print(run(HERE / "prepare.py", "--rehearsal", shelf, out))

    takes = [take for letter in letters for take in letter["takes"][2:]]
    lengths = np.array([len(take["text"].split()) for take in takes]).reshape(people, 11)
    part = {"quiet": 0.4, "softer": 0.5, "as loud": 1.5, "outside": 1.5, "": 0}
    rooms = np.array([part[room_of(take) if take["kind"] == "whisper" else ""] for take in takes]).reshape(people, 11)
    # Here people are nearly alike: the count is on trial, not the luck of a draw.
    counts = made_up(g, lengths, np.array([rate / 100 * rooms for rate in rates.values()]), alike=0.1).reshape(len(rates), -1)
    silent = np.array([take["kind"] == "silent" for take in takes])
    counts[:, silent] = g.binomial(4, 0.1, (len(rates), silent.sum()))
    planted = {(row, take["id"]): int(counts[n, place]) for n, row in enumerate(rates) for place, take in enumerate(takes)}

    web = serve.server(out, 0)
    threading.Thread(target=web.serve_forever, daemon=True).start()
    home = f"http://127.0.0.1:{web.server_address[1]}/"
    for app in serve.APPS:
        for take in takes:
            text = typed(g, take["text"], planted[app, take["id"]])
            for status in ("played", "ok" if text else "empty"):
                row = {"app": app, "version": "1.0", "setup": "made up", "take": take["id"], "text": text if status == "ok" else "", "status": status, "why": "", "late": False, "heard_db": 0.1}
                urllib.request.urlopen(home + "answer", json.dumps(row).encode()).close()
    web.shutdown()
    web.server_close()
    with open(out / "answers/ramble.jsonl", "w", encoding="utf-8") as lines:
        for row in (RAMBLE, UNTAUGHT):
            for letter in letters:
                for take in letter["takes"][2:]:
                    text = typed(g, take["text"], planted[row, take["id"]])
                    lines.write(json.dumps({"person": "", "take": take["id"], "row": row, "text": text, "waited": "", "version": "made up", "build": "1", "commit": "made up"}) + "\n")
    run(HERE / "count.py", "--differences", out)
    (out / "accepted-more.txt").write_text("")       # the judge found nothing
    result = run(HERE / "count.py", out)
    run(HERE / "second.py", out)
    if (out / "second.tsv").read_bytes() != (out / "counts.tsv").read_bytes():
        sys.exit("The two programs count something else.")
    counted = [line.split("\t") for line in (out / "counts.tsv").read_text().splitlines()[1:]]
    return result, planted, {(row, take): int(wrong) for row, _, take, _, _, _, wrong in counted}


def run(program: Path, *given) -> str:
    done = subprocess.run([sys.executable, "-B", str(program), *map(str, given)], capture_output=True, text=True)
    if done.returncode:
        sys.exit(f"{program.name}: {done.stdout}{done.stderr}")
    return done.stdout.strip()


def rates(ours: float, best: float) -> dict:
    return dict(zip(NAMES, (ours, ours * 1.2, best, best * 1.2, best * 1.4, best * 1.7)))


# The lower end of the range has to reach 3 or 2, so what is really there has to be more.
# The luck is always the same here. With another, "three" and "two" don't always end where they
# should, and every single count is still as planted.
STORIES = {"three": (25, rates(9, 41), "Step 1 would be proven."), "two": (25, rates(14, 42), "Step 2 would be proven."),
           "equal": (25, rates(25, 25), "Nothing would be proven."), "few": (15, rates(9, 41), "15 people: a direction and no sentence.")}

if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    folder = Path(sys.argv[1]).expanduser().resolve()
    right = True
    for name, (people, planted_rates, wanted) in STORIES.items():
        best = min(rate for row, rate in planted_rates.items() if row in serve.APPS)
        print(f"\n===== {name}: {people} people, the best other app has {best / planted_rates[RAMBLE]:.1f} times as many mistakes\n")
        result, planted, counted = story(folder / name, people, planted_rates)
        print(result)
        same = planted == counted
        right &= same and wanted in result
        print(f"\n{name}: {len(planted)} counts, {'every one as planted' if same else 'NOT AS PLANTED'}. Wanted “{wanted}”: {'yes' if wanted in result else 'NO'}")
    sys.exit(0 if right else "\nThe rehearsal failed.")
