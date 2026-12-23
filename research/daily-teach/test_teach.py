"""The whole tool on made-up takes in a throwaway folder: a pretend History, a pretend voice check, a pretend provider and a pretend machine."""
import contextlib
import hashlib
import io
import json
import math
import os
import plistlib
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import unittest.mock
import wave
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import machine
import rules
import teach
import test_fold

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "server"))
import ask  # noqa: E402
import small  # noqa: E402

AFTER = rules.TEST_UNTIL + 3600
SECRET = "zanzibar"         # stands for a dictated word: it must never be printed

# The pretend voice check says what the sound's first sample tells it to.
VOICE = '''#!/usr/bin/python3
import array, sys, wave, struct
for i, p in enumerate(open(sys.argv[2]).read().split("\\n")[:-1]):
    w = wave.open(p); n = struct.unpack("h", w.readframes(1))[0]; s = w.getnframes() / 16000
    if n == 0 and sys.argv[3] == "scan":        # a talk: how loud each tenth of a second is says who speaks
        x = array.array("h", w.readframes(w.getnframes())); loud = [max(x[j:j + 1600]) for j in range(0, len(x), 1600)]
        who = [{8: "P1", 4: "P2", 2: "nobody we know"}.get(round(v / 1000), "both") for v in loud if v > 500]; me = sys.argv[4].split("/")[-1][:2]
        whole = .5 if len(set(who)) > 1 or "both" in who else .9 if who and who[0] == me else .1
        print(i, s, whole, round(len(who) * 1.25), *("0.0 0.0 0.5 0.0" if whole == .9 else "0.9 5.0 0.1 0.9").split()); continue
    if sys.argv[3] == "embed":
        print(i, s, *([1.0, 0.0] if n < 5 else [0.0, 1.0]), *([0.0] * 254)); continue
    print(i, s, {1: "0.9 200 0.0 0.0 0.5 0.0", 2: "0.2 200 0.9 5.0 0.1 0.9", 3: "0.9 200 0.0 2.0 0.5 0.0", 4: "skip"}.get(n, "0.9 200 0.0 0.0 0.5 0.0"))
'''
# The pretend provider keeps one machine in a file. ROOM=no: it has none to give. STUCK=yes: it never stops.
CLOUD = '''#!/usr/bin/python3
import json, os, sys
f = os.environ["CLOUD"]; a = sys.argv[1:]; d = json.load(open(f)); d["asked"].append(a[:3]); m = d["machine"]
def out(x): json.dump(d, open(f, "w")); print(json.dumps(x)); sys.exit(0)
if a[0] == "billing": out({"hourly_cost": {"general": {"total": {"cost": str(d["price"])}}}} if d["price"] else {})
if a[2] == "list": out({"items": [m] if m else []})
if a[2] in ("create", "start"):
    if d["room"] == "no": json.dump(d, open(f, "w")); sys.exit(1)
    if a[2] == "create": d["described"] = json.loads(a[3])
    d["machine"] = {"metadata": {"id": "i1", "name": "t"}, "status": {"state": "RUNNING", "network_interfaces": [{"public_ip_address": {"address": "192.0.2.1/32"}}]}}; out({})
if a[2] == "stop":
    if not d["stuck"]: m["status"]["state"] = "STOPPED"
    out({})
'''
# The pretend machine runs what it is told here, in a folder instead of its memory; run.sh is replaced by a call of the real ask.py.
SSH = '''#!/bin/bash
cmd="${@: -1}"; cmd="${cmd//\\/dev\\/shm\\/teach/$FAR}"; echo "$cmd" >> "$FAR.log"
case "$cmd" in
  bash*train.sh\ *) [ -z "$DULL" ] || exit 18; bash -c "$cmd" ;;
  *"run.sh small "*) [ -z "$BROKEN" ] || exit 14; /usr/bin/python3 "$BIN/small" "$FAR" ;;
  bash*) [ -z "$BROKEN" ] || exit 14; /usr/bin/python3 "$FAR/ask.py" "$FAR" "$WEIGHTS" "$URL" ;;
  *pkill*) PATH="$BIN:$PATH" bash -c "$cmd" | { [ -z "$DIRTY" ] || exec > /dev/null; cat; } ;;
  *) PATH="$BIN:$PATH" bash -c "$cmd" ;;
esac
'''
# The real small.py with pretend models. One hears Russian where the sound is Russian and English in Latin letters, the other one knows English alone.
SMALL = '''import json, sys
from pathlib import Path
d = Path(sys.argv[1]); sys.path.insert(0, str(d)); sys.dont_write_bytecode = True
import small
class Pretend:
    def __init__(self, name, folder): self.name = name; open(str(d) + ".models", "a").write(name + " " + folder + "\\n")
    def hear(self, sounds, lang):
        open(str(d) + ".heard", "a").write(f"{self.name} {lang} {len(sounds)}\\n")
        if self.name.startswith("cohere"): return [{"spoken": "So, um, fine.", "clean": "So, fine."} for _ in sounds]
        return [{"spoken": "Это хорошо." if lang == "ru" else "It is fine."} for _ in sounds]
sys.exit(small.main(d, Pretend))
'''
# The training code in place of learn.Class, with numbers that need no torch. The machine's Python starts learn.py with it.
PUPIL = '''import json, struct
class N(float):
    def numpy(self): return self
    def astype(self, kind): return self
    def tobytes(self): return struct.pack("<e", self) * 2048
class Class:
    def __init__(self, d, scripts): self.d = d; from voice_addon import list_form; self.form = list_form; assert (scripts / "harm.jsonl").exists()
    def public(self, minutes): return [minutes]
    def teach(self, lessons, public, seed):
        assert public == [6] and all(open(r["audio_path"], "rb").read(4) == b"RIFF" for r, _ in lessons); print("the training code says zanzibar")
        return [N(seed / 16)] * 32
    def writes(self, clips, many): return {r["id"]: f"zanzibar {sum(x[0] for x in many) / 3}" for r in clips}
'''
PYTHON = """#!/bin/bash
exec {python} -c 'import sys; sys.path[:0] = [sys.argv[1].rsplit("/", 1)[0], sys.argv[3]]; import learn, pupil; learn.Class = pupil.Class; learn.start(*sys.argv[2:])' "$@"
"""
VOICE_ADDON = '''def list_form(text, seconds): return (None, "speed") if seconds < 9 else (text, "kept")\n'''
# Like the real one, it also stops the shell that called it, if the pattern is found in that shell's own command.
PKILL = '#!/bin/bash\nif ps -o command= -p $PPID | grep -q -- "$2"; then kill -9 $PPID; fi\n'
# A new machine answers before its first set-up is over. Its timer runs only after that.
FIRST = '#!/bin/bash\ntouch "$FAR.set-up"\n'
TIMER = '#!/bin/bash\n[ -e "$FAR.set-up" ] && echo "${TIMER:-active}" || echo inactive\n'
SHASUM = '#!/bin/bash\nif [ "$1" = -c ]; then exec /usr/bin/shasum -a 256 -c "$3" > /dev/null; else exec /usr/bin/shasum -a 256; fi\n'


class Teacher(BaseHTTPRequestHandler):
    def do_POST(self):
        q = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        said = q["messages"][0]["content"][0]["text"]
        self.server.asked.append(q)
        text = self.server.say(said)
        body = json.dumps({"choices": [{"message": {"content": text}, "finish_reason": self.server.end}]}).encode()
        self.send_response(200), self.end_headers(), self.wfile.write(body)

    def log_message(self, *a):
        pass


TONE = struct.pack("16000h", *(int(8000 * math.sin(i / 7)) for i in range(16000)))


class Quiet(ThreadingHTTPServer):
    request_queue_size = 64
    daemon_threads = True


def sound(path, seconds, voice=1, gap=12):
    """A tone with a second of silence every `gap` seconds. Its first sample names the voice."""
    n = int(seconds * 16000)
    x = b"".join(bytes(32000) if gap and s % gap == gap - 1 else TONE for s in range(int(seconds) + 1))[:2 * n]
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000), w.writeframes(struct.pack("h", voice) + x[2:])


def talk(path, who):
    """A recording with several people, a letter for a second: a and b are people we know, c is not, x is both at once, a space is silence."""
    path.parent.mkdir(parents=True, exist_ok=True)
    loud = {"a": 8000, "b": 4000, "c": 2000, "x": 6000, " ": 0}
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000)
        w.writeframes(b"".join(struct.pack("16000h", *(int(loud[c] * math.sin(i / 7)) for i in range(16000))) for c in who))


