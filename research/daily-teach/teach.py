#!/usr/bin/env python3
"""teach: new rambles become lessons for our model.

    teach status           minutes waiting, taught and test-only, who still needs what, money spent
    teach run              collect, check, ask the teacher, write lessons
    teach run --dry-run    the same without a rented machine
    teach judge            independent texts for the test-only takes, made on this Mac by the judges of config.json
    teach import FOLDER    texts the teachers of config.json already wrote for these takes elsewhere become lessons (--dry-run only counts)
    teach use CANDIDATE    puts a candidate that passed every rule beside Ramble's own model; Settings in Ramble then has a switch for it
    teach setup            the folders, the program's own copy and the daily run (it stays off if it was switched off)
    teach on | teach off   the daily run at 04:30; it survives a restart of the Mac, and off takes it out whole

Everything private stays in ~/.openramble/teach. Prints counts, never words and never names of files.
"""
import fcntl
import hashlib
import json
import math
import os
import plistlib
import re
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
from datetime import date, datetime, timedelta
from operator import mul
from pathlib import Path

import fold
import machine
import rules

HERE = Path(__file__).resolve().parent
USUAL = Path("~/.openramble/teach").expanduser()
HOME = Path(os.environ.get("TEACH_HOME", USUAL)).expanduser()
APPLE = 978307200       # History counts seconds from 2001
KINDS = (".wav", ".m4a", ".mp3", ".flac")
LABEL, AGENTS, LAUNCHCTL = "is.waiwai.ramble-teach", Path("~/Library/LaunchAgents").expanduser(), "/bin/launchctl"
TOGETHER = "Together"
SEALED = "(version 1)(allow default)(deny network*)"        # for models on this Mac: they hear private sound, so they get no network
DEFAULTS = {"history": "~/Library/Application Support/OpenRamble/History", "folder": "~/Ramble teaching",
            "old_lists": "~/.openramble/voice6/own", "voice_model": "", "voice_check": str(HOME / "bin/voice_check"), "elsewhere": "",
            "models": "~/Library/Application Support/OpenRamble/Models",
            "limits": {"run": 2.0, "month": 30.0}, "server": {}, "teachers": {}, "judges": {}}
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
    own = load("config.json", {})
    if HOME != USUAL:       # a trial must never reach the real recordings because a line is missing
        for k in ("history", "folder", "old_lists", "models"):
            if not own.get(k):
                raise machine.Stop(f"this is not the usual home, so config.json must name its own {k}")
    c = {**DEFAULTS, **own}
    for k in ("history", "folder", "old_lists", "voice_model", "voice_check", "elsewhere", "models"):
        c[k] = Path(c[k]).expanduser() if c[k] else None
    people = {p["code"]: p for p in load("people.json", [])}
    if sum(bool(p.get("owner")) for p in people.values()) != 1:
        raise machine.Stop("people.json must name exactly one owner of this Mac")
    try:
        [(rules.teacher(lang, c), rules.judge(lang, c)) for lang in ("ru", "en")]
        rules.one_run(c)
    except (ValueError, TypeError, AttributeError) as e:
        raise machine.Stop(f"config.json: {e}") from None
    return c, people


# --- collect ------------------------------------------------------------------------------------------------------------


def known_name(name):
    """From the day after, Ramble keeps a sound packed, in a file with another ending. Our lists go on naming it as it was: which takes only test,
    and which texts are paid for, must not change with it."""
    return f"{name[:-5]}.wav" if name.endswith(".flac") else name


