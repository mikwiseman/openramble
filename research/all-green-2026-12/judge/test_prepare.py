import io
import tarfile
import unittest

from stage_fleurs import select


class FloorTests(unittest.TestCase):
    def test_only_unique_test_sentences_and_matching_names(self):
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
            for name in ("test/skip.wav", "test/a.wav", "test/b.wav", "test/c.wav"):
                info = tarfile.TarInfo(name)
                info.size = 2
                archive.addfile(info, io.BytesIO(b"ok"))
        manifest = {"a.wav": "A", "b.wav": "A!", "c.wav": "B"}
        buffer.seek(0)
        rows = list(select(buffer, manifest, 2))
        self.assertEqual([x[0] for x in rows], ["a.wav", "c.wav"])
        buffer.seek(0)
        with self.assertRaises(ValueError):
            list(select(buffer, manifest, 3))

    def test_mix_keeps_source_identity_and_pause_audio_equal(self):
        import numpy as np
        import stage_fleurs
        samples = np.sin(np.arange(1600) * 0.1) / 4
        voices = [np.roll(samples, n) for n in (4, 33, 72, 179)]
        mixed = stage_fleurs.conditions(samples, voices, np.random.default_rng(42))
        self.assertEqual(set(mixed), {"N1", "N3", "N5", "N6", "N6a"})
        for talk, pause in (("N1", "N3"), ("N6a", "N5")):
            foreground = mixed[talk] - mixed[pause]
            ratio = 20 * np.log10(np.linalg.norm(foreground)/np.linalg.norm(mixed[pause]))
            self.assertAlmostEqual(ratio, 5, places=5)

    def test_quiet_alias_requires_same_recording_and_reference(self):
        from stage_fleurs import quiet_aliases
        rows = [dict(id="ab", reference="Hello", audio_sha256="a"*64)]
        full = [dict(rows[0], id="cd")]
        self.assertEqual(quiet_aliases(rows, full), {"a"*64: "cd"})
        for bad in [full*2, [], [dict(full[0], reference="Other")], [dict(full[0], audio_sha256="b"*64)]]:
            with self.assertRaises(ValueError):
                quiet_aliases(rows, bad)
