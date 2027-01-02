#!/usr/bin/env python3
"""Takes in the files that people send from the recording app, on the Mac.

    voices.py receive [FILE ...]   checks files and sorts them in; without FILE,
                                   everything of the app that lies in Downloads
    voices.py list                 numbers, minutes, who took the consent back
    voices.py forget NUMBER        deletes a person's recordings, after a letter
    voices.py --whispers ...       the same for the whisper round, in ~/Ramble Whispers; its list
                                   says who is complete
    voices.py --talks ...          the talk round, in ~/Ramble Talks, with its own paper and labels
    voices.py --whispers forget-films   deletes all films of faces, once the comparison is counted

One file for the Python that comes with Apple's developer tools (3.9), nothing
to install, and it calls nobody. What lies in the folder, ~/Ramble Voices:

    people/017.json            the app's own name for this person's device
    signed/017.json            name, both documents as they were signed, signature
    recordings/017/ID.wav      one recording as the microphone gave it
    recordings/017/ID.json     what was read, language, device, loudness, noise
    recordings/017/ID.mp4      the lips to it, where a film belongs to a recording
    withdrawn.json             who took the consent back before a file of theirs was here

A person is a number, and the name stands only in signed/. A guest, whom nobody
invited, has no name, and their recordings say "guest". A file is taken in
as a whole and then removed from where it lay. If something in it is damaged,
the rest is kept, the file stays, and you are told what to ask for. A note in
which somebody takes the consent back is a file too, and is carried out here.

The whisper round (web/voices/whisper) has other papers: its recordings compare
dictation apps and may teach nothing. So neither kind is taken in with the other.
Its papers promise that the films go as soon as the comparison is counted, and
within a year in any case: `list` says how old the oldest one is.
"""

import argparse
import fcntl
import io
import json
import os
import re
import shutil
import sys
import tempfile
import time
import wave
import zipfile
import zlib
from pathlib import Path

HOME = Path.home() / "Ramble Voices"
WHISPERS = Path.home() / "Ramble Whispers"
TALKS = Path.home() / "Ramble Talks"
UUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")
LARGEST_SOUND = 200 << 20
"""The app cuts a talk after five minutes: 29 MB, and 130 MB with three microphones."""
LARGEST_FILM = 100 << 20
LARGEST_LETTER = 32 << 20
LARGEST_FILE = 1 << 30
"""The app puts 300 MB into one file. Strangers send files too, and one could unpack without end."""
ROUND = ["aloud", "lesson", "silent", *["whisper"] * 10]
"""What the app of the whisper round asks of everybody."""

TALK_STEPS = {
    *(("talk", prompt, "plain") for prompt in ("day", "plumber", "way", "week")),
    *(("talk", prompt, "light") for prompt in ("silly", "twister", "dog", "present", "joke")),
    *(("face", f"sentence-{n}", face) for n in range(1, 5) for face in ("usual", "smile", "pressed", "nose")),
}


def talk_step(take):
    return take["kind"], take["prompt"], take["tone" if take["kind"] == "talk" else "face"]


def filmed(take, language):
    """Only a whole mono recording with a matching film counts in Talk Round."""
    film = take["film"]
    return (take["round"] == "talk" and take["channels"] == 1 and take["language"] == language
            and take["time"] and talk_step(take) in TALK_STEPS
            and (take["kind"] == "face" or 40 <= take["seconds"] <= 50)
            and (film["width"], film["height"]) == (640, 480) and 0.5 <= film["faces"] <= 1
            and film["seconds"] > 0 and film["pictures"] >= 10 * film["seconds"]
            and abs(film["began"]) <= 0.25 and abs(film["began"] + film["seconds"] - take["seconds"]) <= 0.26)


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class Unreadable(Exception):
    """This is no file of the app, or it broke on its way."""