def history(folder, owner):
    """The takes Ramble keeps, read only. Any doubt about the list stops the run: a half-read list would look like deleted takes."""
    try:
        records = json.loads((folder / "history.json").read_text(encoding="utf-8"))
        return {r["id"]: {"person": owner, "from": "history", "file": known_name(r["audioFileName"]), "date": r["date"] + APPLE, "seconds": r["durationSeconds"],
                          "lang": rules.language(r.get("text")), "side": rules.side(r.get("text"))}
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
    """Recordings somebody put in their folder. Known by their content, so a new name or a second copy is the same take. A whole History folder
    from another Mac works too: its list gives the dates and the languages."""
    seen = {(t["file"], t["size"], t["changed"]): k for k, t in had.items() if t["from"] == "folder"}
    out, told, files = {}, {}, []

    def hidden(e):      # what macOS does not show is not empty, or its lessons would be forgotten
        raise e

    for at, inside, names in os.walk(folder, onerror=hidden):
        if {"audio.wav", "meta.json"} <= set(names):
            unread["recordings of a meeting (never used)"] += 1
            inside.clear()
            continue
        inside[:] = [n for n in inside if not n.startswith(".")]
        files += [Path(at) / n for n in names if not n.startswith(".") and (Path(at) / n).is_file()]
    for f in sorted(files):
        if f.name == "history.json":
            try:
                told.update({f.parent / t["file"]: {k: t[k] for k in ("date", "lang", "side")} for t in history(f.parent, person).values()})
            except machine.Stop:
                unread["lists of a sent History (its recordings are used without it)"] += 1
    for f in sorted(files):
        if f.suffix.lower() not in KINDS:
            if f.name != "history.json":
                unread["zip files (open them with a double click)" if f.suffix.lower() == ".zip" else "files of another kind"] += 1
            continue
        st, name = f.stat(), f"{folder.name}/{f.relative_to(folder)}"
        key = seen.get((name, st.st_size, st.st_mtime_ns)) or "f" + hashlib.sha256(f.read_bytes()).hexdigest()[:20]
        ours = HOME / "sound" / f"{key}.wav"
        if not ours.exists() and not convert(f, ours):
            unread["recordings that could not be opened"] += 1
            continue
        with wave.open(str(ours)) as w:
            seconds = w.getnframes() / w.getframerate()
        out[key] = {"person": person, "from": "folder", "file": name, "size": st.st_size, "changed": st.st_mtime_ns, "date": st.st_mtime,
                    "seconds": round(seconds, 2), "lang": had.get(key, {}).get("lang", "?"), **told.get(f.with_name(known_name(f.name)), {})}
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


def elsewhere(path):
    """Names of files whose texts are already written elsewhere: the last word of every line. A list that is named and cannot be read stops
    everything, or its takes would be paid for again."""
    try:
        return {Path(line.split("\t")[-1]).name for line in path.read_text(encoding="utf-8").splitlines() if line} if path else set()
    except (OSError, ValueError) as e:
        raise machine.Stop(f"the list of texts written elsewhere could not be read ({type(e).__name__})") from None


def collect(c, people, state):
    """Brings the state up to date with History and the folders. Returns what could not be read."""
    takes, unread, waits = state["takes"], Counter(), elsewhere(c["elsewhere"])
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
        blind.add("folder")     # macOS hides Documents, Desktop and Downloads from a daily job; hidden is not deleted
        unread["the folder Ramble teaching (macOS does not show it to this program)"] += 1
    gone = [k for k, t in takes.items() if k not in found and t["from"] not in ("part", *blind)]
    forget(state, gone + parts_of(takes, gone))
    for k, t in found.items():
        takes[k] = {**takes.get(k, {}), **t}
    old = old_lists(c["old_lists"]) if not state.get("old_lists_read") else {}
    known = {k: t["list"] if t.get("list") else old[t["file"]] for k, t in takes.items() if t.get("list") or t["file"] in old}
    solo_path = {k: t for k, t in takes.items() if t["person"] and t["from"] != "part"}
    for k, lst in rules.assign(solo_path, {k: v for k, v in known.items() if k in solo_path}).items():
        takes[k]["list"] = lst
    joint = {k: {**t, "person": TOGETHER} for k, t in takes.items() if not t["person"]}
    for k, half in rules.assign(joint, {k: t["half"] for k, t in joint.items() if t.get("half")}).items():
        takes[k].update(list="together", half=half)
    for t in takes.values():
        t["elsewhere"] = t["from"] != "folder" and t["file"] in waits
    state["old_lists_read"] = True
    return unread, len(gone)


def parts_of(takes, keys):
    keys = set(keys)
    return [k for k, t in takes.items() if t.get("of") in keys]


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
    for f in (HOME / "judged").glob("*.json"):
        had = load(f"judged/{f.name}", {})
        if set(keys) & set(had["texts"]):
            save(f"judged/{f.name}", {**had, "texts": {k: v for k, v in had["texts"].items() if k not in keys}})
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
        for at in range(0, len(todo) if voice.exists() else 0, 50):      # few at a time: a packed take is unpacked for the check
            some = todo[at:at + 50]
            with tempfile.TemporaryDirectory() as d:
                out = voice_check(c, [unpacked(sound(c, k, mine[k]), d) for k in some], "scan", voice)
            for k, v in zip(some, rules.verdicts(out, len(some))):
                state["takes"][k]["verdict"] = v


def known_voices(people):
    return {code: HOME / "voices" / f"{code}.f32" for code in people if (HOME / "voices" / f"{code}.f32").exists()}


def write(path, x):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000), w.writeframes(x.tobytes())


def turns(c, x, voices):
    """Who speaks where in one recording: [(start, end, code)] of the parts that are clearly one person we know, and everyone heard.
    A part that is unclear is cut in two in its longest pause and asked about again. None if the voice check gave no answer."""
    db = loudness(x)
    ps, todo, clear, heard = rules.pauses(db, least=.15), rules.pieces(len(x) / 16000, db), [], set()
    with tempfile.TemporaryDirectory(dir=HOME / "tmp") as d:
        while todo:
            files = [Path(d) / f"{n}.wav" for n in range(len(todo))]
            for f, (a, b) in zip(files, todo):
                write(f, x[int(a * 16000):int(b * 16000)])
            said = {code: rules.answers(voice_check(c, files, "scan", voice), len(todo)) for code, voice in voices.items()}
            if any(f is None for fs in said.values() for f in fs):
                return None
            unclear = []
            for n, (a, b) in enumerate(todo):
                who = rules.whose({code: fs[n] for code, fs in said.items()})
                if who:
                    heard.add(who)
                if who in voices:
                    clear.append((a, b, who))
                elif not who:
                    unclear += rules.halves(a, b, ps)
            todo = unclear
    return sorted(clear), sorted(heard)


def divide(c, people, state):
    """Recordings with several people become parts, each a take of the one person who speaks in it. The rest stays as it is.
    Asked again only when a new voice is known, and never after a part was taught."""
    takes, voices = state["takes"], known_voices(people)
    if len(voices) < 2 or not (c["voice_model"] and c["voice_model"].exists() and c["voice_check"].exists()):
        return
    HOME.joinpath("tmp").mkdir(parents=True, exist_ok=True)
    HOME.joinpath("sound").mkdir(parents=True, exist_ok=True)
    for k, t in list(takes.items()):
        old = parts_of(takes, [k])
        if (t["from"] == "part" or not rules.second_voice(t) or t.get("half", t["list"]) != "teach" or t.get("asked") == sorted(voices)
                or any(takes[p].get("lesson") for p in old)):
            continue
        x = samples(sound(c, k, t))
        got = turns(c, x, voices)
        if got is None:
            continue
        forget(state, old)
        t["asked"], (clear, t["heard"]) = sorted(voices), got
        for n, (a, b, who) in enumerate(clear):
            write(HOME / "sound" / f"{k}+{n}.wav", x[int(a * 16000):int(b * 16000)])
            takes[f"{k}+{n}"] = {"person": who, "from": "part", "of": k, "file": t["file"], "date": t["date"] + a, "seconds": round(b - a, 2), "lang": t["lang"],
                                 "side": side(t),
                                 "verdict": "solo", "list": "teach", "heard": t["heard"]}


