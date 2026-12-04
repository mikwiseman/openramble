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


# ----- the counts of every clip, which run.py draws again for a margin -----

def each(result, kind):
    table = result["each"][kind]
    return table["columns"], table["rows"]


def test_every_row_names_what_is_drawn_with_it():
    clips = [{"id": "a", "language": "en", "reference": "One two three.", "speaker": "speaker_7"},
             {"id": "b", "language": "en", "reference": "One  two three."},        # the same sentence, read again
             {"id": "c", "language": "en", "reference": "one two three."},
             {"id": "d", "language": "en", "reference": "four", "recording": "ami:TS3006b", "group": "a kind of sound, which is no group to draw"},
             {"id": "e", "language": "en", "reference": "", "source": "file-9"}]
    groups = measure.words(clips, {c["id"]: "" for c in clips})["each"]["words"]["groups"]["en"]
    assert groups[0] == "p:speaker_7" and groups[1] == groups[2] and groups[1].startswith("s:")
    assert groups[3] == "m:ami:TS3006b" and groups[4] == "c:e"
    measure.DRAW_BY = "source"                       # a set that says what its clips are drawn by: the file a sound was cut from
    try:
        assert measure.words(clips, {c["id"]: "" for c in clips})["each"]["words"]["groups"]["en"][4] == "g:file-9"
    finally:
        measure.DRAW_BY = None
    joined = [{"id": "x", "reference": "раз two", "parts": [{"language": "ru", "reference": "раз"}, {"language": "en", "reference": "two"}]}]
    table = measure.kept(joined, {"x": "раз two"})["each"]["kept"]
    assert table["groups"]["ru"] == table["groups"]["en"] and table["groups"]["en"][0].startswith("s:")
    files = [{"id": "f-0", "file": "f", "index": 0, "file_language": "ru", "file_reference": "раз два"}]
    assert measure.pieces(files, {"f-0": "раз"})["each"]["pieces"]["groups"] == {"ru": ["c:f"]}


def test_words_gives_every_clip_its_counts_in_any_language():
    clips = [{"id": "a", "language": "en", "reference": "One two, three four.", "seconds": 4.0},
             {"id": "b", "language": "bg", "reference": "Едно две три", "duration": 3.0},
             {"id": "c", "language": "ru", "reference": "раз два", "duration_seconds": 2.0},
             {"id": "d", "language": "none", "reference": "", "seconds": 10.0},
             {"id": "not recognized", "language": "en", "reference": "x"}]
    texts = {"a": "one two three", "b": "едно две три четири", "c": "one two", "d": "hello there"}
    columns, rows = each(measure.words(clips, texts), "words")
    assert columns == ["errors", "words", "written", "wrong_script", "clip", "seconds", "clean", "latin_kept", "latin_words"]
    assert rows["en"] == [["a", 1, 4, 3, 0, 1, 4.0, 0, 3, 4]]
    assert rows["bg"] == [["b", 1, 3, 4, 0, 1, 3.0, 0, 0, 0]]         # the scorecard's norm, as for English and Russian
    assert rows["ru"] == [["c", 2, 2, 2, 1, 1, 2.0, 0, 0, 0]]         # Latin letters for a Russian clip
    assert rows["none"] == [["d", 2, 0, 2, 0, 1, 10.0, 0, 0, 0]]      # no reference: every word written is an error


def test_a_clip_with_no_error_is_clean_and_english_words_in_russian_speech_are_counted():
    clips = [{"id": "a", "language": "ru", "reference": "Открой Slack и напиши в Notion."},
             {"id": "b", "language": "ru", "reference": "Открой Slack и напиши в Notion."},
             {"id": "c", "language": "ru", "reference": "Просто текст."}]
    texts = {"a": "открой slack и напиши в notion", "b": "Открой слэк и напиши в Notion", "c": "просто текст"}
    _, rows = each(measure.words(clips, texts), "words")
    assert [(row[0], row[7], row[8], row[9]) for row in rows["ru"]] == [("a", 1, 2, 2), ("b", 0, 1, 2), ("c", 1, 0, 0)]


def test_the_counts_of_the_clips_add_up_to_the_set():
    clips = [{"id": str(i), "language": "en", "reference": reference} for i, reference in
             enumerate(["the cat sat on the mat", "a dog barked", "it rained all day long"])]
    texts = {"0": "the cat sat on a mat", "1": "dog barked loudly today", "2": ""}
    _, rows = each(measure.words(clips, texts), "words")
    whole = measure.CARD.wer_counts([(c["reference"], texts[c["id"]]) for c in clips])
    assert sum(r[1] for r in rows["en"]) == whole["substitutions"] + whole["deletions"] + whole["insertions"]
    assert sum(r[2] for r in rows["en"]) == whole["reference_words"]


