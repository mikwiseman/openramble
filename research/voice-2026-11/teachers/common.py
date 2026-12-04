"""What every teacher script shares: the test sets, where outputs go, and the memory check.

A set is a slice of one inputs file (the scorecard's format: a JSON object of suites,
each a list of {"id", "language", "path", "reference"}), cut to one language, so a
model always gets a language hint that matches every clip it hears.
"""
from __future__ import annotations

import atexit
import json
import os
import re
import subprocess
import unicodedata
import wave
from pathlib import Path

HOME = Path.home()
HERE = Path(__file__).resolve().parent
RESULTS = HERE / "results"
VOICE = HOME / ".openramble/voice"
TEACHERS = VOICE / "teachers"  # downloaded model files, one folder per model
OUT = TEACHERS / "out"  # transcripts, one folder per model, one JSON-lines file per set
CLI = Path(os.environ.get("TCPP_BUILD", VOICE / "train/tcpp-build")) / "bin" / "transcribe-cli"
THREADS = os.environ.get("TRAIN_THREADS", "6")

INPUTS = {
    "scorecard": VOICE / "scorecard-root/scorecard-inputs.json",
    "ru": VOICE / "boards/ru/inputs.json",
    "noise": VOICE / "boards/noise/inputs.json",
    "he": VOICE / "boards/he/inputs.json",  # written by make_he_inputs.py
}

# name: (inputs file, suite in that file, language)
SETS = {
    "en_fleurs": ("scorecard", "fleurs_full", "en"),
    "ru_fleurs": ("scorecard", "fleurs_full", "ru"),
    "ruls": ("ru", "ruls", "ru"),
    "golos_farfield": ("ru", "golos_farfield", "ru"),
    "golos_crowd": ("ru", "golos_crowd", "ru"),
    "sova_devices": ("ru", "sova_devices", "ru"),
    "he_fleurs": ("he", "he_fleurs", "he"),
    "pink5_en": ("noise", "pink5", "en"),
    "pink5_ru": ("noise", "pink5", "ru"),
    "voice5_en": ("noise", "voice5", "en"),
    "voice5_ru": ("noise", "voice5", "ru"),
}
SETS_OF = {lang: [name for name, (_, _, l) in SETS.items() if l == lang] for lang in ("en", "ru", "he")}

# The crowd board (boards/crowd_conditions.py). Added after SETS_OF, so "en" and "ru" still mean
# the bake-off's own sets; "crowd_en" and "crowd_ru" are every crowd condition of a language.
INPUTS["crowd"] = VOICE / "boards/crowd/inputs.json"
CROWD = ("far1_5", "cross5", "babble4_10", "babble4_5", "babble4_0", "babble8_5", "only_far1", "only_babble4",
         "after15", "after10", "before15")
for _language in ("en", "ru"):
    SETS.update({f"{c}_{_language}": ("crowd", c, _language) for c in CROWD})
    SETS_OF[f"crowd_{_language}"] = [f"{c}_{_language}" for c in CROWD]

# The crowd gate (boards/crowd_conditions.py --gate): the same conditions on the 1,029 FLEURS clips
# whose sentence is not in the test. The gate decides the trials, and the sets above stay the test.
INPUTS["crowd_gate"] = VOICE / "boards/crowd-gate/inputs.json"
for _language in ("en", "ru"):
    SETS.update({f"gate_{c}_{_language}": ("crowd_gate", c, _language) for c in CROWD})

# Google SVQ (boards/svq.py): a set is one language in one condition, e.g. svq_background_speech_en.
INPUTS["svq"] = VOICE / "boards/svq/inputs.json"
SVQ = ("clean", "background_speech", "media_noise", "traffic_noise")
for _language in ("en", "ru"):
    SETS.update({f"svq_{c}_{_language}": ("svq", f"{_language}_{c}", _language) for c in SVQ})
    SETS.update({f"svq_{c}_sample_{_language}": ("svq", f"{_language}_{c}_sample", _language) for c in SVQ})


def clips(set_name: str) -> list[dict]:
    source, suite, language = SETS[set_name]
    rows = json.loads(INPUTS[source].read_text())[suite]
    return [r for r in rows if r["language"] == language]


_DURATIONS: dict | None = None
_DURATIONS_FILE = TEACHERS / "durations.json"


def duration(path: str) -> float:
    """Seconds of audio in a WAV file, cached across runs. The cache is written once, when the
    program ends: a set of thousands of new clips would otherwise rewrite it for every clip."""
    global _DURATIONS
    if _DURATIONS is None:
        _DURATIONS = json.loads(_DURATIONS_FILE.read_text()) if _DURATIONS_FILE.exists() else {}
        known = len(_DURATIONS)

        def keep() -> None:
            if len(_DURATIONS) > known:
                _DURATIONS_FILE.parent.mkdir(parents=True, exist_ok=True)
                _DURATIONS_FILE.write_text(json.dumps(_DURATIONS))

        atexit.register(keep)
    if path not in _DURATIONS:
        with wave.open(path) as w:
            _DURATIONS[path] = w.getnframes() / w.getframerate()
    return _DURATIONS[path]


def free_gb() -> float:
    """Memory the system reports as free, in GB (memory_pressure's free percentage of RAM)."""
    text = subprocess.run(["memory_pressure"], capture_output=True, text=True).stdout
    percent = int(re.search(r"free percentage: (\d+)%", text).group(1))
    total = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout)
    return total * percent / 100 / 1e9


def swap_used_gb() -> float:
    text = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout
    return float(re.search(r"used = ([\d.]+)M", text).group(1)) / 1000


def script_of(text: str) -> str | None:
    """The alphabet most letters of a text are in: latin, cyrillic, hebrew, other, or None."""
    counts: dict[str, int] = {}
    for ch in text:
        if ch.isalpha():
            name = unicodedata.name(ch, "")
            kind = next((k for k in ("LATIN", "CYRILLIC", "HEBREW") if name.startswith(k)), "OTHER")
            counts[kind] = counts.get(kind, 0) + 1
    if not counts:
        return None
    return max(counts, key=counts.get).lower()


EXPECTED_SCRIPT = {"en": "latin", "ru": "cyrillic", "he": "hebrew"}


def read_jsonl(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
