#!/usr/bin/env python3
"""A trial of the model that hears and sees, for one person at their own Mac. About ten minutes.

It opens a page that shows one sentence after another. The person whispers each of them twice into Ramble, once
with the model and once without, and never knows which. The page counts the wrong words. At the end the model's
file is taken out again, unless the person clicks "Keep it".

    python3 trial.py                 starts it
    python3 trial.py --take-out      takes a file out that a broken trial left behind

Nothing leaves this Mac. What was heard of these made-up sentences stays in `results/` beside this script.
Ramble looks for the file anew in every dictation, so it needs no restart in between.

For another model or another language, lay a `setting.json` beside this script (see SETTING).
"""
import argparse, atexit, contextlib, hashlib, json, os, random, re, secrets, signal, subprocess, sys, threading, time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = "is.waiwai.dictation"
SUM = "62c2fa32695ac00f93598bed76ce8f396dcc110889197233e6c32dce695362d8"
NAME = "ramble-hears-and-sees-en.ormouth"
PLACE = "LipReader/sees.ormouth"        # where Ramble looks for it, below its models
LINE = "seen-while-hearing"             # Ramble's log says `lips seen-while-hearing ms=150 result=a-sentence` when it was asked
NEEDS = "0.79.0"
TALK = "an English talk"
ALOUD = False                           # whispers, or the voice as it is

WARM_UP = [
    "Good morning, please start the call without me today.",
    "The weather is lovely, so we are eating lunch outside.",
    "Could you open the window before everybody comes back?",
    "My brother is painting the kitchen this weekend.",
]
SENTENCES = [
    "Please move the meeting with the design team to Thursday.",
    "I think the second version of the page looks better.",
    "Can you send me the contract before lunch tomorrow?",
    "The train was late, so I missed the beginning of the talk.",
    "We should keep the old name until the summer is over.",
    "My sister found a small apartment near the river.",
    "Please test the new camera before we show it to anybody.",
    "Tell them that the payment arrived on Monday morning.",
    "The coffee here is good, but the music is too loud.",
    "I would rather walk home than wait for another bus.",
    "Please remind me to water the plants in the office.",
    "Nobody answered the phone, so I wrote them a short message.",
]

# What `setting.json` may change, and the name it has here. What it leaves out stays as it is.
SETTING = {"file": "NAME", "sha256": "SUM", "place": "PLACE", "line": "LINE", "version": "NEEDS", "talk": "TALK",
           "aloud": "ALOUD", "warm_up": "WARM_UP", "sentences": "SENTENCES"}


def use(path):
    if not path.exists():
        return
    given = json.loads(path.read_text(encoding="utf-8"))
    if unknown := given.keys() - SETTING.keys():
        sys.exit(f"{path.name}: nobody knows {', '.join(sorted(unknown))}")
    if "sentences" in given and (len(set(given["sentences"])) < 6 or len(set(given["sentences"])) % 2
                                 or len(set(given["sentences"])) != len(given["sentences"])):
        sys.exit(f"{path.name}: an even number of different sentences, six or more")
    globals().update({SETTING[key]: value for key, value in given.items()})


# --- Counting -------------------------------------------------------------------------------------------------------

SHORT = {"let's": "let us", "i'd": "i would", "i'm": "i am", "we're": "we are", "it's": "it is", "that's": "that is",
         "i'll": "i will", "we'll": "we will", "don't": "do not", "didn't": "did not", "can't": "can not", "cannot": "can not",
         "2nd": "second"}


def words(text):
    found = re.findall(r"[^\W_]+(?:'[^\W_]+)*", text.lower().replace("’", "'").replace("ё", "е"))
    return " ".join(SHORT.get(word, word) for word in found).split()


def wrong(said, heard):
    """How many words have to change to make `said` of `heard`, and how many of those came from somewhere else."""
    a, b = words(said), words(heard)
    row = [(j, j) for j in range(len(b) + 1)]
    for i, word in enumerate(a, 1):
        new = [(i, 0)]
        for j, other in enumerate(b, 1):
            new.append(min(
                (row[j - 1][0] + (word != other), row[j - 1][1]),
                (row[j][0] + 1, row[j][1]),
                (new[j - 1][0] + 1, new[j - 1][1] + 1)))
        row = new
    return row[-1]


# Fixed before anybody whispered a word.
FEWEST_ASKED = 4        # asked less often than this, the trial says nothing about the model
CLEAR = 5.0             # so many wrong words of 100 less or more are called a difference
MARGIN = 2              # and so many more sentences better than worse


