"""measure.py's scores on made-up transcripts.

    uv run --quiet --with jiwer==4.0.0 --with pytest python -m pytest trials/tests/test_measure.py -q -p no:cacheprovider
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import measure  # noqa: E402


def test_edges_count_only_words_deleted_at_a_cut_end():
    clips = [
        {"id": "a", "reference": "one two three four five", "cut_start": True, "cut_end": False},   # first two lost
        {"id": "b", "reference": "one two three four five", "cut_start": False, "cut_end": True},   # last one lost
        {"id": "c", "reference": "one two three four five", "cut_start": False, "cut_end": False},  # not a cut end
        {"id": "d", "reference": "one two three", "cut_start": True, "cut_end": True},              # nothing out
        {"id": "e", "reference": "one two three four", "cut_start": True, "cut_end": True},         # inner loss only
    ]
    texts = {"a": "three four five", "b": "one two three four", "c": "three four five", "d": "", "e": "one three four"}
    edges = measure.edges(clips, texts)["edges"]
    assert edges["lost_at_start"] == 2 and edges["lost_at_end"] == 1 + 3
    assert edges["lost"] == 6 and edges["empty_outputs"] == 1 and edges["edge_clips"] == 4


def test_kept_counts_each_language_in_the_whole_output():
    clips = [{"id": "x", "parts": [{"language": "ru", "reference": "Мы строим дома."},
                                   {"language": "en", "reference": "As knowledge declined."}]}]
    result = measure.kept(clips, {"x": "мы строим дома as knowledge"})
    assert result["kept"]["ru"] == {"found": 3, "total": 3}
    assert result["kept"]["en"] == {"found": 2, "total": 3}


def test_pieces_are_joined_in_order_before_scoring():
    clips = [{"id": "f-1", "file": "f", "index": 1, "file_language": "ru"},
             {"id": "f-0", "file": "f", "index": 0, "file_language": "ru", "file_reference": "раз два три четыре"}]
    result = measure.pieces(clips, {"f-0": "раз два", "f-1": "три четыре"})
    assert result["ru"]["wer"] == 0 and result["ru"]["reference_words"] == 4


def test_hebrew_ignores_niqqud_punctuation_and_quotes_inside_words():
    counts = measure.hebrew_counts([('צה"ל, הָיָה כאן.', "צהל היה כאן"), ("", "מילה")])
    assert counts["wer"] == 0 and counts["scored"] == 1 and counts["reference_words"] == 3


# ----- the crowd test -----

def test_crowd_counts_bad_takes_background_words_and_the_wrong_alphabet():
    behind = [{"language": "en", "text": "The committee postponed tomorrow's meeting."}]
    clips = [{"id": "a", "language": "en", "reference": "one two three four five six seven eight", "background": behind, "seconds": 6.0},
             {"id": "b", "language": "en", "reference": "one two three four", "background": behind, "seconds": 4.0},
             {"id": "c", "language": "ru", "reference": "раз два три четыре", "background": behind, "seconds": 4.0},
             {"id": "d", "language": "ru", "reference": "раз два три четыре", "background": behind, "seconds": 4.0}]
    texts = {"a": "one two three four five six seven eight committee",      # 1 error in 8: not a bad take; one background word
             "b": "one two meeting postponed",                              # 2 errors in 4: a bad take; two background words
             "c": "раз два три четыре", "d": "one two three four"}          # d is in the wrong alphabet
    result = measure.crowd(clips, texts, "far1_5")["crowd"]
    assert result["en"]["clips"] == 2 and result["en"]["bad"] == 1 and result["en"]["bad_takes"] == 0.5
    assert result["en"]["background_words"] == 3 and result["en"]["intruded"] == pytest.approx(100 * 3 / 12)
    assert result["en"]["wer"] == pytest.approx(3 / 12) and result["en"]["wrong_script"] == 0
    assert result["ru"]["bad"] == 1 and result["ru"]["wrong_script"] == 0.5 and result["ru"]["wer"] == pytest.approx(0.5)


def test_crowd_counts_words_a_minute_when_the_speaker_says_nothing():
    clips = [{"id": "a", "language": "en", "reference": "", "background": [], "seconds": 30.0},
             {"id": "b", "language": "en", "reference": "", "background": [], "seconds": 30.0},
             {"id": "c", "language": "ru", "reference": "", "background": [], "seconds": 60.0},
             {"id": "missing", "language": "ru", "reference": "", "background": [], "seconds": 60.0}]
    result = measure.crowd(clips, {"a": "and then he said", "b": "", "c": ""}, "only_babble4")["crowd"]
    assert result["en"] == {"clips": 2, "words": 4, "minutes": 1.0, "words_per_minute": 4.0, "clips_with_words": 0.5}
    assert result["ru"]["words_per_minute"] == 0 and result["ru"]["clips"] == 1       # only what was recognized


BOARD = Path.home() / ".openramble/voice/boards/crowd"
STORED = HERE.parent.parent.parent / "boards" / "results" / "crowd-ultra.json"


@pytest.mark.skipif(not (BOARD / "out" / "ultra" / "far1_5.jsonl").exists() or not STORED.exists(),
                    reason="the board's own Ultra transcripts and scores are not on this machine")
def test_crowd_gives_the_numbers_the_board_itself_gives():
    """The shipped model's transcripts, scored here and by boards/crowd_score.py (its stored result)."""
    inputs = json.loads((BOARD / "inputs.json").read_text())
    stored = json.loads(STORED.read_text())["ultra"]
    compared = 0
    for name, by_language in stored.items():
        path = BOARD / "out" / "ultra" / f"{name}.jsonl"
        if name not in inputs or not path.exists():
            continue
        texts = {row["id"]: row.get("text", "") for row in map(json.loads, path.read_text().splitlines()) if row}
        ours = measure.crowd(inputs[name], texts, name)["crowd"]
        for language, theirs in by_language.items():
            for key, digits in (("wer", 4), ("bad_takes", 3), ("intruded", 2), ("wrong_script", 3), ("words_per_minute", 2), ("clips_with_words", 3)):
                if key in theirs:
                    assert round(ours[language][key], digits) == pytest.approx(theirs[key], abs=1e-9), (name, language, key)
                    compared += 1
    assert compared >= 30