# --- pieces for the teacher ---------------------------------------------------------------------------------------------


def unpacked(path, folder):
    """Where the sound of a take can be read: its file, or a plain copy in `folder` if Ramble has packed it since, every sample as it was."""
    packed = path.with_suffix(".flac")
    if path.exists() or not packed.exists():
        return path
    copy = Path(folder) / f"{path.stem}.wav"
    return copy if convert(packed, copy) else packed


def samples(path):
    with tempfile.TemporaryDirectory() as d:
        return plain(unpacked(Path(path), d))


def plain(path):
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


def coded(*what):
    return hashlib.sha256(":".join(map(str, what)).encode()).hexdigest()[:10]


def pack(c, people, state, keys, to, most_minutes):
    """Writes the takes in pieces of at most 20 seconds, under codes instead of names. Returns the rows of the pieces, and the
    takes that have no pause to cut in. The last door before the machine: it asks again whether each take may leave."""
    rows, whole, total = [], [], 0
    if set(keys) - set(rules.to_send({k: state["takes"][k] for k in keys}, people, set(), date.today())):
        raise machine.Stop("a take that must stay on this Mac was about to be packed; nothing was sent")
    (to / "wav").mkdir(parents=True)
    start = rules.sessions(state["takes"])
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
            i = f"{t['person']}-{coded(k)}" + (f"_c{n}" if len(plan) > 1 else "")
            write(to / "wav" / f"{i}.wav", x[int(a * 16000):int(b * 16000)])
            rows.append({"id": i, "person": t["person"], "half": "learn", "audio_path": str(path), "offset": round(a, 3), "duration": round(b - a, 3),
                         "seconds": round(b - a, 3), "take": k, "ses": f"{t['person']}-s{coded(t['person'], int(start[k]))}"})
    (to / "pieces.jsonl").write_text("".join(json.dumps({"id": r["id"], "seconds": r["seconds"]}) + "\n" for r in rows))
    (to / "names.json").write_text(json.dumps(names(), ensure_ascii=False), encoding="utf-8")
    return rows, whole


def for_small(c, state, rows, to):
    """What the small teachers need: who writes which language, their weights, and the language of every piece as far as Ramble's text tells it.
    They know no word list, so that stays here."""
    (to / "names.json").unlink()
    who = {lang: t["name"] for lang, t in ((lang, rules.teacher(lang, c)) for lang in ("ru", "en")) if t.get("small")}
    lang = {k: "" if t["lang"] == "?" else side(t) for k, t in ((r["take"], state["takes"][r["take"]]) for r in rows)}
    (to / "small.json").write_text(json.dumps({"teachers": who, "weights": {n: c["server"]["small"]["weights"][n] for n in who.values()},
                                               "lang": {r["id"]: lang[r["take"]] for r in rows}}))


def names():
    """The owner's word list from Ramble's settings. None if there is none, and none in a trial: the list is private too."""
    app = os.environ.get("TEACH_DEFAULTS") or ("is.waiwai.dictation" if HOME == USUAL else "")
    if not app:
        return []
    r = subprocess.run(["/usr/bin/defaults", "export", app, "-"], capture_output=True)
    try:
        return rules.terms(json.loads(plistlib.loads(r.stdout)["replacements"])["items"])
    except Exception:       # no app, no list, another shape: the teacher then works without it
        return []


# --- lessons ------------------------------------------------------------------------------------------------------------


def lessons(rows, texts, terms, teacher, version, day):
    """Believed texts become lessons. Returns them and the count of dropped pieces by reason. A text may say itself which teacher wrote it."""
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
        if clean and not rules.only_leaves_out(spoken, clean):
            clean = ""
            drops["clean text not used (it changed words)"] += 1
        text, clean = (rules.with_names(a, t.get(b) or "", terms) for a, b in ((spoken, "spoken_named"), (clean, "clean_named")))
        by = t.get("by") or teacher
        out.append({**r, "lang": rules.language(text), "text": rules.to_alphabet(text), "clean": rules.to_alphabet(clean), "label_teachers": [by],
                    "teacher_model": by, "teacher_version": version[by] if isinstance(version, dict) else version, "date": day})
    return out, drops


def side(take):
    """Folder takes have no text of Ramble until they are taught."""
    return take.get("side", "ru")


