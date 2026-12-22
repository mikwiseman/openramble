#!/usr/bin/env python3
"""teach: new rambles become lessons for our model.

    teach status           minutes waiting, taught and test-only, who still needs what, money spent
    teach run              collect, check, ask the teacher, write lessons
    teach run --dry-run    the same without a rented machine
    teach setup            the folders, the program's own copy and the daily job (written, not loaded)

Everything private stays in ~/.openramble/teach. Prints counts, never words and never names of files.
"""
import fcntl
import hashlib
import json
import math
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import traceback
import wave
from array import array
from collections import Counter
from datetime import date, datetime
from operator import mul
from pathlib import Path

import machine
import rules

HERE = Path(__file__).resolve().parent
HOME = Path(os.environ.get("TEACH_HOME", "~/.openramble/teach")).expanduser()
APPLE = 978307200       # History counts seconds from 2001
KINDS = (".wav", ".m4a", ".mp3")
TOGETHER = "Together"
DEFAULTS = {"history": "~/Library/Application Support/OpenRamble/History", "folder": "~/Documents/Ramble teaching",
            "old_lists": "~/.openramble/voice6/own", "voice_model": "", "voice_check": str(HOME / "bin/voice_check"),
            "limits": {"run": 2.0, "month": 30.0}, "server": {}}
LANG = {"en": "English", "ru": "Russian", "?": "language not known yet"}


def say(*a):
    print(*a, flush=True)


# --- our own files ------------------------------------------------------------------------------------------------------


def load(name, default):
    p = HOME / name
    return json.loads(p.read_text(encoding="utf-8")) if p.exists() else default


def save(name, data):
    p = HOME / name
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_name(p.name + ".part")
    tmp.write_text(data if isinstance(data, str) else json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    os.replace(tmp, p)


def settings():
    c = {**DEFAULTS, **load("config.json", {})}
    for k in ("history", "folder", "old_lists", "voice_model", "voice_check"):
        c[k] = Path(c[k]).expanduser() if c[k] else None
    people = {p["code"]: p for p in load("people.json", [])}
    if sum(bool(p.get("owner")) for p in people.values()) != 1:
        raise machine.Stop("people.json must name exactly one owner of this Mac")
    return c, people


# --- collect ------------------------------------------------------------------------------------------------------------


def history(folder, owner):
    """The takes Ramble keeps, read only. Any doubt about the list stops the run: a half-read list would look like deleted takes."""
    try:
        records = json.loads((folder / "history.json").read_text(encoding="utf-8"))
        return {r["id"]: {"person": owner, "from": "history", "file": r["audioFileName"], "date": r["date"] + APPLE, "seconds": r["durationSeconds"],
                          "lang": rules.language(r.get("text"))}
                for r in records if r.get("audioFileName") and (folder / r["audioFileName"]).is_file()}
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
        raise machine.Stop(f"Ramble's History could not be read ({type(e).__name__}); nothing was changed") from None


def convert(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(".part")
    r = subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(src), str(tmp)], stdin=subprocess.DEVNULL, capture_output=True)
    raw = tmp.read_bytes() if r.returncode == 0 else b""
    tmp.unlink(missing_ok=True)
    at = 12
    while raw[at:at + 4] not in (b"data", b""):     # afconvert's header is newer than macOS's own Python can read, so ours is written instead
        at += 8 + struct.unpack("<I", raw[at + 4:at + 8])[0]
    if not raw[at + 8:]:
        return False
    with wave.open(str(tmp), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000), w.writeframes(raw[at + 8:at + 8 + struct.unpack("<I", raw[at + 4:at + 8])[0]])
    os.replace(tmp, dst)
    return True


def folder_takes(folder, person, had, unread):
    """Recordings somebody put in their folder. Known by their content, so a new name or a second copy is the same take."""
    seen = {(t["file"], t["size"], t["changed"]): k for k, t in had.items() if t["from"] == "folder"}
    out = {}
    for f in sorted(folder.iterdir()):
        if f.name.startswith(".") or not f.is_file():
            continue
        if f.suffix.lower() not in KINDS:
            unread["files of another kind"] += 1
            continue
        st, name = f.stat(), f"{folder.name}/{f.name}"
        key = seen.get((name, st.st_size, st.st_mtime_ns)) or "f" + hashlib.sha256(f.read_bytes()).hexdigest()[:20]
        ours = HOME / "sound" / f"{key}.wav"
        if not ours.exists() and not convert(f, ours):
            unread["recordings that could not be opened"] += 1
            continue
        with wave.open(str(ours)) as w:
            seconds = w.getnframes() / w.getframerate()
        out[key] = {"person": person, "from": "folder", "file": name, "size": st.st_size, "changed": st.st_mtime_ns, "date": st.st_mtime,
                    "seconds": round(seconds, 2), "lang": had.get(key, {}).get("lang", "?")}
    return out


