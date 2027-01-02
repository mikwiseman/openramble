"""Walk through the local page with a made-up film and in-memory HTTP requests."""

import base64
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

import label


class Labels(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        self.films = self.folder / "recordings/001"
        self.films.mkdir(parents=True)
        film = self.films / "secret.mp4"
        subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=12",
                        "-t", "11", "-c:v", "mpeg4", str(film)], check=True)
        for name, tone, seconds in [("secret", "light", 10.6), ("others", "plain", 5), ("sentence", None, 2)]:
            about = dict(id=name, kind="talk" if tone else "face", tone=tone, prompt="hidden", seconds=seconds,
                         film={"seconds": seconds}, person="001")
            (self.films / f"{name}.json").write_text(json.dumps(about))
            if name != "secret":
                (self.films / f"{name}.mp4").write_bytes(film.read_bytes())

    def ask(self, path, method="GET", status=200):
        host = "127.0.0.1:9000"
        request = f"{method} /{path} HTTP/1.0\r\nHost: {host}\r\nOrigin: http://{host}\r\n\r\n"
        response = io.BytesIO()
        client = SimpleNamespace(makefile=lambda *args: io.BytesIO(request.encode()), sendall=response.write)
        label.Page(client, ("127.0.0.1", 8000), self.server)
        headers, body = response.getvalue().split(b"\r\n\r\n", 1)
        self.assertIn(f" {status} ".encode(), headers)
        self.assertIn(b"no-store", headers)
        return body

    def test_six_pictures_no_names_revise_restart_and_count(self):
        self.server = SimpleNamespace(server_port=9000, session=label.Session(self.folder, "A"))
        self.assertIn(b"Backspace", self.ask(""))
        order = []
        for index in range(4):
            current = json.loads(self.ask("piece"))
            self.assertEqual((current["index"], current["total"]), (index, 4))
            image = base64.b64decode(current.pop("image"))
            self.assertNotRegex(str(current), "secret|hidden|light|plain|sentence|others|001/")
            shape = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                                             "-of", "csv=p=0", "-i", "pipe:0"], input=image)
            width, height = map(int, shape.split(b","))
            self.assertEqual(width, 2 * height)  # Six 4:3 pictures, three in a row, so that a face is large enough.
            self.ask(current["key"] + "/1", "POST", 204)
            rows = (self.folder / "labels/A.tsv").read_text().splitlines()
            self.assertEqual(len(rows), index + 1)
            order.append(rows[-1])
            self.server.session = label.Session(self.folder, "A")
        self.assertCountEqual(order, [f"001\t{take}\t{at}\t1" for take, at in [
            ("secret", 0), ("secret", 5), ("others", 0), ("sentence", 0)]])
        self.assertEqual(json.loads(self.ask("piece"))["index"], 4)
        self.ask("back", "POST", 204)
        self.assertEqual(json.loads(self.ask("piece"))["key"], current["key"])
        self.ask(current["key"] + "/2", "POST", 204)
        self.assertTrue((self.folder / "labels/A.tsv").read_text().endswith("\t2\n"))
        self.assertEqual(list(self.folder.rglob("*.jpg")), [])
        (self.folder / "labels/B.tsv").write_text("\n".join(reversed(order)) + "\n")
        said = subprocess.check_output([sys.executable, "-B", label.__file__, "--folder", str(self.folder), "--agree", "A", "B"], text=True)
        self.assertRegex(said, r"3 of 4 .*75")
        self.assertRegex(said, r"B.*light.*2 of 2 .*100")
        self.assertRegex(said, r"B.*plain.*1 of 1 .*100")


if __name__ == "__main__":
    unittest.main()
