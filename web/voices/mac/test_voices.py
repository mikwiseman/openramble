"""The files of the app, whole, broken, late, twice, and with a note to delete."""

import contextlib
import io
import json
import re
import tempfile
import unittest
import unittest.mock
import uuid
import wave
import zipfile
import zlib
from pathlib import Path

import voices

ANNA, BORIS = str(uuid.uuid4()), str(uuid.uuid4())
PAPERS = {"version": "1", "language": "en", "name": "Anna Example", "documents": [{"id": "data", "text": "I agree.", "signature": "M0 0L1 1"}]}


def sound(rate=48000, seconds=2, channels=1):
    body = io.BytesIO()
    with wave.open(body, "wb") as made:
        made.setparams((channels, 2, rate, 0, "NONE", ""))
        made.writeframes(b"\1\2" * int(rate * seconds) * channels)
    return body.getvalue()


class MacTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.downloads = Path(folder.name) / "Downloads"
        self.downloads.mkdir()
        self.box = Path(folder.name) / "box"

    def file(self, name="1", person=ANNA, takes=1, before=(), spoil=(), folder=None, kind="voice", filmed=False, steps=(), under=5, sounds=(), seconds=(), **letter):
        """A file as the app makes it. Gives the names of the recordings in it."""
        ids = [str(uuid.uuid4()) for _ in range(takes)] if isinstance(takes, int) else takes
        channels = 3 if steps else 1
        sounds = {**{one: sound(channels=channels) for one in ids}, **dict(sounds)}
        films = {one: b"film of " + one.encode() for one in ids} if filmed else {}
        about = [{"id": one, "kind": "read", "text": "Hello.", "rate": 48000, "channels": channels, "bits": 16, "seconds": dict(seconds).get(one, 2), "bytes": len(sounds[one]), "crc": zlib.crc32(sounds[one]), **({"film": {"began": -0.1, "bytes": len(films[one]), "crc": zlib.crc32(films[one])}} if filmed else {})} for one in ids]
        for one, step in zip(about, steps):
            one.update(kind=step, noise={"kind": "talkers", "under": under})
        whole = {"version": 1, "person": person, "signed": PAPERS, "takes": about, "all": [*before, *ids], **letter}
        path = (folder or self.downloads) / f"ramble-{kind}-{person[:4]}-{name}.zip"
        with zipfile.ZipFile(path, "w") as made:
            made.writestr(f"{path.stem}/voices.json", json.dumps(whole))
            for one in ids:
                made.writestr(f"{path.stem}/{one}.wav", b"RIFF" + sounds[one][4:-2] + b"\0\0" if one in spoil and not filmed else sounds[one])
                if filmed:
                    made.writestr(f"{path.stem}/{one}.mp4", b"torn" if one in spoil else films[one])
        return ids

    def run_it(self, *given):
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            code = voices.main(["--folder", str(self.box), *given])
        return code, said.getvalue()

    def receive(self, *given):
        return self.run_it("receive", "--downloads", str(self.downloads), *given)

    def left(self):
        return [one.name for one in self.downloads.iterdir()]

    def kept(self, number="001"):
        return sorted(one.stem for one in (self.box / "recordings" / number).glob("*.wav"))

    def test_a_file_is_checked_sorted_and_removed(self):
        ids = self.file(takes=2)
        code, said = self.receive()
        self.assertEqual((code, said), (0, "001, Anna Example: 2 new recordings, 0.1 minutes.\n"))
        self.assertEqual((self.kept(), self.left()), (sorted(ids), []))
        about = json.loads((self.box / "recordings/001" / f"{ids[0]}.json").read_text())
        self.assertEqual((about["person"], about["text"]), ("001", "Hello."))
        self.assertEqual((self.box / "recordings/001" / f"{ids[0]}.wav").read_bytes(), sound())
        # The name stands only with the papers.
        self.assertEqual([one for one in self.box.rglob("*") if one.is_file() and b"Anna" in one.read_bytes()], [self.box / "signed/001.json"])

    def test_files_come_twice_out_of_turn_and_from_several_people(self):
        first = self.file("1")
        second = self.file("2", before=first)
        self.file("1", person=BORIS, signed={**PAPERS, "name": "Boris Example"})
        (self.downloads / f"ramble-voice-{ANNA[:4]}-1.zip").rename(self.downloads / f"ramble-voice-{ANNA[:4]}-9.zip")
        self.assertEqual(self.receive()[0], 0)
        self.file("2 (1)", takes=second, before=first)
        code, said = self.receive()
        self.assertEqual(code, 0)
        self.assertIn("nothing new", said)
        self.assertEqual(self.left(), [])
        code, said = self.run_it("list")
        self.assertEqual(sorted(line.split("  ", 1)[1] for line in said.splitlines()), ["Anna Example  2 recordings, 0.1 minutes, 0 missing", "Boris Example  1 recordings, 0.0 minutes, 0 missing"])

    def test_a_lost_file_is_noticed_and_sent_again(self):
        lost = [str(uuid.uuid4())]
        self.file("2", before=lost)
        code, said = self.receive()
        self.assertEqual(code, 1)
        self.assertIn("1 recordings never arrived whole. Please ask them to open the app and press “Send it again”.", said)
        self.file("3", takes=lost)
        self.assertEqual(self.receive()[0], 0)
        self.assertEqual(len(self.kept()), 2)

    def test_a_damaged_recording_keeps_the_file_and_the_rest_goes_in(self):
        ids = [str(uuid.uuid4()) for _ in range(3)]
        self.file(takes=ids, spoil=ids[:1])
        code, said = self.receive()
        self.assertEqual(code, 1)
        self.assertIn("1 recordings in it are damaged", said)
        self.assertEqual((self.kept(), len(self.left())), (sorted(ids[1:]), 1))
        self.file("2", takes=ids)
        self.assertEqual((self.receive()[0], self.kept()), (0, sorted(ids)))
        # Now that everything is here, the damaged file goes as well.
        self.assertEqual((self.receive()[0], self.left()), (0, []))

    def test_a_folder_that_a_mac_unpacked_is_as_good(self):
        ids = self.file()
        path = next(self.downloads.iterdir())
        with zipfile.ZipFile(path) as made:
            made.extractall(self.downloads)
        path.unlink()
        self.assertEqual(self.receive()[0], 0)
        self.assertEqual((self.kept(), self.left()), (ids, []))

    def test_a_messengers_own_folder_is_looked_into_and_half_a_download_is_not(self):
        (self.downloads / "Telegram Desktop").mkdir()
        ids = self.file(folder=self.downloads / "Telegram Desktop")
        for name in ("ramble-voice-1234-1.zip.crdownload", "holiday.zip"):
            (self.downloads / name).write_bytes(b"half")
        (self.downloads / "ramble-voice-1234-2.zip.download").mkdir()
        self.assertEqual(self.receive()[0], 0)
        self.assertEqual((self.kept(), len(self.left())), (ids, 4))

    def test_what_is_not_from_the_app_stays_where_it_is(self):
        self.file("1", signed=None)
        self.file("2", takes=["../../../outside"])
        self.file("3", version=2)
        self.file("4", signed={**PAPERS, "name": "Anna\x1b[2J"})
        whole = self.downloads / f"ramble-voice-{ANNA[:4]}-5.zip"
        self.file("5")
        whole.write_bytes(whole.read_bytes()[:9000])
        (self.downloads / "ramble-voice-aaaa-1.zip").write_bytes(b"nothing")
        code, said = self.receive()
        self.assertEqual((code, said.count("was not taken in"), len(self.left())), (1, 6, 6))
        self.assertEqual([one for one in self.box.rglob("*") if one.is_file()], [])

    def test_a_try_is_taken_in_only_when_asked_and_says_so(self):
        ids = self.file(**{"try": True})
        code, said = self.receive()
        self.assertEqual((code, self.kept()), (1, []))
        self.assertIn("documents have blanks", said)
        self.assertEqual(self.receive("--try")[0], 0)
        self.assertTrue(json.loads((self.box / "recordings/001" / f"{ids[0]}.json").read_text())["try"])

    def test_a_note_deletes_everything_of_one_person_and_a_late_file_too(self):
        self.file("1")
        boris = self.file("1", person=BORIS, signed={**PAPERS, "name": "Boris Example"})
        self.receive()
        anna, other = ("001", "002") if ANNA < BORIS else ("002", "001")
        self.file("delete", takes=0, delete=True)
        self.file("2")
        code, said = self.receive()
        self.assertEqual(code, 0)
        self.assertIn(f"{anna}, Anna Example, took the consent back: ", said)
        self.assertEqual((self.kept(anna), self.kept(other), self.left()), ([], boris, []))
        self.assertIn("withdrawn", json.loads((self.box / f"signed/{anna}.json").read_text())[0])
        self.file("3")
        self.assertIn("deleted and not taken in", self.receive()[1])
        self.assertEqual((self.kept(anna), self.left()), ([], []))

    def test_a_note_that_is_faster_than_the_file_is_remembered(self):
        self.file("delete", takes=0, delete=True)
        self.assertIn("nothing of theirs is here", self.receive()[1])
        self.file("1")
        boris = self.file("1", person=BORIS, signed={**PAPERS, "name": "Boris Example"})
        self.assertIn("deleted and not taken in", self.receive()[1])
        self.assertEqual((self.kept(), self.kept("002"), self.left()), (boris, [], []))

    def test_a_take_that_lost_a_second_is_damaged_and_the_others_are_not(self):
        ids = [str(uuid.uuid4()) for _ in range(4)]
        # An empty one, one that lost half of itself before the file was made, and one that lost very little.
        self.file(takes=ids, sounds={ids[0]: sound(seconds=0), ids[1]: sound(seconds=1), ids[2]: sound(seconds=1.98)}, seconds={ids[0]: 0}, kind="whisper", round="whisper")
        code, said = self.run_it("--whispers", "receive", "--downloads", str(self.downloads))
        self.assertEqual((code, self.kept()), (1, ids[3:]))
        self.assertIn("3 recordings in it are damaged", said)

    def test_a_guest_has_no_name_and_is_marked(self):
        page = {"version": "1", "language": "en", "text": "Share this recording?", "time": "2026-12-24T09:00:00Z"}
        ids = self.file(signed=None, agreed=page)
        code, said = self.receive()
        self.assertEqual((code, self.kept(), self.left()), (0, ids, []))
        self.assertIn("001, a guest: 1 new recordings", said)
        self.assertIn("listen before it teaches", said)
        self.assertTrue(json.loads((self.box / "recordings/001" / f"{ids[0]}.json").read_text())["guest"])
        self.assertEqual(json.loads((self.box / "signed/001.json").read_text())[0]["signed"], page)
        self.file("2", person=BORIS, signed=None, agreed={**page, "text": " "})
        self.assertIn("not signed", self.receive()[1])
        self.file("delete", takes=0, delete=True)
        self.receive()
        self.assertEqual(self.kept(), [])

    def test_a_file_that_would_fill_the_disk_is_not_opened(self):
        self.file()
        with unittest.mock.patch.object(voices, "LARGEST_FILE", 1000):
            self.assertIn("far larger", self.receive()[1])
        self.assertEqual(self.kept(), [])

    def test_whispers_and_voices_never_lie_in_one_folder(self):
        self.file()
        self.file(kind="whisper", round="whisper", person=BORIS)
        self.assertEqual(self.receive()[0], 0)
        self.assertEqual(len(self.left()), 1)
        whisper = self.downloads / self.left()[0]
        self.assertIn("use --whispers", self.run_it("receive", str(whisper))[1])
        self.assertEqual(len(self.kept()), 1)
        self.box = self.box.with_name("whispers")
        self.assertEqual(self.run_it("--whispers", "receive", "--downloads", str(self.downloads))[0], 0)
        self.assertEqual((len(self.kept()), self.left()), (1, []))
        self.file()
        self.assertIn("not from the whisper round", self.run_it("--whispers", "receive", str(self.downloads / self.left()[0]))[1])

    def test_a_film_lies_beside_its_sound_until_the_count_is_over(self):
        ids = [str(uuid.uuid4()) for _ in range(3)]
        self.file(takes=ids, filmed=True, spoil=ids[2:], kind="whisper", round="whisper")
        code, said = self.run_it("--whispers", "receive", "--downloads", str(self.downloads))
        # A recording without its film can't be counted, so it is asked for again.
        self.assertEqual((code, self.kept()), (1, sorted(ids[:2])))
        self.assertIn("1 recordings in it are damaged", said)
        folder = self.box / "recordings/001"
        self.assertEqual((folder / f"{ids[0]}.mp4").read_bytes(), b"film of " + ids[0].encode())
        self.assertEqual(json.loads((folder / f"{ids[0]}.json").read_text())["film"], {"began": -0.1})
        self.assertRegex(self.run_it("--whispers", "list")[1], r"2 films of faces, the oldest since 20\d\d-\d\d-\d\d\.")
        self.assertIn("2 films were deleted here", self.run_it("--whispers", "forget-films")[1])
        self.assertEqual((list(self.box.rglob("*.mp4")), self.kept()), ([], sorted(ids[:2])))
        self.assertIn("no films", self.run_it("--whispers", "forget-films")[1])
        self.assertNotIn("films", self.run_it("--whispers", "list")[1])

    def test_the_list_says_who_is_complete(self):
        steps = ["aloud", "lesson", *["whisper"] * 10, "silent"]
        # The second lost a sentence on the way, and the phone of the third was too soft.
        for person, have, under in ((ANNA, steps, 5), (BORIS, [*steps[:-2], "silent"], 5), ("c" * 8 + ANNA[8:], steps, 13)):
            self.file(person=person, takes=len(have), steps=have, under=under, kind="whisper", round="whisper")
        self.assertEqual(self.run_it("--whispers", "receive", "--downloads", str(self.downloads))[0], 0)
        said = self.run_it("--whispers", "list")[1]
        self.assertEqual(len(re.findall(r"13 recordings, .*, complete\n", said)), 1)
        self.assertRegex(said, r"12 recordings, .* missing\n")
        self.assertIn("Complete: 1.\n", said)

    def test_a_letter_is_as_good_as_the_note(self):
        self.file()
        self.receive()
        self.assertEqual(self.run_it("forget", "7")[0], 1)
        self.assertEqual(self.run_it("forget", "001")[0], 0)
        self.assertEqual(self.kept(), [])
        self.assertIn("took the consent back", self.run_it("list")[1])


if __name__ == "__main__":
    unittest.main()