def old_lists(folder):
    """The lists of 22 December, by name of file. They stay as they are."""
    out = {}
    for lst in ("teach", "test"):
        p = folder / f"{lst}.tsv"
        if p.exists():
            out.update({line.split("\t")[0]: lst for line in p.read_text(encoding="utf-8").splitlines() if line})
    return out


def sound(c, key, take):
    return c["history"] / take["file"] if take["from"] == "history" else HOME / "sound" / f"{key}.wav"


def collect(c, people, state):
    """Brings the state up to date with History and the folders. Returns what could not be read."""
    takes, unread = state["takes"], Counter()
    owner = next(k for k, p in people.items() if p.get("owner"))
    found, blind = history(c["history"], owner), set()
    try:
        os.listdir(c["folder"])
        for who, person in [(p["name"], k) for k, p in people.items()] + [(TOGETHER, "")]:
            try:
                got = folder_takes(c["folder"] / who, person, takes, unread)
                found.update({k: t for k, t in got.items() if k not in found})
            except FileNotFoundError:
                pass
    except OSError:
        blind.add("folder")     # macOS may hide Documents from a daily job; hidden is not deleted
        unread["the folder Ramble teaching (macOS does not show it to this program)"] += 1
    gone = [k for k, t in takes.items() if k not in found and t["from"] not in blind]
    forget(state, gone)
    for k, t in found.items():
        takes[k] = {**takes.get(k, {}), **t}
    old = old_lists(c["old_lists"]) if not state.get("old_lists_read") else {}
    known = {k: t["list"] if t.get("list") else old[t["file"]] for k, t in takes.items() if t.get("list") or t["file"] in old}
    solo_path = {k: t for k, t in takes.items() if t["person"]}
    for k, lst in rules.assign(solo_path, {k: v for k, v in known.items() if k in solo_path}).items():
        takes[k]["list"] = lst
    for k, t in takes.items():
        if not t["person"]:
            t["list"] = "together"
    state["old_lists_read"] = True
    return unread, len(gone)


def forget(state, keys):
    """A take that was deleted takes its lesson and our copy of its sound with it."""
    if not keys:
        return
    for f in (HOME / "lessons").glob("*.jsonl"):
        rows = f.read_text(encoding="utf-8").splitlines(True)
        left = [r for r in rows if json.loads(r)["take"] not in keys]
        if not left:
            f.unlink()
        elif len(left) < len(rows):
            save(f"lessons/{f.name}", "".join(left))
    for k in keys:
        (HOME / "sound" / f"{k}.wav").unlink(missing_ok=True)
        del state["takes"][k]


# --- whose voice --------------------------------------------------------------------------------------------------------