def listen(run, files):
    """Texts from a model on this Mac for recordings of at most 20 seconds, by number of the file. `run` is a program that takes a list of
    files as its last argument and prints a line {"n" or "file", "text"} for each. It gets no network. Nothing if it fails."""
    with tempfile.NamedTemporaryFile("w", suffix=".lst", encoding="utf-8", dir=HOME / "tmp") as f:
        f.write("".join(f"{p}\n" for p in files))
        f.flush()
        r = subprocess.run(["/usr/bin/sandbox-exec", "-p", SEALED, "/usr/bin/nice", "-n", "15", *(os.path.expanduser(a) for a in run), f.name],
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
    number, out = {str(p): n for n, p in enumerate(files)}, {}
    for line in r.stdout.splitlines() if r.returncode == 0 else ():
        try:
            row = json.loads(line)
            if isinstance(row.get("text"), str) and not row.get("error"):
                out[row["n"] if "n" in row else number[row["file"]]] = row["text"].strip()
        except (ValueError, KeyError, AttributeError):
            continue
    return out


def judge(c, state, dry=False):
    """Independent texts for the test-only takes, made here: no test-only take ever leaves this Mac. Kept in judged/, gone with the take."""
    HOME.joinpath("tmp").mkdir(parents=True, exist_ok=True)
    for lang in ("ru", "en"):
        j = rules.judge(lang, c)
        if not j:
            continue
        had = load(f"judged/{lang}.json", {})
        if had.get("name") != j["name"]:        # another judge starts anew
            had = {"name": j["name"], "texts": {}}
        todo = [k for k, t in state["takes"].items() if rules.place(t) == "test" and side(t) == lang and k not in had["texts"]]
        if dry or not todo:
            say(f"{j['name']} has {len(todo)} test-only takes to hear ({minutes(state['takes'][k] for k in todo):.1f} min)")
            continue
        begin, files, whose = time.time(), [], []
        with tempfile.TemporaryDirectory(dir=HOME / "tmp") as d:
            for k in todo:
                x = samples(sound(c, k, state["takes"][k]))
                for a, b in rules.pieces(len(x) / 16000, loudness(x) if len(x) > 320000 else []):
                    files.append(Path(d) / f"{len(files)}.wav")
                    whose.append(k)
                    write(files[-1], x[int(a * 16000):int(b * 16000)])
            texts = listen(j["run"], files)
        for k in dict.fromkeys(whose):
            mine = [texts.get(n) for n, kk in enumerate(whose) if kk == k]
            if None not in mine:        # half a text would look like many missing words
                had["texts"][k] = " ".join(mine)
        save(f"judged/{lang}.json", had)
        say(f"{j['name']} wrote {sum(k in had['texts'] for k in todo)} of {len(todo)} test-only takes, {minutes(state['takes'][k] for k in todo):.1f} min "
            f"in {(time.time() - begin) / 60:.1f} min, on this Mac")


def scores(c, state):
    """What Ramble itself wrote for the test-only takes, on the day, against the independent texts. Counts only."""
    out, ramble = [], {}
    for lang in ("ru", "en"):
        j, had = rules.judge(lang, c), load(f"judged/{lang}.json", {})
        if not j or had.get("name") != j["name"]:
            continue
        ramble = ramble or {r["id"]: r.get("text") for r in json.loads((c["history"] / "history.json").read_text(encoding="utf-8"))}
        pairs = [rules.wrong(ramble[k], text) for k, text in had["texts"].items() if k in ramble and rules.place(state["takes"].get(k, {"list": "", "verdict": ""})) == "test"]
        n = sum(b for _, b in pairs)
        if n:
            out.append(f"{LANG[lang]} as Ramble wrote it then, " + rules.score_line(None, 100 * sum(a for a, _ in pairs) / n, j["name"]) + f" ({len(pairs)} takes, {n} words)")
    return out or [rules.score_line(None, None, None)]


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


def bring_in(c, people, state, folder, dry):
    """Texts our teachers wrote for the same takes elsewhere become lessons, so nobody pays for them twice. `folder` holds takes.jsonl (id, half,
    duration), learn-cut.jsonl (id, offset, duration), key.tsv (id, name of the file) and label/<family of the teacher>-learn.jsonl (id, text)."""
    unread, today = refresh(c, people, state), date.today()
    try:
        read = lambda name: [json.loads(line) for line in (folder / name).read_text(encoding="utf-8").splitlines() if line]
        who = {lang: rules.teacher(lang, c) for lang in ("ru", "en")}
        label = {t["name"]: (folder / f"label/{rules.stem(t['name'])}-learn.jsonl").read_bytes() for t in who.values() if t["place"] == "server"}
        wrote = {name: {r["id"]: {"spoken": r["text"], "by": name} for r in map(json.loads, raw.decode().splitlines())} for name, raw in label.items()}
        theirs = {r["id"]: r for r in read("takes.jsonl")}
        files = {i: Path(f).name for i, f in (line.split("\t")[:2] for line in (folder / "key.tsv").read_text(encoding="utf-8").splitlines() if line)}
        cut = [(r["id"], re.sub(r"_c\d+$", "", r["id"]), float(r["offset"]), float(r["duration"])) for r in read("learn-cut.jsonl")]
        if {i for ts in wrote.values() for i in ts} - {i for i, *_ in cut} or any(theirs[base]["half"] != "learn" for _, base, *_ in cut):
            raise machine.Stop("the texts and the pieces do not belong together, or a test take is among them; nothing was taken in")
        ours = {t["file"]: k for k, t in state["takes"].items() if t["from"] == "history"}
        old_test = {f for f, lst in old_lists(c["old_lists"]).items() if lst == "test"}
        free = set(rules.to_send({k: {**t, "elsewhere": False} for k, t in state["takes"].items()}, people, set(), today))
        texts, rows, left, seen = {}, [], Counter(), {}
        for i, base, a, long in cut:
            k = ours.get(files[base])
            t = state["takes"].get(k)
            if files[base] in old_test or (t and t["list"] == "test"):
                raise machine.Stop("a test-only take is among the texts; nothing was taken in")
            if not t or k not in free:
                left["deleted in Ramble" if not t else "taught already" if t.get("lesson") else "must stay as it is"] += 1
            elif who[side(t)]["place"] != "server":
                left["another teacher writes this language"] += 1
            elif abs(t["seconds"] - theirs[base]["duration"]) > .1 or a < 0 or not 0 < long <= 20.1 or a + long > t["seconds"] + .1:
                raise machine.Stop("a piece does not fit its take; nothing was taken in")
            else:
                n = seen[k] = seen.get(k, -1) + 1
                ident = f"{t['person']}-{hashlib.sha256(k.encode()).hexdigest()[:10]}_c{n}"
                rows.append({"id": ident, "person": t["person"], "half": "learn", "audio_path": str(sound(c, k, t)), "offset": round(a, 3), "duration": round(long, 3),
                             "seconds": round(long, 3), "take": k})
                if i in wrote[who[side(t)]["name"]]:
                    texts[ident] = wrote[who[side(t)]["name"]][i]
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise machine.Stop(f"the texts could not be read ({type(e).__name__}); nothing was taken in") from None
    made, drops = lessons(rows, texts, [], "", {name: "import-" + hashlib.sha256(raw).hexdigest()[:12] for name, raw in label.items()}, today.isoformat())
    if not dry:
        keep_lessons(state, rows, made, texts, today.isoformat())
        save("state.json", state)
    counts = ", ".join(f"{k} {n}" for k, n in (drops + left).items()) or "none"
    say(f"{'Would take in' if dry else 'Taken in'}: {len(made)} pieces of {len({r['take'] for r in made})} takes, {sum(r['duration'] for r in made) / 60:.1f} min. Not used: {counts}")
    status(c, people, state, unread)


# --- commands -----------------------------------------------------------------------------------------------------------


def minutes(ts):
    return sum(t["seconds"] for t in ts) / 60


def refresh(c, people, state):
    unread, gone = collect(c, people, state)
    save("state.json", state)
    check_voices(c, people, state)
    divide(c, people, state)
    save("state.json", state)
    if gone:
        say(f"Deleted in Ramble since last time: {gone} takes, their lessons are gone too")
    return unread


def not_read(unread):
    for what, n in dict(unread).items():
        say(f"Not read: {n} {what}")


def status(c, people, state, unread):
    today, takes = date.today(), list(state["takes"].values())
    say(f"Ramble teaching, {today:%d %B %Y}. Minutes:")
    say(f"{'':32}{'waiting':>9}{'taught':>9}{'dropped':>9}{'test only':>11}")
    for code, p in people.items():
        mine = [t for t in takes if t["person"] == code and not rules.held(t, people, today)]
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
                + ("" if code in known_voices(people) else "; the check needs at least 3 recordings and a minute of this person alone"))
    new = [p["name"] for code, p in people.items() if code not in known_voices(people)]
    if new:
        say(f"Voice not known yet: {', '.join(new)}. Put 3 recordings of this person alone, a minute in all, in the folder with the name.")
    waits, used = {}, []
    for k, t in state["takes"].items():
        if rules.second_voice(t):
            why = "for tests only" if t.get("half", t["list"]) == "test" else rules.why_waits(t.get("heard"), people, today)
            waits.setdefault(why, []).append(t) if why else used.append(k)
    for why, n in waits.items():
        say(f"Waiting on this Mac, a second voice: {len(n)} takes ({minutes(n):.1f} min), {why}")
    if used:
        say(f"Together: {len(used)} recordings ({minutes(state['takes'][k] for k in used):.1f} min). Used are the parts where one person speaks, "
            f"{minutes(state['takes'][k] for k in parts_of(state['takes'], used)):.1f} min. The rest stays on this Mac")
    n = [t for t in takes if rules.place(t) == "elsewhere"]
    if n:
        say(f"Waiting, their texts are already written elsewhere: {len(n)} takes ({minutes(n):.1f} min). They are not sent again")
    for w, words in (("too short", "too short to tell whose voice it is"), ("left out", "left out on 22 December")):
        n = [t for t in takes if rules.place(t) == w]
        if n:
            say(f"Staying on this Mac: {len(n)} takes ({minutes(n):.1f} min), {words}")
    not_read(unread)
    ru, en = (f"{t['name'].split('/')[-1] or 'not named yet'} on {'the server' if t['place'] == 'server' else 'this Mac'}" for t in (rules.teacher(lang, c) for lang in ("ru", "en")))
    nightly()
    say(f"Teacher: {ru}" if ru == en else f"Teachers: Russian {ru}, English {en}")
    book = load("money.json", [])
    say(f"Money: ${rules.month(book, today):.2f} of ${c['limits']['month']:.2f} this month, runs so far: {len(book)}"
        + (f"; the disk of the stopped machine is about ${machine.disk(c['server']):.2f} a month more" if book else ""))
    for line in scores(c, state):
        say("Scores: " + line)
    for line in newest(c, people):
        say(line)


