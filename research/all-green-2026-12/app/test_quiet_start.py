"""Exercise the actual mix, peak ceiling and saved Float32 controls with synthetic PCM."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import recordings


def prepare_group(root, first, suite="full", clean_excluding=()):
    sources = {}

    def clip(speaker, pcm):
        key = str(len(sources))
        sources[key] = pcm
        return dict(id=key, reference=key, speaker=speaker, language="en", locale="en",
                    condition="clean", seconds=len(pcm) / 16000)

    def flat(value, seconds=3):
        return np.full(seconds * 16000, value, dtype="<f4")

    middle = flat(.01)
    middle[0] = 1  # Force the common peak ceiling.
    group = [[clip(0, first), clip(0, flat(-.2)), clip(0, flat(.1))],
             [clip(1, middle), clip(1, flat(.3, 8)), clip(1, flat(.2))],
             [clip(2, flat(.4))]]
    with patch.object(recordings, "groups", return_value=[group]), \
            patch.object(recordings, "read_wav", side_effect=lambda path: sources[path.stem]):
        recordings.prepare(root.parent, root, suite, clean_excluding=clean_excluding)
    truth = json.loads((root / "truth.json").read_bytes())
    return {trial["kind"]: np.fromfile(root / (key + ".f32"), dtype="<f4")
            for key, trial in truth.items() if trial["kind"] in ("switch", "quiet-start")}


class QuietStartTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.first = np.zeros(48000, dtype="<f4")
        self.first[40 * 320:] = .25

    def check_envelope(self, s):
        baseline = prepare_group(self.root / "baseline", self.first, "switch")["switch"]
        takes = prepare_group(self.root / "full", self.first)
        switch, quiet = takes["switch"], takes["quiet-start"]
        self.assertTrue(switch.tobytes() == baseline.tobytes())
        self.assertTrue(quiet.tobytes() != switch.tobytes(), "duplicate switch audio")

        def power(x):
            return np.mean(np.square(x[s:s + 4800], dtype=np.float64))

        self.assertAlmostEqual(10 * np.log10(power(quiet) / power(switch)), -28, delta=.2)
        expected = switch.copy()
        expected[:s + 4800] *= np.float32(.04)
        expected[s + 4800:s + 8000] *= np.linspace(.04, 1, 3200, dtype="<f4")
        self.assertTrue(quiet.tobytes() == expected.tobytes())

    def test_silent_lead_in_uses_final_switch_without_rescaling(self):
        # The first valid window starts one block before four active blocks.
        self.check_envelope(39 * 320)

    def test_immediate_speech_does_not_raise_the_rest(self):
        self.first[:4800] = .25
        self.check_envelope(0)

    def test_exactly_500_ms_from_onset_is_enough(self):
        self.first[:-24 * 320] = 0
        self.check_envelope(len(self.first) - 8000)

    def test_pilot_and_short_suite_keep_the_original_mix(self):
        for suite, exclude in (("full", None), ("screen", ()), ("screen", None)):
            takes = prepare_group(self.root / (suite + str(exclude)), self.first, suite, exclude)
            self.assertTrue(takes["switch"].tobytes() == takes["quiet-start"].tobytes())

    def test_rejects_transient_or_too_late_onset_in_first_turn(self):
        transient = np.zeros_like(self.first)
        transient[:3 * 320] = .25
        late = np.zeros_like(self.first)
        late[-24 * 320:] = .25
        for name, first in (("transient", transient), ("late", late[:-1])):
            with self.subTest(case=name), self.assertRaisesRegex(ValueError, "quiet-start"):
                prepare_group(self.root / name, first)