def voice_check(c, paths, mode, *more):
    with tempfile.NamedTemporaryFile("w", suffix=".lst", encoding="utf-8") as f:
        f.write("".join(f"{p}\n" for p in paths))
        f.flush()
        r = subprocess.run(["/usr/bin/nice", "-n", "15", str(c["voice_check"]), str(c["voice_model"]), f.name, mode, *map(str, more)], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


def check_voices(c, people, state):
    if not (c["voice_model"] and c["voice_model"].exists() and c["voice_check"].exists()):
        say("The voice check is not set up, so nothing new may leave this Mac.")
        return
    for code in people:
        mine = {k: t for k, t in state["takes"].items() if t["person"] == code}
        todo = [k for k, t in mine.items() if t.get("verdict") in (None, "not checked")]
        voice = HOME / "voices" / f"{code}.f32"
        if todo and not voice.exists():
            keys = [k for k in mine if mine[k]["seconds"] >= 3 and mine[k]["from"] == "folder"]
            lines = [x.split() for x in voice_check(c, [sound(c, k, mine[k]) for k in keys], "embed").splitlines()]
            middle = rules.voiceprint([(float(x[1]), [float(v) for v in x[2:]]) for x in lines if len(x) == 258])
            if middle:
                voice.parent.mkdir(parents=True, exist_ok=True)
                voice.write_bytes(struct.pack("256f", *middle))
        if todo and voice.exists():
            out = voice_check(c, [sound(c, k, mine[k]) for k in todo], "scan", voice)
            for k, v in zip(todo, rules.verdicts(out, len(todo))):
                state["takes"][k]["verdict"] = v


# --- pieces for the teacher ---------------------------------------------------------------------------------------------


def samples(path):
    with wave.open(str(path)) as w:
        if (w.getnchannels(), w.getsampwidth(), w.getframerate()) != (1, 2, 16000):
            raise machine.Stop("a take is not 16 kHz mono")
        return array("h", w.readframes(w.getnframes()))


def loudness(x, hop=160):
    db = []
    for i in range(0, len(x) - hop, hop):
        part = x[i:i + hop]
        db.append(10 * math.log10(sum(map(mul, part, part)) / hop / 2 ** 30 + 1e-10))
    return db


def pack(c, people, state, keys, to, most_minutes):
    """Writes the takes in pieces of at most 20 seconds, under codes instead of names. Returns the rows of the pieces, and the
    takes that have no pause to cut in. The last door before the machine: it asks again whether each take may leave."""
    rows, whole, total = [], [], 0
    if set(keys) - set(rules.to_send({k: state["takes"][k] for k in keys}, people, set(), date.today())):
        raise machine.Stop("a take that must stay on this Mac was about to be packed; nothing was sent")
    (to / "wav").mkdir(parents=True)
    for k in sorted(keys, key=lambda k: state["takes"][k]["date"]):
        t = state["takes"][k]
        if total + t["seconds"] > most_minutes * 60:
            break
        total += t["seconds"]
        path = sound(c, k, t)
        x = samples(path)
        plan = rules.pieces(len(x) / 16000, loudness(x) if len(x) > 320000 else [])
        whole += [] if plan else [k]
        for n, (a, b) in enumerate(plan):
            i = f"{t['person']}-{hashlib.sha256(k.encode()).hexdigest()[:10]}" + (f"_c{n}" if len(plan) > 1 else "")
            with wave.open(str(to / "wav" / f"{i}.wav"), "wb") as w:
                w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000)
                w.writeframes(x[int(a * 16000):int(b * 16000)].tobytes())
            rows.append({"id": i, "person": t["person"], "half": "learn", "audio_path": str(path), "offset": round(a, 3), "duration": round(b - a, 3),
                         "seconds": round(b - a, 3), "take": k})
    (to / "pieces.jsonl").write_text("".join(json.dumps({"id": r["id"], "seconds": r["seconds"]}) + "\n" for r in rows))
    (to / "names.json").write_text(json.dumps(names(), ensure_ascii=False), encoding="utf-8")
    return rows, whole


def names():
    """The owner's word list from Ramble's settings. None if there is none."""
    r = subprocess.run(["/usr/bin/defaults", "export", os.environ.get("TEACH_DEFAULTS", "is.waiwai.dictation"), "-"], capture_output=True)
    try:
        return rules.terms(json.loads(plistlib.loads(r.stdout)["replacements"])["items"])
    except Exception:       # no app, no list, another shape: the teacher then works without it
        return []


# --- lessons ------------------------------------------------------------------------------------------------------------


def lessons(rows, texts, terms, teacher, version, day):
    """Believed texts become lessons. Returns them and the count of dropped pieces by reason."""
    out, drops = [], Counter()
    for r in rows:
        t = texts.get(r["id"])
        if t is None:
            drops["no answer"] += 1
            continue
        spoken, clean = t.get("spoken") or "", t.get("clean") or ""
        why = "did not end" if t.get("cut") else rules.drop_reason(spoken, r["seconds"])
        if why:
            drops[why] += 1
            continue
        if not rules.only_leaves_out(spoken, clean):
            clean = ""
            drops["clean text not used (it changed words)"] += 1
        text, clean = (rules.with_names(a, t.get(b) or "", terms) for a, b in ((spoken, "spoken_named"), (clean, "clean_named")))
        out.append({**r, "lang": rules.language(text), "text": rules.to_alphabet(text), "clean": rules.to_alphabet(clean), "label_teachers": [teacher],
                    "teacher_model": teacher, "teacher_version": version, "date": day})
    return out, drops