def run(c, people, state, dry):
    unread, today = refresh(c, people, state), date.today()
    never = {k for k, t in state["takes"].items() if t["file"] in {f for f, lst in old_lists(c["old_lists"]).items() if lst == "test"}}
    if dry:
        status(c, people, state, unread)
        say("\nDry run:")
    else:
        not_read(unread)
    judge(c, state, dry)
    groups = {}
    for k in rules.to_send(state["takes"], people, never, today):
        t = rules.teacher(side(state["takes"][k]), c)
        groups.setdefault((t["place"], "small" if t.get("small") else t["name"]), (t, []))[1].append(k)
    if not any(place == "server" for place, _ in groups) and any(rules.teacher(lang, c)["place"] == "server" for lang in ("ru", "en")):
        groups["server", ""] = {"place": "server"}, []
    for _, (t, keys) in sorted(groups.items(), key=lambda g: g[0]):      # this Mac first, it costs nothing
        teach(c, people, state, keys, t, dry, today)
    if not dry:
        examine(c, people)


def teach(c, people, state, keys, teacher, dry, today):
    """One teacher writes the texts of these takes, on a rented machine or on this Mac."""
    here, ready = teacher["place"] == "mac", minutes(state["takes"][k] for k in keys)
    say((f"New teaching sound for {teacher['name']} on this Mac" if here else "New teaching sound that may be sent")
        + f": {ready:.1f} min in {len(keys)} takes; a run starts from {rules.MIN_MINUTES}")
    if ready < rules.MIN_MINUTES:
        return
    if not dry and not here:
        server = machine.small(c["server"]) if teacher.get("small") else c["server"]
        machine.ready(server)
    HOME.joinpath("tmp").mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=HOME / "tmp") as d:
        to = Path(d) / "pack"
        rows, whole = pack(c, people, state, keys, to, c["server"].get("most_minutes", 120))
        terms = [] if teacher.get("small") else json.loads((to / "names.json").read_text(encoding="utf-8"))
        if teacher.get("small"):
            for_small(c, state, rows, to)
        say(f"Packed: {len(rows)} pieces, {sum(r['seconds'] for r in rows) / 60:.1f} min, {sum(f.stat().st_size for f in to.rglob('*.wav')) / 1e6:.0f} MB, {len(terms)} names in the word list")
        for k in whole:
            state["takes"][k]["dropped"] = today.isoformat()        # half a minute of speech with no pause to cut in
        if not rows:
            save("state.json", state)
            return
        if dry:
            say("Not asked: this is a dry run" if here else "Not sent: this is a dry run, no machine was asked for")
            return
        if here:
            got = listen(teacher["run"], [to / "wav" / f"{r['id']}.wav" for r in rows])
            texts = {r["id"]: {"spoken": got[n]} for n, r in enumerate(rows) if n in got}
            made, drops = lessons(rows, texts, [], teacher["name"], "on this Mac", today.isoformat())
            keep_lessons(state, rows, made, texts, today.isoformat())
            save("state.json", state)
            say(told(made, drops))
            return
        book = load("money.json", [])
        subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])      # the Mac stays awake until this program ends

        def then(texts, version):
            made, drops = lessons(rows, texts, terms, c["server"]["teacher"], version, today.isoformat())
            keep_lessons(state, rows, made, texts, today.isoformat())
            save("state.json", state)
            book[-1]["lessons"], book[-1]["drops"] = len(made), dict(drops)
            save("money.json", book)
            say(told(made, drops))
            yield from trainings(c, people, state, sorted({r["person"] for r in made}), Path(d), today)
        machine.texts(server, c["limits"], to, book, lambda: save("money.json", book), today, then, say)


