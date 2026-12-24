"""The mailbox, asked the way the app asks it and the way a stranger might."""

import hashlib
import http.client
import json
import tempfile
import threading
import unittest
from pathlib import Path

import voices

TAKE = "0f0e0d0c-1111-4222-8333-444455556666"


class MailboxTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.server = voices.serve(self.folder, port=0, free=0)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.server.RequestHandlerClass.note = lambda *_: None
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.mailbox = self.server.RequestHandlerClass.mailbox
        self.number, self.code = self.mailbox.invite()

    def ask(self, method, path, body=None, code=None, headers=None):
        line = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=10)
        self.addCleanup(line.close)
        body = json.dumps(body).encode() if isinstance(body, dict) else body
        line.request(method, path, body, {"Authorization": f"Bearer {code or self.code}", **(headers or {})})
        answer = line.getresponse()
        return answer.status, json.loads(answer.read() or b"{}")

    def sign(self):
        self.assertEqual(self.ask("PUT", "/api/signed", {"name": "Anna Example", "version": "1"})[0], 200)

    def send(self, take=TAKE, sound=b"RIFF" + b"\1" * 200_000):
        status, answer = self.ask("PUT", f"/api/takes/{take}.wav", sound)
        self.assertEqual((status, answer["sha256"]), (200, hashlib.sha256(sound).hexdigest()))
        self.assertEqual(self.ask("PUT", f"/api/takes/{take}.json", {"name": "en-1", "seconds": 2.1})[0], 200)

    def test_a_person_signs_and_sends(self):
        self.sign()
        self.send()
        status, me = self.ask("GET", "/api/me")
        self.assertEqual(status, 200)
        self.assertEqual(me["signed"]["name"], "Anna Example")
        self.assertEqual(me["takes"], [{"id": TAKE, "name": "en-1", "part": None, "seconds": 2.1}])
        kept = json.loads((self.folder / "recordings" / self.number / f"{TAKE}.json").read_text())
        self.assertEqual(kept["person"], self.number)

    def test_the_name_stands_only_with_the_papers(self):
        self.sign()
        self.send()
        holding = [one for one in self.folder.rglob("*") if one.is_file() and b"Anna" in one.read_bytes()]
        self.assertEqual(holding, [self.folder / "signed" / f"{self.number}.json"])
        self.assertFalse(any(self.code.encode() in one.read_bytes() for one in self.folder.rglob("*") if one.is_file()))

    def test_a_stranger_gets_nothing(self):
        for method, path in [("GET", "/api/me"), ("PUT", "/api/signed"), ("PUT", f"/api/takes/{TAKE}.wav"), ("DELETE", "/api/me")]:
            self.assertEqual(self.ask(method, path, b"x", code="wrong")[0], 401)

    def test_nothing_is_taken_before_the_signature(self):
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"sound")[0], 403)
        self.assertEqual(list((self.folder / "recordings").rglob("*.wav")), [])

    def test_nothing_is_written_over(self):
        self.sign()
        self.send()
        self.send()
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"another sound")[0], 409)
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.json", {"name": "other", "seconds": 9})[0], 200)
        self.assertEqual(self.ask("GET", "/api/me")[1]["takes"][0]["name"], "en-1")
        self.assertEqual(self.ask("PUT", "/api/signed", {"name": "Somebody Else"})[0], 200)
        self.assertEqual(self.ask("GET", "/api/me")[1]["signed"]["name"], "Anna Example")

    def test_everything_goes_when_a_person_says_so_and_only_theirs(self):
        self.sign()
        self.send()
        _, other = self.mailbox.invite()
        self.assertEqual(self.ask("PUT", "/api/signed", {"name": "Boris Example"}, code=other)[0], 200)
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"his", code=other)[0], 200)
        self.assertEqual(self.ask("DELETE", "/api/me")[0], 200)
        me = self.ask("GET", "/api/me")[1]
        self.assertEqual((me["signed"], me["takes"]), (None, []))
        self.assertEqual([one.read_bytes() for one in self.folder.rglob("*.wav")], [b"his"])
        self.assertIn("withdrawn", json.loads((self.folder / "signed" / f"{self.number}.json").read_text())[0])
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"late")[0], 403)
        self.sign()
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"again")[0], 200)

    def test_a_full_disk_and_a_flood_are_turned_away(self):
        self.sign()
        self.mailbox.free = 1 << 60
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", b"sound")[0], 507)
        self.mailbox.free = 0
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.wav", None, headers={"Content-Length": str(1 << 40)})[0], 413)
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.json", b"[]")[0], 400)
        self.assertEqual(self.ask("PUT", f"/api/takes/{TAKE}.json", {"seconds": 1})[0], 409)

    def test_paths_out_of_the_folder_are_no_recordings(self):
        self.sign()
        for path in ["/api/takes/../../x.wav", f"/api/takes/{TAKE}.wav/../../y.wav", "/api/takes/abc.wav", "/../voices.py", "/"]:
            self.assertEqual(self.ask("PUT", path, b"sound")[0], 404)
        self.assertEqual(self.ask("GET", "/")[0], 404)

    def test_a_sound_that_broke_off_leaves_nothing(self):
        self.sign()
        line = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=10)
        line.putrequest("PUT", f"/api/takes/{TAKE}.wav")
        line.putheader("Authorization", f"Bearer {self.code}")
        line.putheader("Content-Length", "1000000")
        line.endheaders()
        line.send(b"half")
        line.sock.shutdown(1)
        self.assertEqual(line.getresponse().status, 400)
        line.close()
        self.assertEqual([one for one in (self.folder / "recordings" / self.number).iterdir()], [])


if __name__ == "__main__":
    unittest.main()