class Whole(unittest.TestCase):
    def setUp(self):
        self.d = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.d)
        teach.HOME = self.d / "teach"
        self.addCleanup(setattr, rules, "MIN_MINUTES", rules.MIN_MINUTES)
        rules.MIN_MINUTES = 4       # half an hour of made-up sound in every test would take long
        (self.d / "bin").mkdir()
        for name, text in (("voice", VOICE), ("cloud", CLOUD), ("small", SMALL), ("ssh", SSH), ("sha256sum", SHASUM), ("pkill", PKILL), ("cloud-init", FIRST), ("systemctl", TIMER)):
            (self.d / "bin" / name).write_text(text)
            (self.d / "bin" / name).chmod(stat.S_IRWXU)
        (self.d / "weights").mkdir()
        (self.d / "weights/config.json").write_text("{}")
        (self.d / "model").write_text("x")
        self.cloud(price=.75, room="yes", stuck=False, machine=None, asked=[])
        self.server = Quiet(("127.0.0.1", 0), Teacher)
        self.server.asked, self.server.end, self.server.say = [], "stop", lambda q: f"So {SECRET}, this is, um, it." if "verbatim" in q else f"So {SECRET}, this is it."
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        env = {"CLOUD": str(self.d / "cloud.json"), "FAR": str(self.d / "far"), "BIN": str(self.d / "bin"), "WEIGHTS": str(self.d / "weights"),
               "URL": f"http://127.0.0.1:{self.server.server_port}/", "TEACH_DEFAULTS": "is.waiwai.no-such-app"}
        os.environ.update(env)
        self.addCleanup(lambda: [os.environ.pop(k, None) for k in [*env, "TIMER", "BROKEN", "DIRTY", "DULL"]])
        teach.save("people.json", [{"code": "P1", "name": "Owner", "owner": True, "own_yes": "2026-12-22"},
                                   {"code": "P2", "name": "Friend", "agreement_signed": "", "abroad_notice_filed": ""}])
        one = {"platform": "card", "preset": "small", "name": "t"}
        self.config = {"history": str(self.d / "History"), "folder": str(self.d / "Teaching"), "old_lists": str(self.d / "old"), "models": str(self.d / "Models"), "voice_model": str(self.d / "model"),
                       "voice_check": str(self.d / "bin/voice"), "server": {
                           "nebius": [str(self.d / "bin/cloud")], "ssh": [str(self.d / "bin/ssh")], "project": "p", "subnet": "s", "filesystem": "f", "images": "i", "ssh_key": "k",
                           "ssh_public": "ssh-ed25519 AAAA t", "weights": "/w", "env": "/e", "teacher": "a-teacher", "wait": 0, "machines": [dict(one, spot=True), dict(one, name="u")]}}
        teach.save("config.json", self.config)
        (teach.HOME / "voices").mkdir()
        (teach.HOME / "voices/P1.f32").write_bytes(bytes(1024))
        self.records = []
        self.history()

    def cloud(self, **kw):
        f = self.d / "cloud.json"
        d = json.loads(f.read_text()) if f.exists() else {}
        f.write_text(json.dumps({**d, **kw}))
        return {**d, **kw}

    def history(self):
        (self.d / "History").mkdir(exist_ok=True)
        (self.d / "History/history.json").write_text(json.dumps(self.records))

    def take(self, name, at, seconds=60, voice=1, text=f"hello {SECRET}", gap=12):
        if not (self.d / f"History/{name}.wav").exists():
            sound(self.d / f"History/{name}.wav", seconds, voice, gap)
        self.records.append({"id": name, "audioFileName": f"{name}.wav", "date": at - teach.APPLE, "durationSeconds": seconds, "text": text, "language": "en"})

    def hour(self):
        """6 minutes in sessions that teach, 1 minute in one that only tests."""
        n, at = 0, AFTER
        while n < 6:
            if not rules.chosen_for_test("P1", at):
                self.take(f"T{n}", at)
                n += 1
            elif "test-one" not in [r["id"] for r in self.records]:
                self.take("test-one", at)
            at += 5000
        self.history()

    def teach(self, *a):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = teach.main(list(a))
        text = out.getvalue()
        self.assertNotIn(SECRET, text)
        return code, text

    def state(self):
        return teach.load("state.json", {})["takes"]

    def lessons(self):
        return [json.loads(x) for f in sorted((teach.HOME / "lessons").glob("*.jsonl")) for x in f.read_text().splitlines()]

    # --- the whole way

    def test_a_run_makes_lessons_and_leaves_nothing_behind(self):
        self.hour()
        before = {p: p.read_bytes() for p in (self.d / "History").iterdir()}
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        ls = self.lessons()
        self.assertEqual(sum(t.get("lesson") == date.today().isoformat() for t in self.state().values()), 6)
        self.assertEqual({r["take"] for r in ls}, {f"T{i}" for i in range(6)})
        r = ls[0]
        self.assertEqual({k: r[k] for k in ("person", "half", "lang", "text", "clean", "teacher_model", "label_teachers", "date")},
                         {"person": "P1", "half": "learn", "lang": "en", "text": f"So {SECRET}, this is, um, it.", "clean": f"So {SECRET}, this is it.", "teacher_model": "a-teacher",
                          "label_teachers": ["a-teacher"], "date": date.today().isoformat()})
        self.assertTrue({"id", "audio_path", "offset", "duration", "seconds", "teacher_version", "take", "ses"} <= set(r))
        self.assertTrue(all(r["duration"] <= 20 for r in ls))
        self.assertEqual(before, {p: p.read_bytes() for p in (self.d / "History").iterdir()}, "History was changed")
        self.assertFalse((self.d / "far").exists())
        self.assertEqual(list((teach.HOME / "tmp").iterdir()), [])
        self.assertEqual(self.cloud()["machine"]["status"]["state"], "STOPPED")
        self.assertIn("deleted, checked", out)
        far = (self.d / "far.log").read_text()
        self.assertNotIn("test-one", far)
        book = teach.load("money.json", [])
        self.assertEqual(len(book), 1)
        self.assertLess(book[0]["cost"], .1)
        # the same day again: everything is taught, nothing is asked for
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])

    def test_the_hand_over_is_one_persons_newest_hour_under_codes(self):
        self.hour()
        self.teach("run")
        c, people = teach.settings()
        state, (f,) = teach.load("state.json", {}), (teach.HOME / "lessons").glob("*.jsonl")
        r = json.loads(f.read_text().splitlines()[0])
        old, new = min(t["date"] for t in state["takes"].values()), max(t["date"] for t in state["takes"].values())
        with self.assertRaisesRegex(teach.machine.Stop, "6.0 minutes of lessons, 15 are needed"):
            teach.hand_over(c, people, state, "P1", self.d / "less")
        self.assertFalse((self.d / "less").exists())
        rows = []
        for n in range(80):         # one minute a take, one take an hour: only the newest 60 fit; P2 has lessons too, and one take is gone by now
            who = "P2" if n == 79 else "P1"
            if n != 78:
                state["takes"][f"T1N{n}"] = {**state["takes"][r["take"]], "person": who, "date": new + 3600 * (n + 1), "seconds": 60}
            rows += [{**r, "id": f"{who}-{n}_c{i}", "person": who, "take": f"T1N{n}", "duration": 20.0, "offset": 0.0, "ses": f"{who}-s{n}"} for i in range(3)]
        f.write_text("".join(json.dumps(x) + "\n" for x in rows))
        said = teach.hand_over(c, people, state, "P1", self.d / "over")
        got = [json.loads(x) for x in (self.d / "over/learn.jsonl").read_text().splitlines()]
        self.assertEqual([x["ses"] for x in got[::3]], [f"P1-s{n}" for n in range(18, 78)])
        self.assertEqual(set(got[0]), {"id", "take", "ses", "audio", "duration", "lang", "text", "by"})
        self.assertEqual({p.name for p in (self.d / "over/wav").iterdir()}, {x["audio"].split("/")[1] for x in got})
        self.assertNotIn("T1N", (self.d / "over/learn.jsonl").read_text())
        self.assertIn("60.0 min, 180 pieces, 60 sittings", said)
        self.assertNotIn(SECRET, said)
        people["P1"]["own_yes"] = ""        # the yes was taken back: nothing goes any more
        with self.assertRaises(teach.machine.Stop):
            teach.hand_over(c, people, state, "P1", self.d / "no")

    def trains(self, **changes):
        """The training code lies on the pretend shared disk, and 4 minutes of lessons are enough."""
        code = self.d / "code"
        (code / "env/bin").mkdir(parents=True)
        (code / "env/bin/python").write_text(PYTHON.format(python=sys.executable))
        (code / "env/bin/python").chmod(0o755)
        for f, text in (("pupil.py", PUPIL), ("voice_addon.py", VOICE_ADDON), ("env.sh", "export HF_HOME=/x\n"), ("harm.jsonl", '{"id": "moz-1"}\n')):
            (code / f).write_text(text)
        self.config["server"]["training"] = {"env": str(code / "env"), "scripts": str(code), "settings": str(code / "env.sh")}
        self.config.update(changes)
        teach.save("config.json", self.config)
        self.addCleanup(setattr, rules, "LEAST_LESSONS", rules.LEAST_LESSONS)
        rules.LEAST_LESSONS = 4
        self.hour()

    def test_the_night_teaches_and_brings_the_numbers_home(self):
        self.trains()
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        for line in ("Lessons: 30 pieces", "Lessons of P1:", "taught 30 pieces of 30", "A candidate for Owner is on the Mac. It is not in the app", "deleted, checked", "The machine is off"):
            self.assertIn(line, out)
        self.assertLess(out.index("Lessons: 30"), out.index("Lessons of P1"), "the texts are safe before the training starts")
        f = teach.HOME / "candidates" / f"{date.today().isoformat()}-P1"
        who = json.loads((f / "candidate.json").read_text())
        self.assertEqual((who["person"], who["teachers"], who["lessons"]), ("P1", ["a-teacher"], 30))
        self.assertEqual([struct.unpack("<e", (f / f"s{n}.f16").read_bytes()[-2:])[0] * 16 for n in (1, 2, 3)], [1, 2, 3])
        self.assertEqual({(f / f"s{n}.f16").stat().st_size for n in (1, 2, 3)}, {rules.NUMBERS_BYTES})
        self.assertEqual(json.loads((f / "known.jsonl").read_text()), {"id": "moz-1", "text": f"{SECRET} 0.125"})        # written with the average of the three
        self.assertEqual(stat.S_IMODE((f / "known.jsonl").stat().st_mode), 0o600)
        self.assertFalse((self.d / "far").exists())
        self.assertIn("Newest candidate, Owner", self.teach("status")[1])

    def test_a_training_that_breaks_costs_no_lesson(self):
        self.trains()
        os.environ["DULL"] = "yes"
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        self.assertIn("No candidate, it did not finish (step 18, see server/train.sh). The lessons are kept", out)
        self.assertEqual(len(self.lessons()), 30)
        self.assertIn("The machine is off", out)
        self.assertFalse((teach.HOME / "candidates").exists() or (self.d / "far").exists())

    def test_a_fault_in_the_training_code_shows_its_place_and_no_words(self):
        self.trains()
        (self.d / "code/voice_addon.py").write_text(f"def list_form(text, seconds): raise ValueError('{SECRET}')\n")
        out = self.teach("run")[1]
        self.assertIn("No candidate, it did not finish (step 18, see server/train.sh): a fault: ValueError in voice_addon.py, line 1", out)

    def test_too_few_lessons_or_no_time_train_nothing(self):
        self.trains()
        rules.LEAST_LESSONS = 15
        out = self.teach("run")[1]
        self.assertRegex(out, r"No training for Owner: 6\.0 minutes of lessons, 15 are needed")
        self.assertEqual(len(self.lessons()), 30)
        with self.assertRaisesRegex(machine.Stop, "no time was left"):
            machine.train({}, "", "", self.d, lambda: 8 * 60, print)

    def test_a_sitting_with_a_test_take_does_not_teach(self):
        self.hour()
        self.teach("run")
        state = teach.load("state.json", {})
        people = teach.settings()[1]
        self.addCleanup(setattr, rules, "LEAST_LESSONS", rules.LEAST_LESSONS)
        rules.LEAST_LESSONS = 1
        ses = lambda: {json.loads(x)["ses"] for x in (self.d / "to/learn.jsonl").read_text().splitlines()}
        teach.hand_over(None, people, state, "P1", self.d / "to")
        before = ses()
        shutil.rmtree(self.d / "to")
        first = min((k for k, t in state["takes"].items() if rules.place(t) == "taught"), key=lambda k: state["takes"][k]["date"])
        state["takes"]["another"] = {**state["takes"][first], "date": state["takes"][first]["date"] + 100, "list": "test"}
        teach.hand_over(None, people, state, "P1", self.d / "to")
        self.assertEqual(len(before - ses()), 1)

    def checks(self, **verdicts):
        """A candidate, and in place of check.py a program that gives the wanted verdict for each strength."""
        f = teach.HOME / "candidates/2026-12-23-P1"
        f.mkdir(parents=True)
        (f / "candidate.json").write_text(json.dumps({"person": "P1", "teachers": [], "date": "2026-12-23", "minutes": 41.7, "lessons": 9}))
        (self.d / "here").mkdir()
        (self.d / "here/check.py").write_text(f"""import json, os, sys
open({str(self.d / 'asked')!r}, "a").write(" ".join(sys.argv[1:]) + " " + os.environ["TEACH_CALM"] + "\\n")
v = {verdicts!r}.get("s" + sys.argv[2].replace(".", ""))
if not v: sys.exit("Stopped: somebody is using the Mac")
json.dump(dict(v, strength=float(sys.argv[2])), open({str(f / 'verdict.json')!r}, "w")); sys.exit(1 if v["failed"] else 0)""")
        self.addCleanup(setattr, teach, "HERE", teach.HERE)
        teach.HERE = self.d / "here"
        self.config["check"] = {"engine": "e"}
        teach.save("config.json", self.config)

    def asked(self):
        return [x.split()[1:-1] for x in (self.d / "asked").read_text().splitlines()] if (self.d / "asked").exists() else []

    def test_the_largest_strength_that_passes(self):
        self.checks(s10={"failed": ["cafe"], "done": False}, s075={"failed": [], "done": True, "lock off only": True, "read": "the person's own takes"})
        with unittest.mock.patch.object(teach, "calm", return_value=""):
            self.teach("run")
            self.teach("run")           # a finished check is not made again
        self.assertEqual(self.asked(), [["1.0"], ["0.75"]])
        self.assertIn("Newest candidate, Owner, 2026-12-23: trained on 42 min, passed at strength 0.75, but only with Voice Lock off, read as far as the person's own takes. It is not in the app", self.teach("status")[1])

    def passed(self, name, numbers, **changes):
        """A candidate that passed every rule, unless the changes say otherwise."""
        f = teach.HOME / "candidates" / name
        f.mkdir(parents=True)
        test_fold.model(self.d / "app.gguf")
        (f / "candidate.json").write_text(json.dumps({"person": changes.pop("person", "P1"), "teachers": [], "date": name[:10], "minutes": 41.7, "lessons": 9}))
        (f / "verdict.json").write_text(json.dumps({"strength": 1.0, "failed": [], "lock off only": [], "read": "the person's own takes", "done": True,
                                                    "model": hashlib.sha256((self.d / "app.gguf").read_bytes()).hexdigest(), **changes}))
        for x in ("s1", "s2", "s3"):
            (f / f"{x}.f16").write_bytes(struct.pack("<48e", *[numbers] * 48))
        self.config["check"] = {"engine": "e", "model": str(self.d / "app.gguf")}
        teach.save("config.json", self.config)

    def versions(self):
        return sorted(x.name for x in (self.d / "Models/Personal").iterdir())

    def gets(self, name):
        """Ramble gets this candidate; the first 12 characters of its sum."""
        self.assertIn("Ramble has it now", self.teach("use", name)[1])
        note = json.loads((self.d / "Models/Personal/voice.json").read_text())
        self.assertEqual(note["candidate"], name)
        return note["sha256"][:12]

    def older(self, version, days):
        then = time.time() - days * 86400
        os.utime(self.d / "Models/Personal" / version, (then, then))

    def test_ramble_gets_a_version_that_passed(self):
        self.passed("2026-12-23-P1", .01)
        app, first = (self.d / "app.gguf").read_bytes(), self.gets("2026-12-23-P1")
        note = json.loads((self.d / "Models/Personal/voice.json").read_text())
        new = (self.d / "Models/Personal" / first / "voice.gguf").read_bytes()
        self.assertEqual((note["base"], note["sha256"], note["byteCount"]), (hashlib.sha256(app).hexdigest(), hashlib.sha256(new).hexdigest(), len(new)))
        self.assertNotEqual(new, app)
        self.assertEqual((self.d / "app.gguf").read_bytes(), app, "the app's own model is only read")
        self.assertIn("Ramble has it, with a switch in Settings", self.teach("status")[1])

    def test_a_version_another_one_replaced_stays_for_a_week(self):
        for name, numbers in (("2026-12-23-P1", .01), ("2026-12-24-P1", .02), ("2026-12-25-P1", .03)):
            self.passed(name, numbers)
        first = self.gets("2026-12-23-P1")
        self.older(first, 30)
        second = self.gets("2026-12-24-P1")
        third = self.gets("2026-12-25-P1")
        self.assertEqual(self.versions(), sorted([first, second, third, "voice.json"]), "a running Ramble may still use the first one, however old it is")
        self.assertEqual(self.gets("2026-12-25-P1"), third)
        self.assertEqual(self.versions(), sorted([first, second, third, "voice.json"]), "the same one again takes nobody's place")
        self.older(first, 8)
        self.older(third, 30)
        self.gets("2026-12-25-P1")
        self.assertEqual(self.versions(), sorted([second, third, "voice.json"]))

    def test_a_run_that_was_cut_off_and_a_note_nobody_can_read(self):
        to = self.d / "Models/Personal"
        (to / ".new-abc").mkdir(parents=True)
        (to / ".new-abc/voice.gguf").write_bytes(b"half")
        self.passed("2026-12-23-P1", .01)
        for note in ("", "[]", '{"sha256": 5}'):
            (to / "voice.json").write_text(note)
            self.assertIn("It is not in the app", self.teach("status")[1])
            version = self.gets("2026-12-23-P1")
            self.assertEqual(self.versions(), sorted([version, "voice.json"]))

    def test_a_version_of_another_speech_model_is_not_taken(self):
        self.passed("2026-12-23-P1", .01)
        (self.d / "app.gguf").write_bytes((self.d / "app.gguf").read_bytes() + b"newer")
        self.assertIn("Stopped: this candidate was checked with another speech model", self.teach("use", "2026-12-23-P1")[1])
        self.passed("2026-12-24-P1", .01, model=None)
        self.assertIn("Stopped: this candidate was checked with another speech model", self.teach("use", "2026-12-24-P1")[1])
        self.assertFalse((self.d / "Models").exists())

    def test_ramble_gets_nothing_else(self):
        self.passed("2026-12-20-P1", .01, failed=["cafe"])
        self.passed("2026-12-21-P1", .01, **{"lock off only": ["strangers with Voice Lock"]})
        self.passed("2026-12-22-P1", .01, read="the half with the last word")
        self.passed("2026-12-23-P2", .01, person="P2")
        for name in ("2026-12-20-P1", "2026-12-21-P1", "2026-12-22-P1", "2026-12-23-P2", "2026-12-24-P1", "../candidates"):
            code, said = self.teach("use", name)
            self.assertEqual(code, 1, name)
            self.assertIn("Stopped: ", said)
        self.assertFalse((self.d / "Models").exists())

    def test_a_check_gives_way_and_goes_on_another_night(self):
        self.checks(s10={"failed": ["cafe"], "done": False})
        with unittest.mock.patch.object(teach, "calm", return_value="the Mac is not on mains power"):
            self.assertIn("Not now, the Mac is not on mains power. It goes on another night", self.teach("run")[1])
        self.assertEqual(self.asked(), [])
        with unittest.mock.patch.object(teach, "calm", return_value=""):
            self.assertIn("Stopped: somebody is using the Mac", self.teach("run")[1])
        self.assertEqual(self.asked(), [["1.0"], ["0.75"]], "cut off at 0.75, so 0.5 is not tried")
        self.assertIn("failed so far at strength 1: cafe", self.teach("status")[1])

    def test_own_takes_are_read_for_one_candidate_a_week(self):
        self.checks(s10={"failed": [], "done": True, "lock off only": False, "read": "the half with the last word"})
        teach.save("own-scored.jsonl", json.dumps({"person": "P1", "time": f"{date.today().isoformat()} 05:00"}) + "\n")
        with unittest.mock.patch.object(teach, "calm", return_value=""):
            self.teach("run")
        self.assertEqual(self.asked(), [["1.0", "--public"]])
        self.assertIn("passed at strength 1, read as far as the half with the last word", self.teach("status")[1])

    def test_when_the_mac_is_calm(self):
        for power, idle, why in (("AC Power", 700e9, ""), ("AC Power", 5e9, "somebody is using the Mac"), ("Battery Power", 700e9, "the Mac is not on mains power"), ("AC Power", None, "somebody is using the Mac")):
            say = lambda a, **kw: subprocess.CompletedProcess(a, 0, f"Now drawing from '{power}'" if "pmset" in a[0] else f'"HIDIdleTime" = {idle:.0f}' if idle else "")
            with unittest.mock.patch.object(teach.subprocess, "run", say):
                self.assertEqual(teach.calm(), why)

    def test_takes_of_one_sitting_share_its_code(self):
        self.hour()
        c, people = teach.settings()
        state = {"takes": {}}
        teach.refresh(c, people, state)
        rows, _ = teach.pack(c, people, state, rules.to_send(state["takes"], people, set(), date.today()), self.d / "pack", 60)
        start = rules.sessions(state["takes"])
        self.assertEqual(len({r["ses"] for r in rows}), len({start[r["take"]] for r in rows}))
        self.assertTrue(all(r["ses"].startswith("P1-s") and str(int(start[r["take"]])) not in r["ses"] for r in rows))

    def test_only_codes_and_seconds_go_out_with_the_sound(self):
        self.hour()
        c, people = teach.settings()
        state = {"takes": {}}
        teach.refresh(c, people, state)
        keys = rules.to_send(state["takes"], people, set(), date.today())
        rows, whole = teach.pack(c, people, state, keys, self.d / "pack", 3)
        self.assertEqual({p.name for p in (self.d / "pack").iterdir()}, {"wav", "pieces.jsonl", "names.json"})
        self.assertEqual({k for x in (self.d / "pack/pieces.jsonl").read_text().splitlines() for k in json.loads(x)}, {"id", "seconds"})
        self.assertLessEqual(sum(r["seconds"] for r in rows), 181)
        self.assertFalse(any("T1" in p.name for p in (self.d / "pack/wav").iterdir()))

    def test_a_full_disk_stops_the_night_with_one_line(self):
        self.hour()
        (teach.HOME / "tmp/cut-off").mkdir(parents=True)
        with unittest.mock.patch.object(teach.shutil, "disk_usage", return_value=unittest.mock.Mock(free=3.2e9)):
            code, out = self.teach("run")
        self.assertEqual((code, len(out.splitlines())), (1, 2), out)
        self.assertIn("Stopped: only 3.2 GB are free on this Mac, 5 are needed. Nothing was done", out)
        self.assertEqual(self.cloud()["asked"], [])
        self.assertFalse((teach.HOME / "state.json").exists() or (teach.HOME / "sound").exists() or (teach.HOME / "tmp").exists())
        with unittest.mock.patch.object(teach.shutil, "disk_usage", return_value=unittest.mock.Mock(free=3.2e9)):
            self.assertEqual(self.teach("status")[0], 0)        # looking is always allowed

    def test_dry_run_asks_nobody(self):
        self.hour()
        code, out = self.teach("run", "--dry-run")
        self.assertEqual(code, 0, out)
        self.assertIn("6.0 min in 6 takes", out)
        self.assertIn("no machine was asked for", out)
        self.assertEqual(self.cloud()["asked"], [])
        self.assertFalse((teach.HOME / "lessons").exists())
        self.assertEqual(list((teach.HOME / "tmp").iterdir()), [])

    def test_under_half_an_hour_nothing_happens(self):
        self.take("a", AFTER)
        self.history()
        self.assertEqual(self.teach("run")[0], 0)
        self.assertEqual(self.cloud()["asked"], [])

    def test_speech_with_no_pause_is_dropped_and_no_machine_is_asked_for_it(self):
        at = next(a for a in range(AFTER, AFTER + 10**6, 5000) if not rules.chosen_for_test("P1", a))
        self.take("long", at, seconds=300, gap=None)
        self.history()
        self.assertIn("Packed: 0 pieces", self.teach("run")[1])
        self.assertEqual(self.cloud()["asked"], [])
        self.assertTrue(self.state()["long"]["dropped"])

    # --- who stays

    def test_other_voices_short_takes_and_unchecked_takes_stay(self):
        at = next(a for a in range(AFTER, AFTER + 10**6, 5000) if not rules.chosen_for_test("P1", a))
        for i, voice in enumerate((1, 2, 3, 4)):
            self.take(f"v{voice}", at + i * 61, voice=voice)
        self.history()
        self.teach("status")
        c, people = teach.settings()
        self.assertEqual(rules.to_send(self.state(), people, set(), date.today()), ["v1"])
        _, out = self.teach("status")
        self.assertIn("a second voice: 2 takes (2.0 min), it is not known who the second voice is", out)
        self.assertIn("1 takes (1.0 min), too short to tell", out)

    def test_the_last_door_refuses_what_must_stay(self):
        self.hour()
        c, people = teach.settings()
        state = {"takes": {}}
        teach.refresh(c, people, state)
        good = dict(state["takes"]["T0"])
        for i, bad in enumerate([{"verdict": v} for v in ("other voice", "maybe others", "short", "little speech", "check failed", "not checked", None)]
                                + [{"list": "test"}, {"list": "together"}, {"list": "left out"}, {"person": "P2"}, {"person": ""}]):
            state["takes"]["T0"] = {**good, **bad}
            with self.assertRaises(machine.Stop, msg=bad):
                teach.pack(c, people, state, ["T1", "T0"], self.d / f"pack{i}", 120)
            self.assertFalse((self.d / f"pack{i}").exists())

    def test_no_voice_check_no_leaving(self):
        self.hour()
        (self.d / "bin/voice").write_text("#!/bin/sh\nexit 1\n")
        _, out = self.teach("run")
        self.assertIn("0.0 min in 0 takes", out)
        self.assertEqual(self.cloud()["asked"], [])
        (self.d / "model").unlink()
        self.assertIn("nothing new may leave", self.teach("run")[1])

    def test_a_friend_without_papers_is_never_sent_and_with_papers_is(self):
        for i in range(9):
            sound(self.d / f"Teaching/Friend/{i}.wav", 60 + i / 100)
            os.utime(self.d / f"Teaching/Friend/{i}.wav", (AFTER + i * 5000,) * 2)
        _, out = self.teach("run")
        self.assertIn("0.0 min in 0 takes", out)
        self.assertIn("Friend needs a signed agreement and the filed notice", self.teach("status")[1])
        self.assertTrue((teach.HOME / "voices/P2.f32").exists())
        people = teach.load("people.json", [])
        people[1]["agreement_signed"] = "2026-12-22"
        teach.save("people.json", people)
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])
        people[1]["abroad_notice_filed"] = "2026-12-22"
        teach.save("people.json", people)
        code, out = self.teach("run")
        self.assertEqual({r["person"] for r in self.lessons()}, {"P2"}, out)

    def test_two_people_together_wait(self):
        sound(self.d / "Teaching/Together/talk.wav", 60)
        at = next(a for a in range(AFTER, AFTER + 10**6, 5000) if not rules.chosen_for_test(teach.TOGETHER, a))
        os.utime(self.d / "Teaching/Together/talk.wav", (at, at))
        _, out = self.teach("run")
        self.assertIn("0.0 min in 0 takes", out)
        _, out = self.teach("status")
        self.assertIn("a second voice: 1 takes (1.0 min), it is not known who the second voice is", out)
        self.assertNotIn("talk", out)

    def together(self, who, papers=True, voices=True, at=None):
        """One recording of two people in the folder Together, on a day that teaches."""
        at = at or next(a for a in range(AFTER, AFTER + 10**6, 5000) if not rules.chosen_for_test(teach.TOGETHER, a))
        talk(self.d / "Teaching/Together/talk.wav", who)
        os.utime(self.d / "Teaching/Together/talk.wav", (at, at))
        if voices:
            (teach.HOME / "voices/P2.f32").write_bytes(bytes(1024))
        people = teach.load("people.json", [])
        people[1].update(agreement_signed="2026-12-22" * papers, abroad_notice_filed="2026-12-22" * papers)
        teach.save("people.json", people)

    def test_a_talk_of_two_becomes_parts_of_one_person_each(self):
        rules.MIN_MINUTES = .5
        self.together("aaaaa bbbbbb xxxx aaaaaaa bbbbb aaaaaa " * 2)
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        parts = {k: t for k, t in self.state().items() if t.get("of")}
        whole = next(t for t in self.state().values() if not t.get("of"))
        self.assertEqual(whole["heard"], ["P1", "P2"])
        self.assertEqual({t["person"] for t in parts.values()}, {"P1", "P2"})
        self.assertEqual({r["person"] for r in self.lessons()}, {"P1", "P2"})
        self.assertEqual({r["take"] for r in self.lessons()}, set(parts))
        for k, t in parts.items():      # no part holds a sound of anybody else
            x = teach.samples(teach.HOME / "sound" / f"{k}.wav")
            self.assertEqual({round(max(x[j:j + 1600]) / 1000) for j in range(0, len(x), 1600)} - {0}, {8 if t["person"] == "P1" else 4})
        self.assertIn("Together: 1 recordings", self.teach("status")[1])
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])      # taught once, not cut or sent again

    def test_a_talk_waits_as_a_whole_while_anyone_in_it_lacks_a_paper(self):
        rules.MIN_MINUTES = .1
        self.together("aaaaa bbbbbb aaaaaaa bbbbb aaaaaa ", papers=False)
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])
        self.assertIn("P2 needs a signed agreement", self.teach("status")[1])
        c, people = teach.settings()
        state = {"takes": self.state()}
        mine = [k for k, t in state["takes"].items() if t.get("of") and t["person"] == "P1"]
        self.assertTrue(mine)
        with self.assertRaises(machine.Stop):       # the last door holds the owner's own parts too
            teach.pack(c, people, state, mine, self.d / "pack", 120)
        self.together("aaaaa bbbbbb aaaaaaa bbbbb aaaaaa ")
        self.assertNotIn("0.0 min in 0 takes", self.teach("run")[1])

    def test_a_talk_with_a_stranger_waits_as_a_whole(self):
        rules.MIN_MINUTES = .1
        self.together("aaaaa bbbbbb ccccc aaaaaaa bbbbb ")
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])
        self.assertIn("it is not known who the second voice is", self.teach("status")[1])

    def test_a_talk_in_history_and_a_voice_that_comes_later(self):
        rules.MIN_MINUTES = .1
        at = next(a for a in range(AFTER, AFTER + 10**6, 5000) if not rules.chosen_for_test("P1", a))
        talk(self.d / "History/both.wav", "aaaaa bbbbbb aaaaaaa ")
        self.take("both", at, seconds=21)
        self.history()
        self.assertIn("0.0 min in 0 takes", self.teach("run")[1])
        self.assertIn("Voice not known yet: Friend", self.teach("status")[1])
        self.together("aaaaa bbbbbb ")
        self.teach("run")
        self.assertEqual({r["person"] for r in self.lessons() if r["take"].startswith("both+")}, {"P1", "P2"})
        self.records = []
        self.history()
        self.teach("status")
        self.assertEqual([k for k in self.state() if k.startswith("both")], [])
        self.assertEqual([r for r in self.lessons() if r["take"].startswith("both")], [])
        self.assertEqual([f for f in (teach.HOME / "sound").iterdir() if f.name.startswith("both")], [])

    def test_a_talk_kept_for_tests_is_not_cut(self):
        self.together("aaaaa bbbbbb aaaaaaa ", at=next(a for a in range(AFTER, AFTER + 10**6, 5000) if rules.chosen_for_test(teach.TOGETHER, a)))
        self.assertIn("for tests only", self.teach("status")[1])
        self.assertEqual(len(self.state()), 1)

    def test_a_voice_check_that_fails_on_a_talk_lets_nothing_out(self):
        self.together("aaaaa bbbbbb aaaaaaa ")
        (self.d / "bin/voice").write_text("#!/bin/sh\nexit 1\n")
        self.teach("status")
        self.assertEqual(len(self.state()), 1)

    # --- teachers and judges on this Mac

    def model(self, name, body='"Это {n}"'):
        """A pretend model on this Mac. It writes down which files it got and whether it could reach the network."""
        f = self.d / "bin" / name
        f.write_text("#!/usr/bin/python3\nimport json, socket, sys\n"
                     f"try: socket.create_connection(('127.0.0.1', {self.server.server_port}), 5).close(); net = 'yes'\n"
                     "except OSError: net = 'no'\nfiles = open(sys.argv[-1]).read().splitlines()\n"
                     f"open({str(self.d / (name + '.log'))!r}, 'a').write(net + ' ' + str(len(files)) + '\\n')\n"
                     f"for n, p in enumerate(files): print(json.dumps(dict(n=n, text=f{body})))\n")
        f.chmod(stat.S_IRWXU)
        return {"name": name, "run": [str(f)]}

    def log(self, name):
        f = self.d / f"{name}.log"
        return f.read_text().splitlines() if f.exists() else []

    def test_a_language_with_a_teacher_on_this_mac(self):
        self.hour()
        for n, r in enumerate(self.records):
            r["text"] = "Привет, open it" if n % 2 else "hello"
        self.history()
        rules.MIN_MINUTES = 2
        teach.save("config.json", dict(self.config, teachers={"ru": dict(self.model("small"), place="mac")}))
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        got = {(r["take"], r["teacher_model"], r["text"][:3]) for r in self.lessons()}
        sides = {k: t["side"] for k, t in self.state().items() if t["list"] == "teach"}
        self.assertEqual(set(sides.values()), {"ru", "en"})
        self.assertEqual({(k, m) for k, m, _ in got}, {(k, "small" if s == "ru" else "a-teacher") for k, s in sides.items()})
        self.assertEqual({t for _, m, t in got if m == "small"}, {"Это"})
        self.assertEqual({x.split()[0] for x in self.log("small")}, {"no"}, "a model on this Mac must not reach the network")
        self.assertEqual(len([r for r in teach.load("money.json", []) if r["minutes"]]), 1)

    def test_everything_on_this_mac_rents_nothing(self):
        self.hour()
        m = dict(self.model("small", '"So it is {n}"'), place="mac")
        teach.save("config.json", dict(self.config, server={}, teachers={"ru": m, "en": m}))
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        self.assertEqual({r["take"] for r in self.lessons()}, {f"T{n}" for n in range(6)})
        self.assertEqual((self.cloud()["asked"], teach.load("money.json", [])), ([], []))

    def test_a_judge_hears_only_test_takes_and_gives_a_score(self):
        self.hour()
        teach.save("config.json", dict(self.config, judges={"en": self.model("judge", '"hello there"')}))
        code, out = self.teach("judge")
        self.assertEqual(code, 0, out)
        self.assertIn("judge wrote 1 of 1 test-only takes, 1.0 min", out)
        had = teach.load("judged/en.json", {})
        self.assertEqual(list(had["texts"]), ["test-one"])
        self.assertIn("English as Ramble wrote it then, ", out)
        self.assertIn("of 100 words differ from judge (1 takes, ", out)
        self.assertNotIn(SECRET, out)
        self.assertEqual(self.log("judge")[0].split()[0], "no")
        self.teach("judge")
        self.assertEqual(len(self.log("judge")), 1, "heard once is enough")
        self.records = [r for r in self.records if r["id"] != "test-one"]
        self.history()
        self.assertIn("not scored", self.teach("status")[1])
        self.assertEqual(teach.load("judged/en.json", {})["texts"], {})

    def test_a_judge_that_fails_gives_no_number_and_stops_nothing(self):
        self.hour()
        (self.d / "bin/broken").write_text("#!/bin/sh\nexit 1\n")
        (self.d / "bin/broken").chmod(stat.S_IRWXU)
        teach.save("config.json", dict(self.config, judges={"en": {"name": "broken", "run": [str(self.d / "bin/broken")]}}))
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        self.assertIn("broken wrote 0 of 1", out)
        self.assertEqual(len({r["take"] for r in self.lessons()}), 6)
        self.assertIn("not scored", self.teach("status")[1])

    def test_a_judge_that_is_the_teacher_is_refused(self):
        teach.save("config.json", dict(self.config, judges={"ru": self.model("A teacher")}))
        code, out = self.teach("run")
        self.assertEqual(code, 1)
        self.assertIn("the ru judge is also the ru teacher", out)

    # --- small teachers on the server

    def small(self, **more):
        w = {"GigaAM-v4": "/g/*", "cohere-transcribe-2.0": "/c/*"}
        return dict(self.config, server=dict(self.config["server"], small={"env": "/small-env", "weights": w}), teachers={"ru": {"name": "GigaAM-v4"}, "en": {"name": "cohere-transcribe-2.0"}}, **more)

    def test_two_small_teachers_write_in_one_run(self):
        self.hour()
        for n, r in enumerate(self.records):
            r["text"] = "Привет, open it" if n % 2 else "hello"
        self.history()
        for who in ("Friend", "Owner"):     # recordings from a folder: nobody knows their language yet
            sound(self.d / f"Teaching/{who}/a.wav", 60.5)
        os.utime(self.d / "Teaching/Owner/a.wav", (next(a for a in range(AFTER + 10**6, AFTER + 2 * 10**6, 5000) if not rules.chosen_for_test("P1", a)),) * 2)
        teach.save("config.json", self.small())
        self.assertIn("Teachers: Russian GigaAM-v4 on the server, English cohere-transcribe-2.0 on the server", self.teach("status")[1])
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        sides, got = {k: t["side"] for k, t in self.state().items() if t["list"] == "teach" and t["from"] == "history"}, self.lessons()
        self.assertEqual(set(sides.values()), {"ru", "en"})
        for r in got:
            who, text, clean = ("GigaAM-v4", "Это хорошо.", "") if sides.get(r["take"]) == "ru" else ("cohere-transcribe-2.0", "So, um, fine.", "So, fine.")
            self.assertEqual((r["teacher_model"], r["label_teachers"], r["text"], r["clean"]), (who, [who], text, clean), r["take"])
        self.assertEqual({r["take"] for r in got} - set(sides), {k for k, t in self.state().items() if t["from"] == "folder" and t["person"] == "P1"})
        self.assertEqual(len({r["teacher_version"] for r in got}), 2)
        self.assertEqual((self.d / "far.models").read_text().split(), ["GigaAM-v4", "/g/*", "cohere-transcribe-2.0", "/c/*"], "each is loaded once")
        self.assertEqual(self.server.asked, [], "the big teacher was asked")
        log = (self.d / "far.log").read_text()
        self.assertIn("run.sh small /small-env /mnt/shared", log)
        self.assertFalse((self.d / "far").exists())
        self.assertIn("deleted, checked", out)
        self.assertEqual(len([r for r in teach.load("money.json", []) if r["minutes"]]), 1)
        self.assertEqual(self.cloud()["machine"]["status"]["state"], "STOPPED")

    def test_the_small_teachers_get_the_sound_its_language_and_no_word_list(self):
        self.hour()
        teach.save("config.json", self.small())
        seen = {}
        real = machine.work
        with unittest.mock.patch.object(machine, "work", lambda s, m, pack, *a: seen.update({p.name: p.read_text() if p.suffix != ".wav" else "" for p in pack.rglob("*") if p.is_file()}) or real(s, m, pack, *a)):
            self.assertEqual(self.teach("run")[0], 0)
        self.assertNotIn("names.json", seen)
        d = json.loads(seen["small.json"])
        self.assertEqual(set(d), {"teachers", "weights", "lang"})
        self.assertEqual(d["teachers"], {"ru": "GigaAM-v4", "en": "cohere-transcribe-2.0"})
        self.assertEqual(set(d["lang"].values()), {"en"})
        self.assertFalse(any(f"T{n}" in x or SECRET in x for x in seen.values() for n in range(6)))

    def test_small_teachers_without_their_places_say_so(self):
        self.hour()
        for lacks in ({"env": ""}, {"weights": {"GigaAM-v4": "/g/*", "cohere-transcribe-2.0": ""}}):
            c = self.small()
            c["server"]["small"].update(lacks)
            teach.save("config.json", c)
            code, out = self.teach("run")
            self.assertEqual((code, "not set up yet" in out), (1, True), out)
        self.assertEqual(self.cloud()["asked"], [])

    def test_small_teachers_that_break_leave_nothing_behind(self):
        self.hour()
        teach.save("config.json", self.small())
        (self.d / "bin/small").write_text(SMALL.replace("def hear(self, sounds, lang):", f"def hear(self, sounds, lang):\n        raise KeyError('{SECRET}')"))
        code, out = self.teach("run")
        self.assertEqual(code, 1)
        self.assertIn("did not finish (step 16", out)
        self.assertRegex(out, r"a fault: KeyError in small, line \d+")
        self.assertFalse((self.d / "far").exists())
        self.assertEqual(self.lessons(), [])

    # --- texts that wait elsewhere

    def test_takes_with_texts_elsewhere_wait_and_are_shown(self):
        self.hour()
        teach.save("config.json", dict(self.config, elsewhere=str(self.d / "waits.tsv")))
        code, out = self.teach("run")
        self.assertEqual((code, self.cloud()["asked"]), (1, []))
        self.assertIn("the list of texts written elsewhere could not be read", out)
        (self.d / "waits.tsv").write_text("M-0\t/some/where/History/T0.wav\nM-1\tT1.wav\n")
        _, out = self.teach("status")
        self.assertIn("Waiting, their texts are already written elsewhere: 2 takes (2.0 min)", out)
        self.assertRegex(out, r"Owner, English +4\.0 +0\.0 +0\.0 +1\.0")
        rules.MIN_MINUTES = 3
        self.assertEqual(self.teach("run")[0], 0)
        self.assertEqual({r["take"] for r in self.lessons()}, {"T2", "T3", "T4", "T5"})
        self.assertIn("written elsewhere: 2 takes", self.teach("status")[1])
        self.assertIn("Taken in: 8 pieces of 2 takes", self.teach("import", self.elsewhere())[1])
        out = self.teach("status")[1]
        self.assertNotIn("written elsewhere", out)
        self.assertRegex(out, r"Owner, English +0\.0 +6\.0 ")

    def test_an_import_takes_the_texts_of_the_teacher_of_each_language(self):
        self.hour()
        next(r for r in self.records if r["id"] == "T0")["text"] = "Привет"
        self.history()
        teach.save("config.json", self.small())
        f = Path(self.elsewhere())
        self.assertIn("could not be read", self.teach("import", str(f))[1], "texts of another teacher do not count")
        for stem, text in (("gigaam", "Это другое."), ("cohere", "This is another.")):
            (f / f"label/{stem}-learn.jsonl").write_text("".join(json.dumps({"id": f"M-{n}_c{i}", "text": text}) + "\n" for n in (0, 1) for i in range(5)))
        code, out = self.teach("import", str(f))
        self.assertIn("Taken in: 10 pieces of 2 takes", out)
        self.assertEqual({(r["take"], r["teacher_model"], r["text"]) for r in self.lessons()},
                         {("T0", "GigaAM-v4", "Это другое."), ("T1", "cohere-transcribe-2.0", "This is another.")})

    def test_an_import_leaves_out_a_language_with_another_teacher(self):
        self.hour()
        teach.save("config.json", dict(self.config, teachers={"en": dict(self.model("small"), place="mac")}))
        self.assertIn("Taken in: 0 pieces of 0 takes, 0.0 min. Not used: another teacher writes this language 10", self.teach("import", self.elsewhere())[1])

    # --- texts written elsewhere

    def elsewhere(self, half="learn", seconds=60, text=f"So {SECRET}, um, this is it."):
        """What the other work hands over for the takes T0 and T1."""
        f = self.d / "their"
        (f / "label").mkdir(parents=True, exist_ok=True)
        lines = lambda name, rows: (f / name).write_text("".join(json.dumps(r) + "\n" for r in rows))
        lines("takes.jsonl", [{"id": f"M-{n}", "half": half, "duration": seconds} for n in (0, 1)])
        lines("learn-cut.jsonl", [{"id": f"M-{n}_c{i}", "offset": 12. * i, "duration": 12.} for n in (0, 1) for i in range(5)])
        lines("label/nemotron-learn.jsonl", [{"id": f"M-{n}_c{i}", "text": text if i else ""} for n in (0, 1) for i in range(5)])
        (f / "key.tsv").write_text("M-0\t/some/where/History/T0.wav\nM-1\tT1.wav\n")
        return str(f)

    def test_texts_written_elsewhere_become_lessons_and_are_not_asked_for_again(self):
        self.hour()
        code, out = self.teach("import", self.elsewhere(), "--dry-run")
        self.assertEqual(code, 0, out)
        self.assertIn("Would take in: 8 pieces of 2 takes, 1.6 min. Not used: empty 2", out)
        self.assertEqual(self.lessons(), [])
        self.assertIn("Taken in: 8 pieces of 2 takes", self.teach("import", self.elsewhere())[1])
        r = self.lessons()[0]
        self.assertEqual((r["take"], r["person"], r["text"], r["clean"], r["offset"], r["teacher_model"], r["half"]), ("T0", "P1", f"So {SECRET}, um, this is it.", "", 12.0, "a-teacher", "learn"))
        self.assertTrue(Path(r["audio_path"]).exists() and r["teacher_version"].startswith("import-") and "was" not in r)
        self.assertIn("4.0 min in 4 takes", self.teach("run", "--dry-run")[1])
        self.assertIn("Taken in: 0 pieces of 0 takes, 0.0 min. Not used: taught already 10", self.teach("import", self.elsewhere())[1])
        self.assertEqual(len(self.lessons()), 8)
        self.assertEqual((self.cloud()["asked"], teach.load("money.json", [])), ([], []))

    def test_texts_that_do_not_fit_are_not_taken_in_at_all(self):
        self.hour()
        self.assertIn("test take", self.teach("import", self.elsewhere(half="test"))[1])
        self.assertIn("does not fit", self.teach("import", self.elsewhere(seconds=40))[1])
        f = Path(self.elsewhere())
        (f / "key.tsv").write_text("M-0\tT0.wav\nM-1\ttest-one.wav\n")
        self.assertIn("test-only take", self.teach("import", str(f))[1])
        (f / "key.tsv").write_text("M-0\tT0.wav\n")
        self.assertIn("could not be read", self.teach("import", str(f))[1])
        self.assertIn("could not be read", self.teach("import", str(self.d / "nothing"))[1])
        self.assertEqual((self.lessons(), [t for t in self.state().values() if t.get("lesson")]), ([], []))

    # --- lists

    def test_old_lists_and_the_evening_of_22_december(self):
        self.take("old-teach", rules.TEST_FROM - 9000)
        self.take("old-test", rules.TEST_FROM - 8900)
        self.take("old-none", rules.TEST_FROM - 8800)
        self.take("evening", rules.TEST_FROM + 100)
        (self.d / "old").mkdir()
        (self.d / "old/teach.tsv").write_text("old-teach.wav\ten\t60\n")
        (self.d / "old/test.tsv").write_text("old-test.wav\ten\t60\n")
        self.history()
        self.teach("status")
        self.assertEqual({k: t["list"] for k, t in self.state().items()}, {"old-teach": "teach", "old-test": "test", "old-none": "left out", "evening": "test"})

    # --- deleting

    def test_a_deleted_take_takes_its_lesson_with_it(self):
        self.hour()
        self.teach("run")
        self.records = [r for r in self.records if r["id"] != "T3"]
        self.history()
        _, out = self.teach("run")
        self.assertIn("Deleted in Ramble since last time: 1 takes", out)
        self.assertNotIn("T3", {r["take"] for r in self.lessons()})
        self.assertIn("T4", {r["take"] for r in self.lessons()})

    def test_an_unreadable_history_deletes_nothing(self):
        self.hour()
        self.teach("run")
        n = len(self.lessons())
        for bad in ("", "[{", '{"a": 1}'):
            (self.d / "History/history.json").write_text(bad)
            code, out = self.teach("run")
            self.assertEqual(code, 1)
            self.assertIn("could not be read", out)
        (self.d / "History/history.json").unlink()
        self.assertEqual(self.teach("run")[0], 1)
        self.assertEqual(len(self.lessons()), n)

    def test_a_hidden_folder_deletes_nothing_and_a_new_name_is_the_same_take(self):
        f = self.d / "Teaching/Owner/a.wav"
        sound(f, 5)
        self.teach("status")
        self.assertEqual(len(self.state()), 1)
        f.rename(f.with_name("b.wav"))
        shutil.copy(f.with_name("b.wav"), f.with_name("c.wav"))
        self.teach("status")
        self.assertEqual(len(self.state()), 1)
        (self.d / "Teaching").chmod(0)
        _, out = self.teach("status")
        _, night = self.teach("run")
        (self.d / "Teaching").chmod(0o700)
        self.assertEqual(len(self.state()), 1)
        self.assertIn("does not show it", out)
        self.assertIn("does not show it", night, "a night's run says it too, or the recordings would wait there for ever")
        f.with_name("b.wav").unlink(), f.with_name("c.wav").unlink()
        self.teach("status")
        self.assertEqual(self.state(), {})
        self.assertEqual(list((teach.HOME / "sound").iterdir()), [])

    def test_a_music_file_is_turned_into_plain_sound(self):
        sound(self.d / "x.wav", 3)
        (self.d / "Teaching/Owner").mkdir(parents=True)
        os.system(f'/usr/bin/afconvert -f m4af -d aac "{self.d}/x.wav" "{self.d}/Teaching/Owner/x.m4a"')
        (self.d / "Teaching/Owner/broken.mp3").write_text("no sound")
        (self.d / "Teaching/Owner/note.txt").write_text(SECRET)
        code, out = self.teach("status")
        self.assertEqual(code, 0, out)
        self.assertEqual([round(t["seconds"]) for t in self.state().values()], [3])
        self.assertIn("1 recordings that could not be opened", out)
        self.assertIn("1 files of another kind", out)
        self.assertNotIn("broken", out)

    def test_a_take_that_ramble_has_packed_is_the_same_sound(self):
        f = self.d / "take.wav"
        sound(f, 3)
        before = teach.samples(f)
        os.system(f'/usr/bin/afconvert -f flac -d flac "{f}" "{f.with_suffix(".flac")}"')
        f.unlink()
        self.assertEqual(teach.samples(f), before)

    def pack(self):
        """What Ramble does with the sound of a dictation from the day after."""
        for r in self.records:
            f = self.d / "History" / r["audioFileName"]
            if f.suffix == ".wav":
                os.system(f'/usr/bin/afconvert -f flac -d flac "{f}" "{f.with_suffix(".flac")}"')
                f.unlink()
                r["audioFileName"] = f"{f.stem}.flac"
        self.history()

    def test_packing_changes_nothing_in_our_lists(self):
        """The old lists name files, and so do the notes on texts that are paid for: a test-only take must not begin to teach under a new ending."""
        self.hour()
        (self.d / "old").mkdir()
        (self.d / "old/test.tsv").write_text("T0.wav\ten\t60\n")
        self.assertEqual(self.teach("run")[0], 0)
        before = self.state()
        self.assertEqual(before["T0"]["list"], "test")
        self.take("T0-late", AFTER + 40 * 5000, voice=2)
        self.pack()
        code, out = self.teach("run")
        self.assertEqual(code, 0, out)
        after = self.state()
        self.assertEqual(after.pop("T0-late")["verdict"], "other voice", "packed before the voice check heard it")
        self.assertEqual(after, before)
        self.assertNotIn("T0", {r["take"] for r in self.lessons()})

    def test_a_whole_history_folder_somebody_sent_is_read_with_its_dates_and_languages(self):
        theirs, day = self.d / "Teaching/Owner/History", AFTER + 5 * 86400
        for n, text in (("one", "all of it in English"), ("two", "всё по-русски"), ("gone", "")):
            sound(theirs / f"{n}.wav", 3, voice=1 + len(text))
        (theirs / "history.json").write_text(json.dumps([
            {"id": n, "audioFileName": f"{n}.wav", "date": day + at - teach.APPLE, "durationSeconds": 3, "text": text}
            for at, (n, text) in enumerate((("one", "all of it in English"), ("two", "всё по-русски")))]))
        (theirs / ".hidden").mkdir()
        sound(theirs / ".hidden/x.wav", 3, voice=77)
        (self.d / "Teaching/Owner/History.zip").write_text("zip")
        sound(self.d / "Teaching/Owner/Recordings/1/audio.wav", 3, voice=99)
        (self.d / "Teaching/Owner/Recordings/1/meta.json").write_text("{}")
        code, out = self.teach("status")
        self.assertEqual(code, 0, out)
        got = {Path(t["file"]).stem: (t["date"], t["lang"], t.get("side")) for t in self.state().values()}
        self.assertEqual({n: got[n] for n in ("one", "two")}, {"one": (day, "en", "en"), "two": (day + 1, "ru", "ru")})
        self.assertEqual((len(got), got["gone"][1:]), (3, ("?", None)))
        self.assertIn("1 zip files", out)
        self.assertIn("1 recordings of a meeting", out)
        self.assertNotIn("another kind", out, "the list itself is not a stranger")
        theirs.chmod(0)
        self.teach("status")
        theirs.chmod(0o700)
        self.assertEqual(len(self.state()), 3, "hidden is not deleted")
        (theirs / "history.json").write_text("[{")
        code, out = self.teach("status")
        self.assertEqual(code, 0, "a broken list in somebody's folder must not stop everyone's teaching")
        self.assertIn("1 lists of a sent History", out)
        self.assertEqual({t["lang"] for t in self.state().values()}, {"en", "ru", "?"}, "what was known stays known")

    # --- the machine

    def test_the_machine_is_stopped_and_cleared_whatever_breaks(self):
        self.hour()
        for name, value, words in (("TIMER", "inactive", "switch-off timer is not running"), ("BROKEN", "1", "did not finish")):
            os.environ[name] = value
            code, out = self.teach("run")
            os.environ.pop(name)
            self.assertEqual(code, 1)
            self.assertIn(words, out)
            self.assertEqual(self.cloud()["machine"]["status"]["state"], "STOPPED")
            self.assertFalse((self.d / "far").exists())
            teach.save("money.json", [])
        self.assertFalse((teach.HOME / "lessons").exists())
        self.assertIn("6.0 min in 6 takes", self.teach("run", "--dry-run")[1])

    def test_deletion_that_is_not_confirmed_is_said(self):
        self.hour()
        os.environ["DIRTY"] = "1"
        self.assertIn("not confirmed deleted", self.teach("run")[1])

    def test_no_room_tries_the_next_card_and_costs_nothing(self):
        self.hour()
        self.cloud(room="no")
        code, out = self.teach("run")
        self.assertEqual(code, 1)
        self.assertIn("no room", out)
        self.assertEqual(sum(r["cost"] for r in teach.load("money.json", [])), 0)
        self.assertEqual(sum(a[:3] == ["compute", "instance", "create"] for a in self.cloud()["asked"]), 2)

    def test_no_price_or_a_price_over_the_limit_starts_nothing(self):
        self.hour()
        for p, words in ((None, "no price"), (9, "over the limit")):
            self.cloud(price=p)
            self.assertIn(words, self.teach("run")[1])
        self.assertFalse(any(a[2] in ("create", "start") for a in self.cloud()["asked"] if len(a) > 2))

    def test_a_machine_that_will_not_stop_is_said_loudly_and_booked_in_full(self):
        self.hour()
        self.cloud(stuck=True)
        out = self.teach("run")[1]
        self.assertIn("MAY STILL BE ON", out)
        self.assertEqual(teach.load("money.json", [])[0]["cost"], .62)

    def test_the_server_part_without_its_settings_says_so(self):
        self.hour()
        teach.save("config.json", dict(self.config, server={}))
        code, out = self.teach("run")
        self.assertEqual(code, 1)
        self.assertIn("not set up yet", out)

    def test_the_machine_switches_itself_off_after_every_start(self):
        d = machine.describe(self.config["server"], self.config["server"]["machines"][0])
        init = d["spec"]["cloud_init_user_data"]
        self.assertIn("OnBootSec=45min", init)
        self.assertIn("enable --now teach-off.timer", init)
        self.assertEqual(d["spec"]["preemptible"], {"on_preemption": "STOP"})
        self.assertNotIn("preemptible", machine.describe(self.config["server"], self.config["server"]["machines"][1])["spec"])

    # --- the texts

    def test_texts_that_are_not_believed(self):
        row = lambda i, s=5: {"id": i, "seconds": s, "duration": s, "take": i, "person": "P1"}
        t = {"a": {"spoken": "Well, um, fine.", "clean": "Well, fine."}, "b": {"spoken": "", "clean": ""}, "c": {"spoken": "a b c d e f g h", "clean": ""},
             "e": {"spoken": "Fine", "clean": "Good"}, "f": {"spoken": "", "cut": True}, "g": {"spoken": "Ещё раз, это open ramble.", "spoken_named": "Ещё раз, это OpenRamble.", "clean": "Ещё раз, это open ramble.",
                                                                                               "clean_named": "Ещё раз, это OpenRamble."}}
        made, drops = teach.lessons([row("a"), row("b"), row("c", 1), row("d"), row("e"), row("f"), row("g")], t, ["OpenRamble"], "x", "v", "2027-01-01")
        self.assertEqual([(r["id"], r["text"], r["clean"], r["lang"]) for r in made],
                         [("a", "Well, um, fine.", "Well, fine.", "en"), ("e", "Fine", "", "en"), ("g", "Еще раз, это OpenRamble.", "Еще раз, это OpenRamble.", "en")])
        self.assertEqual(dict(drops), {"empty": 1, "too fast": 1, "no answer": 1, "clean text not used (it changed words)": 1, "did not end": 1})

    def test_the_script_on_the_machine(self):
        """run.sh itself, with a pretend vllm and no real disk to mount."""
        env, far, pretend = self.d / "env/bin", self.d / "far", self.d / "pretend"
        for p in (env, far / "wav", pretend):
            p.mkdir(parents=True)
        (env / "vllm").write_text("#!/usr/bin/python3\nimport json, sys\nfrom http.server import *\nclass H(BaseHTTPRequestHandler):\n"
                                  " def do_GET(s): s.send_response(200); s.end_headers()\n"
                                  " def do_POST(s):\n  s.rfile.read(int(s.headers['Content-Length'])); s.send_response(200); s.end_headers()\n"
                                  "  s.wfile.write(json.dumps({'choices': [{'message': {'content': 'It works.'}, 'finish_reason': 'stop'}]}).encode())\n"
                                  "print(sys.argv[1:], flush=True)\nThreadingHTTPServer(('127.0.0.1', int(sys.argv[sys.argv.index('--port') + 1])), H).serve_forever()\n")
        (pretend / "sudo").write_text('#!/bin/sh\necho "$@" >> "$MOUNTS"\n')
        (pretend / "mountpoint").write_text("#!/bin/sh\nexit 1\n")
        (pretend / "findmnt").write_text('#!/bin/sh\necho "${DISK:-ro}"\n')
        for f in (env / "vllm", pretend / "sudo", pretend / "mountpoint", pretend / "findmnt"):
            f.chmod(0o700)
        for f in ("run.sh", "ask.py"):
            shutil.copy(HERE / "server" / f, far / f)
        sound(far / "wav/P1-a.wav", 3)
        (far / "pieces.jsonl").write_text('{"id": "P1-a", "seconds": 3}\n')
        (far / "names.json").write_text('["OpenRamble"]')
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        run = lambda env_dir: subprocess.run(["/bin/bash", str(far / "run.sh"), str(self.d / "weights"), str(env_dir), "/one", "/two"], capture_output=True, text=True,
                                             env={**os.environ, "PORT": str(port), "PATH": f"{pretend}:{os.environ['PATH']}", "MOUNTS": str(self.d / "mounts")})
        self.assertEqual(run(self.d / "nothing").returncode, 13)
        r = run(self.d / "env")
        self.assertEqual((r.returncode, r.stdout), (0, "1 of 1 pieces have texts\n"), r.stderr)
        head, one = [json.loads(x) for x in (far / "texts.jsonl").read_text().splitlines()]
        self.assertEqual(one, {"id": "P1-a", **dict.fromkeys(("spoken", "spoken_named", "clean", "clean_named"), "It works.")})
        self.assertEqual(len(head["version"]), 12)
        self.assertIn("mount -t virtiofs -o ro shared /one", (self.d / "mounts").read_text())
        self.assertIn("mount --bind /one /two", (self.d / "mounts").read_text())
        log = (far / "server.log").read_text()
        self.assertIn("'--host', '127.0.0.1'", log)
        self.assertNotIn("flashinfer", log, "an L40S cannot run it")
        with socket.socket() as s:
            self.assertNotEqual(s.connect_ex(("127.0.0.1", port)), 0, "the teacher is still on")

    def test_the_script_on_the_machine_with_the_small_teachers(self):
        env, far, pretend = self.d / "env/bin", self.d / "far", self.d / "pretend"
        for p in (env, far, pretend):
            p.mkdir(parents=True)
        (env / "python").write_text('#!/bin/sh\necho "$@ $HF_HUB_OFFLINE $HF_MODULES_CACHE"; echo "a word" >&2; exit $LEAVES\n')
        (pretend / "sudo").write_text("#!/bin/sh\n")
        (pretend / "mountpoint").write_text("#!/bin/sh\nexit 1\n")
        (pretend / "findmnt").write_text('#!/bin/sh\necho "${DISK:-ro}"\n')
        for f in (env / "python", pretend / "sudo", pretend / "mountpoint", pretend / "findmnt"):
            f.chmod(0o700)
        shutil.copy(HERE / "server/run.sh", far / "run.sh")
        run = lambda env_dir, leaves=0, disk="ro,dax": subprocess.run(["/bin/bash", str(far / "run.sh"), "small", str(env_dir), "/one"], capture_output=True, text=True,
                                                       env={**os.environ, "DISK": disk, "LEAVES": str(leaves), "PATH": f"{pretend}:{os.environ['PATH']}"})
        self.assertEqual(run(self.d / "nothing").returncode, 13)
        r = run(self.d / "env")
        there = str(far.resolve()) if str(far.resolve()) in r.stdout else str(far)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, f"{there}/small.py {there} 1 {there}/tmp/modules\n", ""))
        self.assertEqual(run(self.d / "env", 12).returncode, 12)
        self.assertEqual(run(self.d / "env", disk="rw").returncode, 11, "a shared disk that could be written to stops the run")

    def test_places_of_the_weights_with_a_star(self):
        for n, name in enumerate(("old", "new", "empty")):
            (self.d / "hub" / name).mkdir(parents=True)
            if name != "empty":
                (self.d / "hub" / name / "config.json").write_text("{}")
            os.utime(self.d / "hub" / name, (n * 1000 + 1000,) * 2)
        self.assertEqual(small.folder(str(self.d / "hub/*")), str(self.d / "hub/new"))
        self.assertIsNone(small.folder(str(self.d / "nothing/*")))

    def test_batches_hold_every_piece_once_and_few_seconds(self):
        ps = [{"id": str(i), "seconds": s} for i, s in enumerate([20, 3, 7.5, 19, 2, 11] * 40)]
        plan = small.batches(ps)
        self.assertEqual(sorted(p["id"] for b in plan for p in b), sorted(p["id"] for p in ps))
        self.assertTrue(all(len(b) * max(p["seconds"] for p in b) <= small.SECONDS for b in plan))

    def test_the_questions_to_the_teacher(self):
        self.assertEqual(set(ask.questions([])), {"spoken", "clean"})
        q = ask.questions(["OpenRamble", "Voice Lock"])
        self.assertTrue(q["spoken_named"].endswith("Context terms: OpenRamble, Voice Lock."))
        self.assertNotIn("Context", q["spoken"])
        self.assertIn("Language: as spoken", q["spoken"])

    def test_a_text_that_did_not_end_is_not_used(self):
        self.hour()
        self.server.end = "length"
        self.teach("run")
        self.assertEqual(self.lessons(), [])
        self.assertEqual(sum(bool(t.get("dropped")) for t in self.state().values()), 6)

    # --- the rest

    def mac(self):
        """A pretend launchctl, and this home as the usual one. Without both nothing here can reach the real daily run."""
        (self.d / "launchctl").write_text(f"""#!/bin/sh
echo "$@" >> {self.d}/launch.log
case $1 in print) test -e {self.d}/loaded;; bootout) rm {self.d}/loaded;; bootstrap) cp "$3" {self.d}/loaded;; esac
""")
        (self.d / "launchctl").chmod(0o755)
        for k, v in {"USUAL": teach.HOME, "AGENTS": self.d / "LaunchAgents", "LAUNCHCTL": str(self.d / "launchctl")}.items():
            self.addCleanup(setattr, teach, k, getattr(teach, k))
            setattr(teach, k, v)
        return self.d / "LaunchAgents/is.waiwai.ramble-teach.plist"

    def test_the_daily_run_is_switched_on_and_off(self):
        f = self.mac()
        (self.d / "loaded").write_text("an older one")      # loaded from another place, as until 23 December 2026
        self.assertIn("only until this Mac restarts", self.teach("status")[1])
        self.assertIn("Daily run: on, every night", self.teach("setup")[1])
        self.assertEqual((self.d / "loaded").read_bytes(), f.read_bytes())
        code, out = self.teach("off")
        self.assertEqual((code, f.exists(), (self.d / "loaded").exists()), (0, False, False), out)
        self.assertIn("Daily run: off", self.teach("status")[1])
        self.assertIn("Daily run: off", self.teach("setup")[1])     # a new version never switches it on again
        self.assertFalse(f.exists())
        self.assertIn("Daily run: on, every night", self.teach("on")[1])
        self.assertTrue(f.exists() and (self.d / "loaded").exists())

    def test_a_home_for_trials_has_no_daily_run(self):
        f = self.mac()
        teach.USUAL = self.d / "elsewhere"
        self.assertEqual((self.teach("setup")[0], self.teach("on")[0], self.teach("off")[0]), (0, 1, 1))
        self.assertNotIn("Daily run", self.teach("status")[1])
        self.assertFalse(f.exists() or (self.d / "launch.log").exists())

    def test_setup_writes_the_program_and_the_daily_run(self):
        f = self.mac()
        self.assertEqual(self.teach("setup")[0], 0)
        self.assertEqual({p.name for p in (self.d / "Teaching").iterdir()}, {"Owner", "Friend", "Together"})
        job = plistlib.loads(f.read_bytes())
        self.assertEqual(job["StartCalendarInterval"], {"Hour": 4, "Minute": 30})
        self.assertEqual(job["ProcessType"], "Background")
        self.assertTrue((teach.HOME / "app/server/ask.py").exists())

    def test_a_fault_shows_its_place_and_no_words(self):
        self.take("a", AFTER)
        self.records[0]["date"] = SECRET
        self.history()
        code, out = self.teach("status")
        self.assertEqual(code, 1)

    def test_another_home_never_falls_back_to_the_real_folders(self):
        for lacks in ("history", "folder", "old_lists"):
            teach.save("config.json", {k: v for k, v in self.config.items() if k != lacks})
            code, out = self.teach("status")
            self.assertEqual(code, 1)
            self.assertIn(f"must name its own {lacks}", out)

    def test_a_trial_does_not_take_the_word_list_of_the_real_app(self):
        with unittest.mock.patch.dict(os.environ), unittest.mock.patch.object(teach.subprocess, "run", side_effect=AssertionError("asked")):
            del os.environ["TEACH_DEFAULTS"]
            self.assertEqual(teach.names(), [])

    def test_wrong_commands_do_nothing(self):
        self.assertEqual(self.teach("run", "--now")[0], 2)
        self.assertEqual(self.teach("import")[0], 2)
        self.assertEqual(self.teach("import", "--dry-run")[0], 2)
        self.assertEqual(self.teach()[0], 2)


if __name__ == "__main__":
    unittest.main()