def told(made, drops):
    return f"Lessons: {len(made)} pieces, {sum(r['duration'] for r in made) / 60:.1f} min. Dropped or changed: " + (", ".join(f"{k} {n}" for k, n in drops.items()) or "none")


def hand_over(c, people, state, person, to):
    """What a training gets: one person's newest hour of lessons as learn.jsonl and wav/, with codes for person, take and sitting.
    Under 15 minutes nothing is written: from 5 minutes a model can start to repeat itself. No sitting that holds a test-only take teaches."""
    rows = [r for f in sorted((HOME / "lessons").glob("*.jsonl")) for r in map(json.loads, f.read_text(encoding="utf-8").splitlines()) if r["person"] == person]
    takes, total, start = {}, 0, rules.sessions(state["takes"])
    tested = {start[k] for k, t in state["takes"].items() if t["person"] == person and t.get("half", t["list"]) == "test"}
    for r in rows:
        t = state["takes"].get(r["take"], {})
        if rules.place(t) == "taught" and start[r["take"]] not in tested and rules.may_leave(t["verdict"], people.get(person), date.today())[0] and not rules.held(t, people, date.today()):
            takes.setdefault(r["take"], []).append(r)
    kept = []
    for k in sorted(takes, key=lambda k: -state["takes"][k]["date"]):
        seconds = sum(r["duration"] for r in takes[k])
        if total + seconds > rules.MOST_LESSONS * 60:
            break
        total += seconds
        kept.insert(0, k)
    if total < rules.LEAST_LESSONS * 60:
        raise machine.Stop(f"{total / 60:.1f} minutes of lessons, {rules.LEAST_LESSONS} are needed")
    (to / "wav").mkdir(parents=True)
    out = []
    for k in kept:
        x = samples(takes[k][0]["audio_path"])
        for r in takes[k]:
            write(to / "wav" / f"{r['id']}.wav", x[int(r["offset"] * 16000):int((r["offset"] + r["duration"]) * 16000)])
            out.append({"id": r["id"], "take": f"{person}-{coded(k)}", "ses": r["ses"], "audio": f"wav/{r['id']}.wav", "duration": r["duration"], "lang": r["lang"], "text": r["text"], "by": r["teacher_model"]})
    (to / "learn.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in out), encoding="utf-8")
    return f"Lessons of {person}: {total / 60:.1f} min, {len(out)} pieces, {len({r['ses'] for r in out})} sittings"


def trainings(c, people, state, persons, d, today):
    """Gives one folder of lessons for each of these people and keeps what the machine made of it as a candidate. machine.py trains between the two."""
    if not c["server"].get("training"):
        say("No training: config.json names no place for it")
        return
    for person in persons:
        to = d / f"train-{person}"
        try:
            say(hand_over(c, people, state, person, to))
        except machine.Stop as e:
            say(f"No training for {people[person]['name']}: {e}")
            continue
        yield to
        if (to / "out").exists():
            rows, name = [json.loads(x) for x in (to / "learn.jsonl").read_text(encoding="utf-8").splitlines()], f"{today.isoformat()}-{person}"
            shutil.rmtree(HOME / "candidates" / name, ignore_errors=True)
            shutil.copytree(to / "out", HOME / "candidates" / name)
            save(f"candidates/{name}/candidate.json", {"person": person, "teachers": sorted({r["by"] for r in rows}), "date": today.isoformat(),
                                                       "minutes": round(sum(r["duration"] for r in rows) / 60, 1), "lessons": len(rows)})
            say(f"A candidate for {people[person]['name']} is on the Mac. It is not in the app; its checks come next")


def calm():
    """Why the Mac is better left alone now; empty when it is on mains power and nobody has touched it for ten minutes."""
    ask = lambda *a: subprocess.run(a, stdin=subprocess.DEVNULL, capture_output=True, text=True).stdout
    if "AC Power" not in ask("/usr/bin/pmset", "-g", "ps"):
        return "the Mac is not on mains power"
    idle = re.search(r'"HIDIdleTime" = (\d+)', ask("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-d", "4"))
    return "" if idle and int(idle[1]) > 600e9 else "somebody is using the Mac"


def candidates():
    """The newest candidate of each person: (folder, candidate.json, verdict.json or nothing)."""
    out = {}
    for f in sorted((HOME / "candidates").glob("*/candidate.json")):
        who, v = json.loads(f.read_text(encoding="utf-8")), f.parent / "verdict.json"
        out[who["person"]] = f.parent, who, json.loads(v.read_text(encoding="utf-8")) if v.exists() else {}
    return out


def examine(c, people):
    """The checks of the newest candidates, on this Mac while nobody needs it. What was read is kept, so an interrupted check goes on another night.
    The strength is the largest one that passes all public rules. Then the person's own takes are read, one candidate a week."""
    for person, (f, who, verdict) in candidates().items():
        if not c.get("check") or verdict.get("done"):
            continue
        say(f"Checking the candidate of {who['date']} for {people[person]['name']}")
        for strength in rules.STRENGTHS:
            why = calm()
            if why:
                say(f"Not now, {why}. It goes on another night")
                break
            book = HOME / "own-scored.jsonl"
            week = (date.today() - timedelta(days=7)).isoformat()
            often = book.exists() and any(r["person"] == person and r["time"] > week for r in map(json.loads, book.read_text(encoding="utf-8").splitlines()))
            r = subprocess.run(["/usr/bin/nice", "-n", "15", sys.executable, str(HERE / "check.py"), f.name, str(strength), *(["--public"] if often or c["check"].get("public only") else [])],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True, env={**os.environ, "TEACH_HOME": str(HOME), "TEACH_CALM": "1"})
            say((r.stdout + r.stderr).strip())
            verdict = candidates()[person][2]
            if verdict.get("strength") != strength or not verdict["failed"] or verdict["done"]:
                break           # cut off, or passed, or read on the own takes, which happens once


def in_use(c):
    """What the note beside the versions says; nothing when there is none, or when it can't be read: then Ramble uses none of them either."""
    try:
        note = json.loads((c["models"] / "Personal/voice.json").read_text(encoding="utf-8"))
        return note if isinstance(note, dict) else {}
    except (OSError, ValueError):
        return {}


def newest(c, people):
    used = in_use(c).get("candidate")
    for person, (f, who, v) in candidates().items():
        what = f"Newest candidate, {people[person]['name']}, {who['date']}: trained on {who['minutes']:.0f} min, "
        if not v:
            yield what + "not checked yet"
        elif v["failed"]:
            yield what + ("failed" if v["done"] else "failed so far") + f" at strength {v['strength']:g}: {', '.join(v['failed'])}"
        else:
            yield what + f"passed at strength {v['strength']:g}" + (", but only with Voice Lock off" if v["lock off only"] else "") + f", read as far as {v['read']}. " + ("Ramble has it, with a switch in Settings" if used == f.name else "It is not in the app")


def whole(path):
    """SHA-256 of a large file."""
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while part := f.read(1 << 22):
            h.update(part)
    return h.hexdigest()


def use(c, people, name):
    """A folder of its own for the new model file and then, in one step, the note that names it: `PersonalModel` in the app reads both. A running
    Ramble may still use the version before, so that one stays for a week after another took its place. The app's own model is only read."""
    f, parts = HOME / "candidates" / Path(name).name, ("s1.f16", "s2.f16", "s3.f16")
    try:
        who, v = (json.loads((f / x).read_text(encoding="utf-8")) for x in ("candidate.json", "verdict.json"))
    except FileNotFoundError:
        raise machine.Stop("there is no checked candidate of this name") from None
    if not people.get(who["person"], {}).get("owner"):
        raise machine.Stop("Ramble on this Mac gets the version of its owner only")
    if v["failed"] or v["lock off only"] or v["read"] != "the person's own takes":
        raise machine.Stop("Ramble gets only a candidate that passed every rule, with Voice Lock on and on the person's own takes")
    model, to, before = Path(c["check"]["model"]).expanduser(), c["models"] / "Personal", str(in_use(c).get("sha256", ""))[:12]
    base = whole(model)
    if v.get("model") != base:
        raise machine.Stop("this candidate was checked with another speech model than the one here now, so it has to be checked again")
    to.mkdir(parents=True, exist_ok=True)
    for cut_off in to.glob(".new-*"):
        shutil.rmtree(cut_off)
    with tempfile.TemporaryDirectory(dir=to, prefix=".new-") as d:
        new = Path(d) / "voice.gguf"
        fold.fold(str(model), str(new), v["strength"], [f / x for x in parts])
        code, size = whole(new), new.stat().st_size
        (to / code[:12]).mkdir(exist_ok=True)
        os.replace(new, to / code[:12] / "voice.gguf")
        (Path(d) / "voice.json").write_text(json.dumps({"base": base, "sha256": code, "byteCount": size, "candidate": f.name}, indent=1) + "\n", encoding="utf-8")
        os.replace(Path(d) / "voice.json", to / "voice.json")
    versions = {x.name: x for x in to.iterdir() if re.fullmatch("[0-9a-f]{12}", x.name)}
    if before != code[:12] and before in versions:
        os.utime(versions[before])          # its week begins now
    for name, old in versions.items():
        if name != code[:12] and old.stat().st_mtime < time.time() - 7 * 86400:
            shutil.rmtree(old)
    say("Ramble has it now. The switch is in Settings, under About, beside the speech model: Your voice")


def setup(c, people):
    for who in [p["name"] for p in people.values()] + [TOGETHER]:
        (c["folder"] / who).mkdir(parents=True, exist_ok=True)
    app = HOME / "app"
    if HERE != app:
        app.mkdir(parents=True, exist_ok=True)
        for f in ("teach.py", "rules.py", "machine.py", "check.py", "fold.py", "server/run.sh", "server/ask.py", "server/small.py", "server/train.sh", "server/learn.py", "judges/gigaam.py", "judges/whisper.py"):
            (app / f).parent.mkdir(exist_ok=True)
            shutil.copyfile(HERE / f, app / f)
    save("teach", f'#!/bin/sh\nexec /usr/bin/python3 "{app}/teach.py" "$@"\n')
    os.chmod(HOME / "teach", 0o700)
    say("Folders and program are in place.")
    if HOME == USUAL and not (HOME / "off").exists():
        daily(True)
    nightly()


def launchctl(*args):
    return subprocess.run([LAUNCHCTL, *map(str, args)], stdin=subprocess.DEVNULL, capture_output=True).returncode == 0


def daily(on):
    """Switches the daily run on or off. It is a job of this user, not of the system. Nobody calls this while a run is going: the lock is taken."""
    if HOME != USUAL:
        raise machine.Stop("only the usual home has a daily run")
    me, f = f"gui/{os.getuid()}", AGENTS / f"{LABEL}.plist"
    launchctl("bootout", f"{me}/{LABEL}")           # the one before, wherever it was loaded from
    (HOME / f.name).unlink(missing_ok=True)         # where it lay until 23 December 2026
    if not on:
        f.unlink(missing_ok=True)
        save("off", "")
        return
    save(f, plistlib.dumps({
        "Label": LABEL, "ProgramArguments": ["/usr/bin/python3", str(HOME / "app/teach.py"), "run"], "StartCalendarInterval": {"Hour": 4, "Minute": 30},
        "ProcessType": "Background", "LowPriorityIO": True, "Nice": 15, "StandardOutPath": str(HOME / "log.txt"), "StandardErrorPath": str(HOME / "log.txt"),
        "EnvironmentVariables": {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}}).decode())
    (HOME / "off").unlink(missing_ok=True)
    if not any(launchctl("bootstrap", me, f) or time.sleep(1) for _ in range(5)):       # the one before may need a moment to go
        raise machine.Stop("macOS did not take the daily run")


def nightly():
    """The line about the daily run, as macOS sees it now."""
    if HOME == USUAL:
        loaded, stays = launchctl("print", f"gui/{os.getuid()}/{LABEL}"), (AGENTS / f"{LABEL}.plist").exists()
        me = "~/.openramble/teach/teach"
        say(f"Daily run: on, every night at 04:30. To switch it off: {me} off" if loaded and stays else
            f"Daily run: on, but only until this Mac restarts. To make it stay: {me} on" if loaded else f"Daily run: off. To switch it on: {me} on")


def room():
    """This tool must never be what fills the Mac's disk."""
    free = shutil.disk_usage(HOME).free / 1e9
    if free < rules.LEAST_FREE:
        raise machine.Stop(f"only {free:.1f} GB are free on this Mac, {rules.LEAST_FREE} are needed. Nothing was done")


def main(args):
    os.umask(0o077)
    dry = args[-1:] == ["--dry-run"]
    if args not in (["status"], ["run"], ["run", "--dry-run"], ["judge"], ["setup"], ["on"], ["off"]) and not (args[:1] == ["import"] and len(args) == 2 + dry or args[:1] == ["use"] and len(args) == 2 and not dry):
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
            if args[0] == "run":
                say(f"--- {datetime.now():%Y-%m-%d %H:%M}")
            shutil.rmtree(HOME / "tmp", ignore_errors=True)         # what a run left behind that was cut off
            if args[0] in ("on", "off"):
                daily(args[0] == "on")
                nightly()
                return 0
            if args[0] not in ("status", "setup"):
                room()
            c, people = settings()
            state = load("state.json", {"takes": {}})
            if args[0] == "setup":
                setup(c, people)
            elif args[0] == "status":
                status(c, people, state, refresh(c, people, state))
            elif args[0] == "judge":
                unread = refresh(c, people, state)
                judge(c, state)
                status(c, people, state, unread)
            elif args[0] == "use":
                use(c, people, args[1])
            elif args[0] == "import":
                bring_in(c, people, state, Path(args[1]).expanduser(), dry)
            else:
                run(c, people, state, dry)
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
