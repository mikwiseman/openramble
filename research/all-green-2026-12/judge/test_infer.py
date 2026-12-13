"""Public evaluation export and per-clip teacher protocol."""
import unittest
from pathlib import Path
import tempfile


class InferTests(unittest.TestCase):
    def test_only_frozen_audio_without_text_or_personal_paths(self):
        from infer import validate
        row = dict(id="q", language="ru", measure="N2", audio_sha256="b"*64, frames=24000)
        validate([row])
        for bad in [dict(row, id=""), dict(row, reference="leak"), dict(row, path="/tmp"),
                    dict(row, frames=480001), dict(row, language="fi"), dict(row, measure="N4"),
                    dict(row, audio_sha256="..")]:
            with self.assertRaises(ValueError):
                validate([bad])
        with self.assertRaises(ValueError):
            validate([row,row])

    def test_streams_only_complete_and_valid_batches(self):
        from infer import answers
        rows = [dict(id="one"),dict(id="two")]
        self.assertEqual(list(answers(rows, ["", "hi"], {"revision": "a"}))[0]["text"], "")
        for bad in [["one"],["", None],["", "FAILED"], ["", "a", "b"]]:
            with self.assertRaises(ValueError):
                list(answers(rows, bad, {}))

    def test_allow_list_digest_and_exact_file_set(self):
        from infer import verify
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder)
            (p / "f").write_bytes(b"")
            files = {"f":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
            verify(p, files)
            (p / "other").touch()
            with self.assertRaises(ValueError):
                verify(p, files)
            (p / "other").unlink()
            (p / "f").write_text("changed")
            with self.assertRaises(ValueError):
                verify(p, files)

    def test_public_export_is_closed_to_extra_suites(self):
        from export_public import clip
        with tempfile.TemporaryDirectory() as work:
            import wave
            root = Path(work)
            p = root/"test.wav"
            with wave.open(str(p),"wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(16000)
                w.writeframes(b"\0"*32000)
            from infer import sha
            row = dict(id="test", language="ru", path=str(p), reference="keep private", audio_sha256=sha(p))
            candidate = clip(root,"N2",row)
            self.assertEqual(set(candidate), {"measure","language","id","frames","audio_sha256"})
            for measure, source in [("N4",root),("quiet",root/"other"),("N2",root/"other")]:
                with self.assertRaises(ValueError):
                    clip(source,measure,row)