def keep_lessons(state, rows, made, texts, day):
    f = HOME / "lessons" / f"{day}.jsonl"
    save(f"lessons/{day}.jsonl", (f.read_text(encoding="utf-8") if f.exists() else "") + "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in made))
    taught = Counter()
    for r in made:
        taught[r["take"], r["lang"]] += r["duration"]
    for k in {r["take"] for r in rows if r["id"] in texts}:
        t, langs = state["takes"][k], {lang: s for (kk, lang), s in taught.items() if kk == k}
        if langs:
            t["lesson"], t["lang"] = day, max(langs, key=langs.get)
        else:
            t["dropped"] = day


# --- commands -----------------------------------------------------------------------------------------------------------


def minutes(ts):
    return sum(t["seconds"] for t in ts) / 60


def refresh(c, people, state):
    unread, gone = collect(c, people, state)
    save("state.json", state)
    check_voices(c, people, state)
    save("state.json", state)
    if gone:
        say(f"Deleted in Ramble since last time: {gone} takes, their lessons are gone too")
    return unread


def status(c, people, state, unread):
    today, takes = date.today(), list(state["takes"].values())
    say(f"Ramble teaching, {today:%d %B %Y}. Minutes:")
    say(f"{'':32}{'waiting':>9}{'taught':>9}{'dropped':>9}{'test only':>11}")
    for code, p in people.items():
        mine = [t for t in takes if t["person"] == code]
        for lang in sorted({t["lang"] for t in mine if rules.place(t) in ("waiting", "taught", "dropped", "test")}):
            m = [minutes(t for t in mine if t["lang"] == lang and rules.place(t) == w) for w in ("waiting", "taught", "dropped", "test")]
            say(f"{p['name'] + ', ' + LANG[lang]:32}{m[0]:9.1f}{m[1]:9.1f}{m[2]:9.1f}{m[3]:11.1f}")
        if not mine:
            say(f"{p['name'] + ', nothing yet':32}")
    for code, p in people.items():
        need = rules.missing(p, today)
        if need:
            say(f"{p['name']} needs {' and '.join(need)}. Until then no sound with this voice is sent.")
        if any(rules.place(t) == "not checked" for t in takes if t["person"] == code):
            n = [t for t in takes if t["person"] == code and rules.place(t) == "not checked"]
            say(f"{p['name']}: {len(n)} takes ({minutes(n):.1f} min) stay here, their voice is not checked"
                + ("" if (HOME / 'voices' / f'{code}.f32').exists() else "; the check needs at least 3 recordings and a minute of this person alone"))
    waits = {}
    for t in filter(rules.second_voice, takes):
        waits.setdefault(rules.why_waits(t.get("heard"), people, today) or "teaching with two voices is not built yet", []).append(t)
    for why, n in waits.items():
        say(f"Waiting on this Mac, a second voice: {len(n)} takes ({minutes(n):.1f} min), {why}")
    for w, words in (("too short", "too short to tell whose voice it is"), ("left out", "left out on 22 December")):
        n = [t for t in takes if rules.place(t) == w]
        if n:
            say(f"Staying on this Mac: {len(n)} takes ({minutes(n):.1f} min), {words}")
    for what, n in dict(unread).items():
        say(f"Not read: {n} {what}")
    book = load("money.json", [])
    say(f"Money: ${rules.month(book, today):.2f} of ${c['limits']['month']:.2f} this month, runs so far: {len(book)}"
        + (f"; the disk of the stopped machine is about ${machine.disk(c['server']):.2f} a month more" if book else ""))
    say("Scores: " + rules.score_line(None, None, None))
    say("Training on the lessons: not connected yet")


def run(c, people, state, dry):
    unread, today = refresh(c, people, state), date.today()
    never = {k for k, t in state["takes"].items() if t["file"] in {f for f, lst in old_lists(c["old_lists"]).items() if lst == "test"}}
    keys = rules.to_send(state["takes"], people, never, today)
    ready = minutes(state["takes"][k] for k in keys)
    if dry:
        status(c, people, state, unread)
        say("\nDry run:")
    say(f"New teaching sound that may be sent: {ready:.1f} min in {len(keys)} takes; a run starts from {rules.MIN_MINUTES}")
    if ready < rules.MIN_MINUTES:
        return
    if not dry:
        machine.ready(c["server"])
    HOME.joinpath("tmp").mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=HOME / "tmp") as d:
        to = Path(d) / "pack"
        rows, whole = pack(c, people, state, keys, to, c["server"].get("most_minutes", 120))
        terms = json.loads((to / "names.json").read_text(encoding="utf-8"))
        say(f"Packed: {len(rows)} pieces, {sum(r['seconds'] for r in rows) / 60:.1f} min, {sum(f.stat().st_size for f in to.rglob('*.wav')) / 1e6:.0f} MB, {len(terms)} names in the word list")
        for k in whole:
            state["takes"][k]["dropped"] = today.isoformat()        # half a minute of speech with no pause to cut in
        if not rows:
            save("state.json", state)
            return
        if dry:
            say("Not sent: this is a dry run, no machine was asked for")
            return
        book = load("money.json", [])
        subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])      # the Mac stays awake until this program ends
        texts, version = machine.texts(c["server"], c["limits"], to, book, lambda: save("money.json", book), today, say)
        made, drops = lessons(rows, texts, terms, c["server"]["teacher"], version, today.isoformat())
        keep_lessons(state, rows, made, texts, today.isoformat())
        save("state.json", state)
        book[-1]["lessons"], book[-1]["drops"] = len(made), dict(drops)
        save("money.json", book)
    say(f"Lessons: {len(made)} pieces, {sum(r['duration'] for r in made) / 60:.1f} min. Dropped or changed: " + (", ".join(f"{k} {n}" for k, n in drops.items()) or "none"))
    train()