class Parcel:
    """A file of the app: the ZIP, or the folder that a Mac made of it."""

    def __init__(self, path):
        self.path = path
        self.zip = None
        if not path.is_dir():
            try:
                self.zip = zipfile.ZipFile(path)
            except (OSError, zipfile.BadZipFile):
                raise Unreadable("it did not arrive whole") from None
        self.files = {}
        if self.zip:
            self.files = {one.filename.rsplit("/", 1)[-1]: one for one in self.zip.infolist()}
            if sum(one.file_size for one in self.files.values()) > LARGEST_FILE:
                raise Unreadable("it is far larger than the app makes them")
        else:
            # Unpacking makes one folder, and some programs put it into another.
            letter = next(iter([*path.glob("voices.json"), *path.glob("*/voices.json")]), None)
            self.files = {one.name: one for one in letter.parent.iterdir()} if letter else {}
        try:
            self.letter = json.loads(self.read("voices.json", LARGEST_LETTER))
            if self.letter["version"] != 1 or not UUID.fullmatch(self.letter["person"]):
                raise Unreadable("it comes from a newer version of the app")
        except (KeyError, TypeError, ValueError):
            raise Unreadable("it is not from the recording app") from None

    def read(self, name, most):
        """What a file inside holds. A name that is not there is a KeyError."""
        one = self.files[name]
        size = one.file_size if self.zip else one.stat().st_size
        if size > most:
            raise ValueError(name)
        try:
            return self.zip.read(one) if self.zip else one.read_bytes()
        except (OSError, zipfile.BadZipFile, zlib.error, NotImplementedError, RuntimeError):
            raise ValueError(name) from None

    def whole(self, name, most, about):
        """What a file inside holds, if it is just what left the device. Else it is a ValueError."""
        body = self.read(name, most)
        if len(body) != about["bytes"] or zlib.crc32(body) != about["crc"]:
            raise ValueError(name)
        return body

    def film(self, take):
        """The film of a recording, None if there is none. A damaged one is a KeyError or a ValueError."""
        return self.whole(f"{take['id']}.mp4", LARGEST_FILM, take["film"]) if take.get("film") else None

    def sound(self, take):
        """The sound of a recording, or None when it is not what left the device."""
        try:
            sound = self.whole(f"{take['id']}.wav", LARGEST_SOUND, take)
            with wave.open(io.BytesIO(sound)) as made:
                right = (made.getnchannels(), made.getsampwidth() * 8, made.getframerate()) == (take.get("channels", 1), take.get("bits", 16), take["rate"])
                frames = len(made.readframes(made.getnframes())) // (made.getnchannels() * made.getsampwidth())
            # What was lost on the person's own device has a right sum here. The game tells the length in tenths, and the whisper round in hundredths.
            return sound if right and frames and abs(frames / take["rate"] - take["seconds"]) < (0.011 if self.letter.get("round") else 0.06) else None
        except (KeyError, TypeError, ValueError, EOFError, wave.Error):
            return None

    def remove(self):
        if self.zip:
            self.zip.close()
            self.path.unlink()
        else:
            shutil.rmtree(self.path)