def test_every_kind_writes_the_counts_of_its_clips():
    joined = [{"id": "x", "parts": [{"language": "ru", "reference": "Мы строим дома."}, {"language": "en", "reference": "As knowledge declined."}]}]
    assert each(measure.kept(joined, {"x": "мы строим дома as knowledge"}), "kept") == (["found", "total"], {"ru": [["x", 3, 3]], "en": [["x", 2, 3]]})
    cut = [{"id": "a", "language": "en", "reference": "one two three four five", "cut_start": True, "cut_end": False},
           {"id": "b", "language": "ru", "reference": "раз два три", "cut_start": False, "cut_end": True}]
    assert each(measure.edges(cut, {"a": "three four five", "b": "раз два три"}), "edges") == (["lost", "words"], {"en": [["a", 2, 5]], "ru": [["b", 0, 3]]})
    files = [{"id": "f-0", "file": "f", "index": 0, "file_language": "ru", "file_reference": "раз два три четыре"},
             {"id": "f-1", "file": "f", "index": 1, "file_language": "ru"}]
    assert each(measure.pieces(files, {"f-0": "раз два", "f-1": "три"}), "pieces") == (["errors", "words"], {"ru": [["f", 1, 4]]})
    assert each(measure.hebrew([{"id": "h", "reference": "היה כאן"}], {"h": "היה"}), "hebrew") == (["errors", "words"], {"he": [["h", 1, 2]]})
    marked = [{"id": "p", "language": "ru", "reference": "Привет, мир. Как дела?"}]
    columns, rows = each(measure.punctuation(marked, {"p": "Привет мир. как дела?"}), "punctuation")
    assert columns == ["p_tp", "p_fp", "p_fn", "c_tp", "c_fp", "c_fn"] and rows["ru"] == [["p", 2, 0, 1, 1, 0, 1]]


def test_crowd_writes_the_counts_behind_each_share():
    behind = [{"language": "en", "text": "The committee postponed tomorrow's meeting."}]
    clips = [{"id": "a", "language": "en", "reference": "one two three four five six seven eight", "background": behind, "seconds": 6.0},
             {"id": "b", "language": "en", "reference": "one two three four", "background": behind, "seconds": 4.0}]
    columns, rows = each(measure.crowd(clips, {"a": "one two three four five six seven eight committee", "b": "one two meeting postponed"}, "gate_far1_5"), "crowd")
    assert columns == ["errors", "words", "bad", "background_words", "wrong_script", "clip", "seconds"]
    assert rows["en"] == [["a", 1, 8, 0, 1, 0, 1, 6.0], ["b", 2, 4, 1, 2, 0, 1, 4.0]]
    quiet = [{"id": "q", "language": "ru", "reference": "", "background": behind, "seconds": 30.0}]
    result = measure.crowd(quiet, {"q": "and then"}, "gate_only_far1")          # no reference anywhere: the speaker says nothing
    assert result["crowd"]["ru"]["words_per_minute"] == 4.0
    assert each(result, "crowd") == (["written", "seconds", "clip"], {"ru": [["q", 2, 30.0, 1]]})


def test_the_leaderboards_normalizer_counts_numbers_and_spellings_as_the_same():
    pytest.importorskip("whisper_normalizer")
    from whisper_normalizer.english import EnglishTextNormalizer

    import measure_en

    clips = [{"id": "a", "language": "en", "reference": "It cost twenty five dollars, um, at the centre.", "speaker": "s1"},
             {"id": "b", "language": "en", "reference": "We met on Friday."},
             {"id": "c", "language": "en", "reference": "(laughs)"},                 # nothing left after the rules: left out
             {"id": "d", "language": "ru", "reference": "Привет"}]
    texts = {"a": "It cost $25 at the center", "b": "We met on a Friday", "c": "", "d": "привет"}
    result = measure_en.english(clips, texts, EnglishTextNormalizer())
    table = result["each"]["english"]
    assert table["columns"] == ["errors", "words", "clip", "clean"]
    assert [row[0] for row in table["rows"]["en"]] == ["a", "b"] and table["rows"]["en"][0][1:] == [0, table["rows"]["en"][0][2], 1, 1]
    assert table["rows"]["en"][1][1] == 1 and table["rows"]["en"][1][4] == 0 and table["groups"]["en"][0] == "p:s1"
    assert measure.CARD.norm(clips[0]["reference"]) != measure.CARD.norm(texts["a"])   # the scorecard's norm calls the same clip wrong


def test_a_set_of_sounds_with_no_speech_needs_no_reference(tmp_path):
    sys.path.insert(0, str(HERE.parent.parent / "server"))
    import recognize

    sounds = tmp_path / "sounds.json"
    sounds.write_text(json.dumps({"recorded": [{"id": "a", "path": "/x/a.wav", "seconds": 5.0, "source": "100032"}, {"id": "b", "path": "/x/b.wav"}]}))
    name, clips = recognize.read_set(f"nospeech_recorded={sounds}:recorded", 0)
    assert name == "nospeech_recorded" and [(c["reference"], c["language"]) for c in clips] == [("", "none"), ("", "none")]
    assert recognize.read_set(f"{sounds}:recorded", 1)[0] == "recorded"            # without a name, the key names the set
    mixed = tmp_path / "mixed.json"
    mixed.write_text(json.dumps([{"id": "a", "path": "/x/a.wav", "reference": "words"}, {"id": "b", "path": "/x/b.wav"}]))
    with pytest.raises(ValueError, match="1 of 2 clips have no reference"):
        recognize.read_set(str(mixed), 0)                                            # a speech set that lost a reference is a fault