def summary(takes):
    """Both ways beside each other. A sentence counts only if it was said both ways."""
    ways = {True: {}, False: {}}
    for take in takes:
        ways[take["with"]][take["sentence"]] = take
    both = [s for s in ways[True] if s in ways[False]]
    total = sum(len(words(s)) for s in both)

    def way(which):
        mine = [ways[which][s] for s in both]
        waits = sorted(t["waited"] for t in mine if t.get("waited") is not None)
        return {"wrong": sum(t["wrong"] for t in mine), "extra": sum(t["extra"] for t in mine),
                "of100": round(100 * sum(t["wrong"] for t in mine) / total, 1) if total else None,
                "empty": sum(not t["heard"].strip() for t in mine),
                "waited": waits[len(waits) // 2] if waits else None}

    better = sum(ways[True][s]["wrong"] < ways[False][s]["wrong"] for s in both)
    worse = sum(ways[True][s]["wrong"] > ways[False][s]["wrong"] for s in both)
    asked = [ways[True][s] for s in both if ways[True][s]["asked"]]
    result = {"sentences": len(both), "words": total, "with": way(True), "without": way(False), "better": better,
              "worse": worse, "asked": len(asked), "answered": sum(t["asked"] == "a-sentence" for t in asked),
              "ms": sorted(t["ms"] for t in asked)}
    gain = (result["without"]["of100"] or 0) - (result["with"]["of100"] or 0)
    result["verdict"] = (
        "too-few" if len(both) < 6 or result["answered"] < FEWEST_ASKED
        else "helps" if gain >= CLEAR and better >= worse + MARGIN
        else "harms" if -gain >= CLEAR and worse >= better + MARGIN
        else "no-difference")
    return result


def plan(rng):
    """Each sentence twice: in the first half once, in the second half the other way. As many with as without in each half."""
    first = [(s, i % 2 == 0) for i, s in enumerate(rng.sample(SENTENCES, len(SENTENCES)))]
    second = [(s, not way) for s, way in first]
    rng.shuffle(first)
    rng.shuffle(second)
    while second[0][0] == first[-1][0]:
        rng.shuffle(second)
    return first + second


# --- The file ---------------------------------------------------------------------------------------------------------

class Model:
    """Puts the file where Ramble looks for it and takes it away. It is only ever moved, so Ramble needn't open it anew."""

    def __init__(self, source, models):
        self.source, self.place = source, models / PLACE
        self.rest, self.mark = HERE / "resting.ormouth", HERE / "trial-is-running"
        self.keeps = False

    @staticmethod
    def is_ours(path):
        if not path.is_file():
            return False
        whole = hashlib.sha256()
        with path.open("rb") as file:
            while part := file.read(1 << 20):
                whole.update(part)
        return whole.hexdigest() == SUM

    def problem(self):
        if not self.is_ours(self.source):
            return f"The model's file is missing or damaged: {self.source.name}"
        if self.place.exists() and not self.mark.exists():
            return "The model is already in your Ramble. Take it out first, or there is nothing to compare."
        return None

    def begin(self):
        self.take_out()
        os.link(self.source, self.rest)     # a second name and no second copy, because a model can be large
        self.mark.touch()

    def show(self, is_in):
        if is_in == self.place.exists():
            return
        if is_in:
            self.place.parent.mkdir(parents=True, exist_ok=True)
            os.replace(self.rest, self.place)
        else:
            os.replace(self.place, self.rest)

    def take_out(self):
        """Removes only what a trial has laid there."""
        if self.keeps:
            return
        if self.mark.exists():
            if self.is_ours(self.place):
                self.place.unlink()
            with contextlib.suppress(OSError):
                self.place.parent.rmdir()   # only if nothing else lies there
        self.rest.unlink(missing_ok=True)
        self.mark.unlink(missing_ok=True)

    def keep(self):
        self.show(True)
        self.keeps = True
        self.rest.unlink(missing_ok=True)
        self.mark.unlink(missing_ok=True)


# --- Ramble -----------------------------------------------------------------------------------------------------------

def setting(name):
    out = subprocess.run(["defaults", "read", APP, name], capture_output=True, text=True)
    return out.stdout.strip() if out.returncode == 0 else None


class Ramble:
    """What the Mac says about it: settings, and the lines about the lips in the Mac's own log. They hold no words."""

    def __init__(self, listens=True):
        self.lines, self.lock, self.log = [], threading.Lock(), None
        if listens:
            self.log = subprocess.Popen(
                ["log", "stream", "--style", "compact", "--predicate",
                 f'subsystem == "{APP}" AND eventMessage BEGINSWITH "lips "'],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            threading.Thread(target=self.follow, daemon=True).start()

    def follow(self):
        for line in self.log.stdout:
            self.hear(line)

    def hear(self, line):
        found = re.search(rf"\blips (?:camera=|{re.escape(LINE)}\b).*", line)
        if found:
            with self.lock:
                self.lines.append((time.monotonic(), found.group(0).strip()))

    def since(self, when):
        with self.lock:
            return [line for at, line in self.lines if at >= when]

    def about(self, when, patience=1.5):
        """The two lines that belong to the take that began at `when`. The one with the camera ends it."""
        end = time.monotonic() + patience
        while True:
            lines = self.since(when)
            camera = next((l for l in reversed(lines) if l.startswith("lips camera=")), None)
            if camera or time.monotonic() >= end or not self.log:
                break
            time.sleep(0.05)
        seat = next((l for l in reversed(lines) if l.startswith(f"lips {LINE}")), None)
        part = lambda line, key: (re.search(key + r"=([^\s]+)", line or "") or [None, None])[1]
        return {"result": part(camera, "result"), "face": part(camera, "face"), "opened": part(camera, "opened"),
                "asked": part(seat, "result"), "ms": int(part(seat, "ms") or 0)}

    @staticmethod
    def knows_the_mouth():
        return setting("knowsYourMouth") == "1"

    @staticmethod
    def obstacles(models):
        app = subprocess.run(["defaults", "read", "/Applications/OpenRamble.app/Contents/Info.plist",
                              "CFBundleShortVersionString"], capture_output=True, text=True).stdout.strip()
        number = lambda version: tuple(int(n) for n in re.findall(r"\d+", version)[:3])
        found = []
        if number(app) < number(NEEDS):
            found.append(f"This trial needs Ramble {NEEDS} or newer.")
        if subprocess.run(["pgrep", "-qf", "OpenRamble.app/Contents/MacOS/OpenRamble"]).returncode:
            found.append("Open Ramble.")
        if setting("lipReadingEnabled") != "1":
            found.append("Turn on “Read my lips” in Ramble.")
        if setting("voiceLockEnabled") != "1":
            found.append("Turn on “Only me” in Ramble.")
        if not any(models.glob("**/lips.gguf")):
            found.append("The lip reader isn’t on this Mac yet.")
        return found


REPEATS = {
    "spoken-aloud": "That was aloud. Whisper it, please.",
    "no-face": "The camera didn’t see your face. Look at the screen, please.",
    "no-pictures": "The camera gave no picture. Once more, please.",
    "several-faces": "There were two faces in the picture. Once more, please.",
    "face-jumped": "You moved too much. Once more, please.",
    "not-aimed": "The microphones weren’t ready. Once more, please.",
    "another-language": "Ramble took it for another language. Once more, please.",
}


def repeat(log):
    """What to say if a take should come once more. It may never depend on whether the model's file was there."""
    if not ALOUD:
        return REPEATS.get(log["result"])
    # For a voice Ramble looks at the lips only with the file, and has such a result only then. The face is counted always.
    share = re.fullmatch(r"(\d+)%", log["face"] or "")
    return REPEATS["no-face"] if share and int(share[1]) < 50 else None


# --- The trial --------------------------------------------------------------------------------------------------------

class Trial:
    def __init__(self, model, ramble, models, rng=None):
        self.model, self.ramble, self.models = model, ramble, models
        self.plan, self.lock = plan(rng or random.Random()), threading.Lock()
        self.stage, self.at, self.hint, self.repeated = "start", 0, None, False
        self.takes, self.quiet, self.began, self.file = [], [], time.monotonic(), None

    def view(self):
        view = {"stage": self.stage, "hint": self.hint, "at": self.at, "aloud": ALOUD}
        if self.stage == "start":
            view["obstacles"] = [p for p in [self.model.problem()] if p] + self.ramble.obstacles(self.models)
            view["isBusy"] = os.getloadavg()[0] > (os.cpu_count() or 8)
        elif self.stage == "quiet":
            view.update(sentence=WARM_UP[self.at % len(WARM_UP)], of=len(WARM_UP), at=self.at)
        elif self.stage == "noise":
            view["talk"] = TALK
        elif self.stage == "whisper":
            view.update(sentence=self.plan[self.at][0], of=len(self.plan))
        elif self.stage == "over":
            view["result"] = summary(self.takes)
        return view

    def step(self, name, said):
        with self.lock:
            {"go": self.go, "text": self.text, "again": self.again, "finish": self.finish, "keep": self.keep,
             "out": self.out, "look": lambda _: None}[name](said)
            return self.view()

    def go(self, _):
        self.hint = None
        if self.stage == "start" and not self.view()["obstacles"]:
            self.model.begin()
            # Only whispers make a mouth known, so there is nothing to warm up for a voice.
            self.next("noise" if ALOUD or self.ramble.knows_the_mouth() else "quiet")
        elif self.stage == "noise":
            self.next("whisper")

    def next(self, stage, at=0):
        self.stage, self.at, self.repeated = stage, at, False
        if stage == "whisper":
            self.model.show(self.plan[at][1])
        self.began = time.monotonic()

    def again(self, _):
        """The person misspoke. Nothing is counted."""
        self.hint, self.began = None, time.monotonic()

    def text(self, said):
        if self.stage not in ("quiet", "whisper") or said.get("at") != self.at:
            return
        heard, log = str(said.get("text", ""))[:2000], self.ramble.about(self.began)
        self.hint = repeat(log)
        if self.stage == "quiet":
            self.quiet.append(log)
            # It is remembered a moment after the words are typed.
            for _ in range(10):
                if self.ramble.knows_the_mouth():
                    self.hint = None
                    return self.next("noise")
                time.sleep(0.1)
            if self.at + 1 >= len(WARM_UP):
                self.hint = "Ramble isn’t sure of your lips yet. It goes on without that."
                return self.next("noise")
            self.at, self.began = self.at + 1, time.monotonic()
            return
        # Decided by the camera and the microphones before the model is asked, so it takes no side. Once for each.
        if self.hint and not self.repeated:
            self.repeated, self.began = True, time.monotonic()
            return
        self.hint = None
        sentence, way = self.plan[self.at]
        mistakes, extra = wrong(sentence, heard)
        waited = said.get("waited")
        self.takes.append({
            "sentence": sentence, "with": way, "heard": heard, "wrong": mistakes, "extra": extra,
            "waited": round(waited) if isinstance(waited, (int, float)) and 0 <= waited < 60_000 else None,
            "knew": self.ramble.knows_the_mouth(), **log})
        self.save()
        if self.at + 1 < len(self.plan):
            self.next("whisper", self.at + 1)
        else:
            self.finish(None)

    def finish(self, _):
        if self.stage == "over":
            return
        self.stage, self.hint = "over", None
        self.model.show(False)
        self.save()

    def keep(self, _):
        if self.stage == "over":
            self.model.keep()
            self.stage = "kept"

    def out(self, _):
        if self.stage == "over":
            self.model.take_out()
            self.stage = "out"

    def save(self):
        folder = HERE / "results"
        folder.mkdir(mode=0o700, exist_ok=True)
        self.file = self.file or folder / time.strftime("trial-%Y-%m-%d-%H%M%S.json")
        self.file.write_text(json.dumps({"summary": summary(self.takes), "quiet": self.quiet, "takes": self.takes},
                                        ensure_ascii=False, indent=1))
        self.file.chmod(0o600)


def server(trial, port=0):
    key, page = secrets.token_urlsafe(12), (HERE / "page.html").read_bytes()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_): pass

        def answer(self, status, body=b"", kind="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", kind + "; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def is_mine(self):
            host = self.headers.get("Host", "")
            return host == f"127.0.0.1:{self.server.server_port}" and self.path.startswith(f"/{key}/")

        def do_GET(self):
            self.answer(200, page, "text/html") if self.is_mine() else self.answer(404)

        def do_POST(self):
            if not self.is_mine():
                return self.answer(404)
            try:
                said = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 100_000)) or b"{}")
                view = trial.step(self.path.rsplit("/", 1)[1], said)
            except (KeyError, ValueError, AttributeError):
                return self.answer(400)
            self.answer(200, json.dumps(view).encode())
            if view["stage"] in ("kept", "out"):
                threading.Timer(1, self.server.shutdown).start()

    made = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    return made, f"http://127.0.0.1:{made.server_port}/{key}/"