class Shelf:
    """The folder with everything that arrived."""

    def __init__(self, folder, of=None):
        """`of` is the round whose files belong here: None, "whisper" or "talk"."""
        self.folder, self.of = Path(folder), of
        for name in ("people", "signed", "recordings"):
            (self.folder / name).mkdir(mode=0o700, parents=True, exist_ok=True)

    def put(self, path, body):
        """Writes a file so that it is there whole or not at all."""
        if not isinstance(body, bytes):
            body = json.dumps(body, ensure_ascii=False, indent=1).encode()
        path.parent.mkdir(mode=0o700, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".", delete=False) as file:
            file.write(body)
            file.flush()
            os.fsync(file.fileno())
        os.replace(file.name, path)

    def get(self, kind, number):
        path = self.folder / kind / f"{number}.json"
        return json.loads(path.read_text(encoding="utf-8")) if path.exists() else None

    def numbers(self):
        return sorted(one.stem for one in (self.folder / "people").glob("*.json"))

    def number(self, person):
        return next((one for one in self.numbers() if self.get("people", one)["person"] == person), None)

    def name(self, number):
        papers = self.get("signed", number)
        return papers[-1]["signed"].get("name", "a guest") if papers else "?"

    def takes(self, number):
        files = sorted((self.folder / "recordings" / number).glob("*.json"))
        # A resend can replace a lost pair even when its description survived.
        if self.of == "talk":
            files = [one for one in files if all(one.with_suffix(ext).is_file() for ext in (".wav", ".mp4"))]
        return [json.loads(one.read_text(encoding="utf-8")) for one in files]

    def is_complete(self, number):
        """All 25 different steps for Talk, or the two samples, ten whispers and silence for Whisper."""
        if self.of == "talk":
            takes = self.takes(number)
            return (len(takes) == len(TALK_STEPS) and not self.missing(number)
                    and {talk_step(take) for take in takes} == TALK_STEPS
                    and len({take["language"] for take in takes}) == 1)
        takes = [take for take in self.takes(number) if take.get("channels") == 3]
        beside = [take for take in takes if take["kind"] == "whisper" and -4 <= take["noise"].get("under", 99) <= 12]
        return sorted(take["kind"] for take in takes) == ROUND and len(beside) >= 4

    def missing(self, number):
        """How many recordings left the person's device and are not here."""
        about = self.get("people", number)
        return 0 if about.get("left") else len(set(about["all"]) - {take["id"] for take in self.takes(number)})

    def receive(self, path, is_try=False):
        """Takes one file in. Gives what to say about it, and whose it was."""
        parcel = Parcel(path)
        letter = parcel.letter
        if letter.get("round") != self.of:
            if letter.get("round") in ("whisper", "talk"):
                other = letter["round"]
                raise Unreadable(f"it is from the {other} round, which has other papers: use --{other}s")
            raise Unreadable(f"it is not from the {self.of or 'voice'} round")
        number = self.number(letter["person"])
        if letter.get("delete"):
            said = self.forget(number) if number else self.refuse(letter["person"])
            parcel.remove()
            return said, number
        if letter["person"] in self.withdrawn():
            parcel.remove()
            return "Somebody took the consent back before this file came, so it was deleted and not taken in.", None
        if number and self.get("people", number).get("left"):
            parcel.remove()
            return f"{number} took the consent back before, so this file was deleted and not taken in.", number
        if letter.get("try") and not is_try:
            raise Unreadable("it comes from a try, and its documents have blanks")
        try:
            # Who was invited signed two papers with a name. A guest agreed to one page, without a name.
            is_guest = "agreed" in letter
            signed, takes, everything = letter["agreed" if is_guest else "signed"], letter["takes"], letter["all"]
            is_right = signed["text"].strip() and signed["time"] if is_guest else signed["name"].isprintable() and signed["documents"]
            if self.of == "talk":
                if is_guest or signed["language"] not in ("en", "ru") or [doc["id"] for doc in signed["documents"]] != ["talk"]:
                    raise ValueError
            if not (is_right and all(UUID.fullmatch(one) for one in everything) and all(UUID.fullmatch(take["id"]) and take["seconds"] >= 0 for take in takes)):
                raise ValueError
        except (AttributeError, KeyError, TypeError, ValueError):
            raise Unreadable("it is not signed, or its list is broken") from None

        notes = []
        marks = {**({"guest": True} if is_guest else {}), **({"try": True} if letter.get("try") else {})}
        if not number:
            number = f"{int(max(self.numbers(), key=int, default=0)) + 1:03d}"
            same = next((one for one in self.numbers() if not is_guest and self.name(one).casefold() == signed["name"].casefold()), None)
            if same:
                notes.append(f"{same} has the same name. If it is the same person on another device, that is fine.")
            about = {"person": letter["person"], "since": now(), "all": [], **marks}
        else:
            about = self.get("people", number)
        self.put(self.folder / "people" / f"{number}.json", {**about, "all": sorted({*about["all"], *everything})})
        papers = self.get("signed", number) or []
        if signed not in [one["signed"] for one in papers]:
            self.put(self.folder / "signed" / f"{number}.json", [*papers, {"received": now(), "signed": signed}])

        folder = self.folder / "recordings" / number
        here = {take["id"] for take in self.takes(number)}
        fresh, damaged = [], 0
        for take in takes:
            if take["id"] in here:
                continue
            sound = parcel.sound(take)
            try:
                film = parcel.film(take)
                if self.of == "talk" and (not film or not filmed(take, signed["language"])):
                    sound = None
            except (KeyError, TypeError, ValueError):
                sound = None
            if sound is None:
                damaged += 1
                continue
            about = {name: value for name, value in take.items() if name not in ("bytes", "crc")}
            if film is not None:
                self.put(folder / f"{take['id']}.mp4", film)
                about["film"] = {name: value for name, value in take["film"].items() if name not in ("bytes", "crc")}
            self.put(folder / f"{take['id']}.wav", sound)
            self.put(folder / f"{take['id']}.json", {**about, "person": number, "received": now(), **marks})
            fresh.append(take)

        minutes = sum(take["seconds"] for take in fresh) / 60
        name = self.name(number)
        said = f"{number}, {name}: {len(fresh)} new recordings, {minutes:.1f} minutes." if fresh else f"{number}, {name}: nothing new, all of it was here."
        if is_guest:
            notes.append("Please listen before it teaches, and delete the letter that brought it: the page promised that.")
        if damaged:
            notes.append(f"{damaged} recordings in it are damaged, so the file stays where it is.")
        else:
            parcel.remove()
        return "\n   ".join([said, *notes]), number

    def withdrawn(self):
        path = self.folder / "withdrawn.json"
        return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}

    def refuse(self, person):
        """The note was faster than the file: whatever comes from this person later is deleted as well."""
        self.put(self.folder / "withdrawn.json", {**self.withdrawn(), person: now()})
        return "Somebody took the consent back, and nothing of theirs is here. A file of theirs that still comes will be deleted."

    def forget(self, number):
        """Deletes every recording of a person. The papers stay, with the day they ended."""
        name, count = self.name(number), len(self.takes(number))
        folder = self.folder / "recordings" / number
        if self.of == "talk":
            if folder.exists():
                shutil.rmtree(folder)
            self.forget_labels(number)
        else:
            shutil.rmtree(folder, ignore_errors=True)
        self.put(self.folder / "people" / f"{number}.json", {**self.get("people", number), "left": now()})
        papers = self.get("signed", number)
        if papers:
            papers[-1]["withdrawn"] = now()
            self.put(self.folder / "signed" / f"{number}.json", papers)
        return (f"{number}, {name}, took the consent back: {count} recordings were deleted here."
                f"\n   Please delete them in your chat with them, on your backup disk, and in every copy made for {'the comparison, published ones too' if self.of == 'whisper' else 'teaching too'}.")

    def forget_labels(self, number):
        """A label page may still be open. Finish any write before removing this person's rows."""
        labels = self.folder / "labels"
        if not labels.exists():
            return
        lock = os.open(labels, os.O_RDONLY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            for path in labels.glob("*.tsv"):
                lines = path.read_bytes().splitlines(keepends=True)
                self.put(path, b"".join(row for row in lines if not row.startswith(number.encode() + b"\t")))
        finally:
            os.close(lock)

    def films(self):
        """All films that are still here, with the day each of them came."""
        return [(self.folder / "recordings" / number / f"{take['id']}.mp4", take["received"]) for number in self.numbers() for take in self.takes(number) if (self.folder / "recordings" / number / f"{take['id']}.mp4").exists()]

    def forget_films(self):
        """Deletes every film. What a recording says about its film stays: it holds no picture."""
        films = self.films()
        for path, _ in films:
            path.unlink()
        return f"{len(films)} films were deleted here.\n   Please delete them on your backup disk and in every copy made for the comparison too." if films else "There are no films here."


def arrived(downloads, of=None):
    """What the app made and somebody saved, also when a messenger has a folder of its own there."""
    name = f"ramble-{of or 'voice'}-*"
    found = {*downloads.glob(name), *downloads.glob(f"*/{name}")} - {*downloads.glob(f"{name}/*")}
    # A download that still runs is a file, or in Safari a folder, with a longer ending.
    return sorted(one for one in found if (one.suffix == "" if one.is_dir() else one.suffix == ".zip"))


def main(given=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--folder", type=Path, help="where everything lies (~/Ramble Voices, ~/Ramble Whispers, ~/Ramble Talks)")
    rounds = parser.add_mutually_exclusive_group()
    rounds.add_argument("--talks", dest="of", action="store_const", const="talk", help="the files of the talk round")
    rounds.add_argument("--whispers", dest="of", action="store_const", const="whisper", help="the files of the whisper round")
    does = parser.add_subparsers(dest="does", required=True)
    one = does.add_parser("receive")
    one.add_argument("file", type=Path, nargs="*")
    one.add_argument("--downloads", type=Path, default=Path.home() / "Downloads")
    one.add_argument("--try", dest="is_try", action="store_true", help="take in files of the try as well")
    does.add_parser("list")
    does.add_parser("forget-films")
    one = does.add_parser("forget")
    one.add_argument("number")
    given = parser.parse_args(given)
    os.umask(0o077)
    if given.of == "talk" and given.does == "forget-films":
        parser.error("use forget NUMBER for a withdrawal from the talk round")
    shelf = Shelf(given.folder or {None: HOME, "whisper": WHISPERS, "talk": TALKS}[given.of], given.of)

    if given.does == "receive":
        files = given.file or arrived(given.downloads, given.of)
        if not files:
            print(f"Nothing new in {given.downloads}.")
        well, whose = True, set()
        for path in files:
            try:
                said, number = shelf.receive(path, given.is_try)
                whose.add(number)
                print(said)
            except Unreadable as error:
                well = False
                print(f"{path.name} was not taken in: {error}. It stays where it is.")
        for number in sorted(whose - {None}):
            missing = shelf.missing(number)
            if missing:
                well = False
                print(f"{number}, {shelf.name(number)}: {missing} recordings never arrived whole. Please ask them to open the app and press “Send it again”.")
        return 0 if well else 1
    if given.does == "forget":
        if given.number not in shelf.numbers():
            print(f"There is no {given.number}.")
            return 1
        print(shelf.forget(given.number))
        return 0
    if given.does == "forget-films":
        print(shelf.forget_films())
        return 0
    for number in shelf.numbers():
        takes = shelf.takes(number)
        state = "took the consent back" if shelf.get("people", number).get("left") else f"{len(takes)} recordings, {sum(take['seconds'] for take in takes) / 60:.1f} minutes, {shelf.missing(number)} missing"
        print(f"{number}  {shelf.name(number)}  {state}{', complete' if shelf.is_complete(number) else ''}")
    if shelf.of:
        print(f"Complete: {sum(map(shelf.is_complete, shelf.numbers()))}.")
    films = shelf.films() if shelf.of == "whisper" else []
    if films:
        print(f"{len(films)} films of faces, the oldest since {min(day for _, day in films)[:10]}. They go with forget-films once the comparison is counted.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
