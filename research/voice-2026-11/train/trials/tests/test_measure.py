"""measure.py's scores on made-up transcripts.

    uv run --quiet --with jiwer==4.0.0 --with pytest python -m pytest trials/tests/test_measure.py -q -p no:cacheprovider
"""
from __future__ import annotations

import sys
from pathlib import Path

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