def main():
    ask = argparse.ArgumentParser(description="A trial of the model that hears and sees")
    ask.add_argument("--take-out", action="store_true", help="take out what a broken trial left behind, and end")
    ask.add_argument("--models", type=Path, default=Path.home() / "Library/Application Support/OpenRamble/Models")
    ask.add_argument("--no-browser", action="store_true")
    ask.add_argument("--no-log", action="store_true")
    options = ask.parse_args()
    use(HERE / "setting.json")
    model = Model(HERE / NAME, options.models)
    if options.take_out:
        model.take_out()
        return print("The model is still there, and no trial has put it there." if model.place.exists() else "The model is out.")
    ramble = Ramble(listens=not options.no_log)
    # However it ends, by the last click, a closed window or Control-C, the file is out again.
    atexit.register(model.take_out)
    if ramble.log:
        atexit.register(ramble.log.terminate)
    for sign in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sign, lambda *_: sys.exit(0))
    trial = Trial(model, ramble, options.models)
    made, address = server(trial)
    print(f"The trial is open in your browser: {address}\nClosing this window ends it and takes the model out again.", flush=True)
    if not options.no_browser:
        webbrowser.open(address)
    made.serve_forever()
    if trial.file:
        print(f"\nThe numbers: {trial.file}")


if __name__ == "__main__":
    main()