def train():
    """The step after this one: a small training on the lessons, judged on the test-only takes. NOT CONNECTED YET."""
    say("Training on the lessons: not connected yet")


def setup(c, people):
    for who in [p["name"] for p in people.values()] + [TOGETHER]:
        (c["folder"] / who).mkdir(parents=True, exist_ok=True)
    app = HOME / "app"
    if HERE != app:
        app.mkdir(parents=True, exist_ok=True)
        for f in ("teach.py", "rules.py", "machine.py", "server/run.sh", "server/ask.py"):
            (app / f).parent.mkdir(exist_ok=True)
            shutil.copyfile(HERE / f, app / f)
    save("teach", f'#!/bin/sh\nexec /usr/bin/python3 "{app}/teach.py" "$@"\n')
    os.chmod(HOME / "teach", 0o700)
    label = "is.waiwai.ramble-teach"
    job = {"Label": label, "ProgramArguments": ["/usr/bin/python3", str(app / "teach.py"), "run"], "StartCalendarInterval": {"Hour": 4, "Minute": 30},
           "ProcessType": "Background", "LowPriorityIO": True, "Nice": 15, "StandardOutPath": str(HOME / "log.txt"), "StandardErrorPath": str(HOME / "log.txt"),
           "EnvironmentVariables": {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}}
    save(f"{label}.plist", plistlib.dumps(job).decode())
    say("Folders, program and the daily job are in place. The job is written, not loaded.")


def main(args):
    os.umask(0o077)
    if args not in (["status"], ["run"], ["run", "--dry-run"], ["setup"]):
        say(__doc__)
        return 2
    HOME.mkdir(parents=True, exist_ok=True)
    with open(HOME / "lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            say("teach is already running")
            return 1
        try:
            c, people = settings()
            state = load("state.json", {"takes": {}})
            if args[0] == "setup":
                setup(c, people)
            elif args[0] == "status":
                status(c, people, state, refresh(c, people, state))
            else:
                say(f"--- {datetime.now():%Y-%m-%d %H:%M}")
                run(c, people, state, len(args) > 1)
            return 0
        except machine.Stop as e:
            say(f"Stopped: {e}")
            return 1
        except Exception as e:      # the text of an error could hold a word or a name, so only its kind and place are shown
            at = traceback.extract_tb(e.__traceback__)[-1]
            say(f"Stopped by a fault: {type(e).__name__} in {Path(at.filename).name}, line {at.lineno}")
            return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
