"""Every check of a rule reads a margin (EVAL.md, "How a rule reads a margin"), on made-up clips.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_rules.py -q -p no:cacheprovider

A check draws its clips again 2,000 times with a fixed seed. It passes when the whole range of the draws is
on the good side of its limit, fails when the whole range is on the other side, and is "not shown" when the
limit lies inside the range. Most cases here have no spread at all (every clip alike), so the verdict is exact.
"""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import intervals  # noqa: E402
import run  # noqa: E402


def table(kind: str, columns: list[str], groups: dict | None = None, **strata) -> dict:
    """A set's per-clip counts as measure.py writes them. `groups` names, per language, what each clip is drawn
    with (a speaker, a sentence); without it every clip is drawn alone."""
    found = {kind: {"columns": columns, "rows": {name: [[f"{name}-{i}", *row] for i, row in enumerate(rows)] for name, rows in strata.items()}}}
    if groups:
        found[kind]["groups"] = groups
    return {"each": found}


def words(**languages) -> dict:
    """A set scored by word errors: per language, (errors, reference words) of each clip."""
    return table("words", ["errors", "words"], **languages)


def marks(checks) -> list[str]:
    return [check["verdict"] for check in checks]


# ----- reading a margin -----

def test_a_margin_is_read_three_ways():
    assert run.read(-0.2, 0.05, 0.1) == "pass"
    assert run.read(0.15, 0.4, 0.1) == "fail"
    assert run.read(-0.1, 0.3, 0.1) == "not shown"
    assert run.read(96, 99, 95, good="above") == "pass"
    assert run.read(90, 94, 95, good="above") == "fail"
    assert run.read(94, 96, 95, good="above") == "not shown"
    assert run.read(1.0, 1.0, 1.0) == "pass" and run.read(1.0, 1.0, 1.0, strict=True) == "fail"     # at the limit is not below it
    assert run.read(0.97, 1.0, 1.0, strict=True) == "not shown"


def test_the_draws_are_seeded_and_one_list_gives_the_numbers_of_gap():
    a, b = [(i % 3, 20) for i in range(150)], [((i * 7) % 4, 20) for i in range(150)]
    rows = [x + y for x, y in zip(a, b)]
    value, margin = intervals.spread([rows], lambda s: s[0][2] / s[0][3] - s[0][0] / s[0][1], 500)
    old = intervals.gap(a, b, 500)
    assert value == pytest.approx(old["wer_gap"]) and margin == pytest.approx(old["wer_gap_interval"])
    assert intervals.spread([rows], lambda s: s[0][2] / s[0][3] - s[0][0] / s[0][1], 500)[1] == margin


def test_each_list_of_clips_is_drawn_again_on_its_own():
    # one language cannot stand in for another: a set of two languages keeps its clips of each
    value, margin = intervals.spread([[(0, 10)] * 50, [(10, 10)] * 50], lambda s: (s[0][0] + s[1][0]) / (s[0][1] + s[1][1]), 200)
    assert value == 0.5 and margin == (0.5, 0.5)


# ----- what is drawn again is a speaker or a sentence, and not a clip -----

def spoken(errors_by_speaker: list[int], clips: int = 20) -> dict:
    """A set of speakers with `clips` clips each of 20 words; every clip of a speaker has that speaker's errors."""
    rows = [(errors, 20) for errors in errors_by_speaker for _ in range(clips)]
    keys = [f"p:{speaker}" for speaker in range(len(errors_by_speaker)) for _ in range(clips)]
    return {"s": table("words", ["errors", "words"], {"en": keys}, en=rows)}


def test_clips_of_one_speaker_are_drawn_together():
    # 20 speakers of 20 clips. Three speakers lose four words in every clip: three points worse in all.
    rule = {"check": "delta", "what": "x", "set": "s", "language": "en", "max_points": 1.0}
    ultra, trained = spoken([1] * 20), spoken([5] * 3 + [1] * 17)
    result = run.judge(rule, ultra, trained)
    number = result["parts"][0]
    assert number["value"] == pytest.approx(3.0) and (number["groups"], number["by"], number["clips"]) == (20, "speakers", 400)
    assert number["margin"][0] < 1.0 < number["margin"][1] and result["verdict"] == "not shown"      # three speakers of twenty decide little
    # the same clips drawn one by one would call it shown: that margin is too narrow, and no rule uses it
    for scores in (ultra, trained):
        del scores["s"]["each"]["words"]["groups"]
    by_clip = run.judge(rule, ultra, trained)
    assert by_clip["parts"][0]["by"] == "clips" and by_clip["parts"][0]["groups"] == 400 and by_clip["verdict"] == "fail"
    assert by_clip["parts"][0]["margin"][1] - by_clip["parts"][0]["margin"][0] < (number["margin"][1] - number["margin"][0]) / 2


def test_one_sentence_in_several_sets_is_one_group():
    # the noise sets are the same sentences with other noise: a check that pools them draws each sentence once, with all its clips
    rule = {"check": "pooled_ratio", "what": "x", "sets": ["pink", "echo"], "languages": ["en"], "max_ratio": 1.0, "strict": True}
    keys = {"en": [f"s:{i:08x}" for i in range(50)]}
    ultra = {name: table("words", ["errors", "words"], keys, en=[(2, 20)] * 50) for name in ("pink", "echo")}
    trained = {name: table("words", ["errors", "words"], keys, en=[(1, 20)] * 50) for name in ("pink", "echo")}
    number = run.judge(rule, ultra, trained)["parts"][0]
    assert (number["groups"], number["by"], number["clips"]) == (50, "sentences", 100)


# ----- guards -----

def test_a_guard_passes_when_the_whole_margin_is_inside_its_limit():
    rule = {"check": "delta", "what": "x", "set": "s", "language": "en", "max_points": 0.25}
    ultra = {"s": words(en=[(1, 20)] * 400)}
    same = run.judge(rule, ultra, {"s": words(en=[(1, 20)] * 400)})
    assert same["verdict"] == "pass" and same["pass"] is True and same["parts"][0]["margin"] == [0.0, 0.0]
    worse = run.judge(rule, ultra, {"s": words(en=[(2, 20)] * 400)})                 # five points worse on every clip
    assert worse["verdict"] == "fail" and worse["pass"] is False and worse["parts"][0]["value"] == pytest.approx(5.0)
    assert worse["ultra"] == pytest.approx(0.05) and worse["trained"] == pytest.approx(0.10)
    # 0.25 points worse in all, from 20 clips of 400: the limit lies inside the margin
    noisy = run.judge(rule, ultra, {"s": words(en=[(2, 20)] * 20 + [(1, 20)] * 380)})
    low, high = noisy["parts"][0]["margin"]
    assert noisy["parts"][0]["value"] == pytest.approx(0.25) and low < 0.25 < high
    assert noisy["verdict"] == "not shown" and noisy["pass"] is None


def test_a_number_without_the_counts_of_its_clips_decides_nothing():
    rule = {"check": "delta", "what": "x", "set": "s", "language": "en", "max_points": 0.25}
    totals = {"s": {"en": {"wer": 0.05, "reference_words": 10_000, "errors": 500}}}
    assert run.judge(rule, totals, totals)["verdict"] == "incomplete"
    assert run.judge(rule, {"s": words(en=[(1, 20)] * 40)}, {})["verdict"] == "incomplete"
    assert run.judge(rule, {"s": words(en=[(1, 20)] * 40)}, {"s": words(ru=[(1, 20)] * 40)})["pass"] is None


def test_a_delta_over_two_languages_pools_them():
    rule = {"check": "delta", "what": "x", "set": "q", "languages": ["en", "ru"], "max_points": 0.25}
    ultra = {"q": words(en=[(1, 20)] * 100, ru=[(1, 20)] * 100)}
    result = run.judge(rule, ultra, {"q": words(en=[(2, 20)] * 100, ru=[(0, 20)] * 100)})   # English worse, Russian better: no change pooled
    assert result["verdict"] == "pass" and result["parts"][0]["value"] == pytest.approx(0.0)
    assert run.judge(rule, ultra, {"q": words(en=[(1, 20)] * 100)})["verdict"] == "incomplete"


def test_only_the_clips_both_models_wrote_are_compared():
    rule = {"check": "delta", "what": "x", "set": "s", "language": "en", "max_points": 0.25}
    ultra = {"s": words(en=[(1, 20)] * 50)}
    trained = {"s": words(en=[(1, 20)] * 40)}                                       # ten clips fewer
    assert run.judge(rule, ultra, trained)["verdict"] == "pass"


# ----- gains -----

def test_a_gain_passes_only_when_the_whole_margin_is_on_the_good_side():
    rule = {"check": "pooled_ratio", "what": "x", "sets": ["a", "b"], "languages": ["en", "ru"], "max_ratio": 0.85}
    ultra = {name: words(en=[(2, 20)] * 100, ru=[(2, 20)] * 100) for name in ("a", "b")}
    half = run.judge(rule, ultra, {name: words(en=[(1, 20)] * 100, ru=[(1, 20)] * 100) for name in ("a", "b")})
    assert half["verdict"] == "pass" and half["ultra"] == pytest.approx(0.1) and half["trained"] == pytest.approx(0.05)
    assert half["parts"][0]["value"] == pytest.approx(0.5) and half["parts"][0]["margin"] == [0.5, 0.5]
    assert run.judge(rule, ultra, ultra)["verdict"] == "fail"                         # no gain at all, on every draw
    # 15% fewer errors in all, from 15 clips of each 100: 15% fewer is not shown
    some = {name: words(en=[(0, 20)] * 15 + [(2, 20)] * 85, ru=[(0, 20)] * 15 + [(2, 20)] * 85) for name in ("a", "b")}
    result = run.judge(rule, ultra, some)
    assert result["parts"][0]["value"] == pytest.approx(0.85) and result["verdict"] == "not shown"


def test_below_ultra_means_fewer_errors_on_the_whole_margin():
    rule = {"check": "pooled_ratio", "what": "x", "sets": ["b"], "languages": ["en", "ru"], "max_ratio": 1.0, "strict": True}
    ultra = {"b": words(en=[(2, 20)] * 100, ru=[(3, 20)] * 100)}
    assert run.judge(rule, ultra, {"b": words(en=[(1, 20)] * 100, ru=[(3, 20)] * 100)})["verdict"] == "pass"
    assert run.judge(rule, ultra, ultra)["verdict"] == "fail"                         # as many is not fewer
    one = run.judge(rule, ultra, {"b": words(en=[(1, 20)] * 2 + [(2, 20)] * 98, ru=[(3, 20)] * 100)})
    assert one["trained"] < one["ultra"] and one["verdict"] == "not shown"            # two clips better: fewer, and not shown


# ----- the crowd -----

def pauses(en, ru=None):
    """A condition with a voice in the speaker's pauses: per language, how many of 100 clips are bad takes, and how many
    hold one word of the other person; every clip has 20 words."""
    def clips(bad, behind):
        return [(int(i < bad), 1, int(i < behind), 20) for i in range(100)]
    rows = {"en": clips(*en)} | ({"ru": clips(*ru)} if ru else {})
    return {"after10": table("crowd", ["bad", "clip", "background_words", "words"], **rows)}


CROWD = {"check": "crowd_limits", "what": "x", "set": "after10", "languages": ["en", "ru"], "max_bad_takes": 0.13, "max_intruded": 3.5}


def test_a_voice_in_the_pauses_must_be_shown_under_both_limits_in_both_languages():
    ultra = pauses((65, 100), (91, 100))
    result = run.judge(CROWD, ultra, pauses((3, 20), (4, 20)))
    assert result["verdict"] == "pass" and len(result["parts"]) == 4
    assert result["ultra"]["ru"] == {"bad_takes": 0.91, "intruded": 5.0} and result["trained"]["en"] == {"bad_takes": 0.03, "intruded": 1.0}
    assert run.judge(CROWD, ultra, pauses((3, 20), (30, 20)))["verdict"] == "fail"      # one language shown over on bad takes
    assert run.judge(CROWD, ultra, pauses((3, 100), (4, 20)))["verdict"] == "fail"      # one language shown over on the words
    assert run.judge(CROWD, ultra, pauses((3, 20)))["verdict"] == "incomplete"          # Russian not measured
    assert run.judge(CROWD, ultra, {})["verdict"] == "incomplete"


def test_thirteen_bad_takes_of_a_hundred_do_not_show_a_limit_of_thirteen():
    # EVAL.md: the limit came from 100 clips, where 7% and 20% look the same
    result = run.judge(CROWD, pauses((65, 100), (91, 100)), pauses((12, 20), (13, 20)))
    bad = [part for part in result["parts"] if "bad takes" in part["what"]]
    assert result["verdict"] == "not shown" and all(part["margin"][0] < 13 < part["margin"][1] for part in bad)


def test_the_limits_of_the_pauses_come_from_the_gate_board_when_it_is_written(tmp_path):
    rule = {**CROWD, "file": str(tmp_path / "crowd-gate.json"), "models": ["fluid-speech-pro"], "conditions": ["after15", "after10"]}
    assert run.crowd_reference(rule) is None                                           # not written: the rule's own numbers
    assert "13%" in run.judge(CROWD, {}, {}, reference=run.crowd_reference(rule))["limit"]
    board = {"fluid-speech-pro": {"after15": {"en": {"bad_takes": 0.08, "intruded": 2.0}, "ru": {"bad_takes": 0.10, "intruded": 2.6}},
                                  "after10": {"en": {"bad_takes": 0.09, "intruded": 2.9}, "ru": {"bad_takes": 0.11, "intruded": 2.2}},
                                  "before15": {"en": {"bad_takes": 0.5, "intruded": 9.0}}},
             "ultra": {"after10": {"en": {"bad_takes": 0.6, "intruded": 20.0}}}}
    (tmp_path / "crowd-gate.json").write_text(__import__("json").dumps(board))
    limits = run.crowd_reference(rule)
    assert limits["max_bad_takes"] == 0.11 and limits["max_intruded"] == 2.9 and "crowd-gate.json" in limits["from"]
    result = run.judge(rule, {}, pauses((3, 20), (4, 20)), reference=limits)
    assert "11%" in result["limit"] and {part["limit"] for part in result["parts"]} == {11.0, 2.9}


def silent(**languages):
    """only_babble4: per language, the words written on each 30-second clip."""
    return {"only_babble4": table("crowd", ["written", "seconds"], **{k: [(w, 30.0) for w in v] for k, v in languages.items()})}


def test_words_a_minute_must_be_shown_under_the_limit_in_every_language():
    rule = {"check": "words_per_minute", "what": "x", "set": "only_babble4", "below": 5.0}
    ultra = silent(en=[26] * 100, ru=[34] * 100)
    result = run.judge(rule, ultra, silent(en=[3] * 2 + [0] * 98, ru=[0] * 100))
    assert result["verdict"] == "pass" and result["ultra"] == {"en": 52.0, "ru": 68.0} and result["trained"] == {"en": 0.12, "ru": 0.0}
    assert run.judge(rule, ultra, silent(en=[5] * 100, ru=[0] * 100))["verdict"] == "fail"        # ten a minute on every clip
    assert run.judge(rule, ultra, silent(en=[25] * 10 + [0] * 90, ru=[0] * 100))["verdict"] == "not shown"   # five a minute, from ten clips
    assert run.judge(rule, ultra, {})["verdict"] == "incomplete"


def test_below_reference_compares_each_language_with_its_fixed_number():
    rule = {"check": "below_reference", "what": "x", "set": "far1_5"}
    reference = ({"en": 0.069, "ru": 0.083}, "somewhere")
    ultra = {"far1_5": words(en=[(2, 20)] * 100, ru=[(3, 20)] * 100)}
    result = run.judge(rule, ultra, {"far1_5": words(en=[(1, 20)] * 100, ru=[(1, 20)] * 100)}, reference=reference)
    assert result["verdict"] == "pass" and result["ultra"] == {"en": 0.1, "ru": 0.15} and "somewhere" in result["limit"]
    assert result["trained"] == {"en": 0.05, "ru": 0.05} and result["parts"][0]["limit"] == pytest.approx(6.9)
    assert run.judge(rule, ultra, {"far1_5": words(en=[(2, 20)] * 100, ru=[(1, 20)] * 100)}, reference=reference)["verdict"] == "fail"
    near = {"far1_5": words(en=[(1, 20)] * 62 + [(2, 20)] * 38, ru=[(1, 20)] * 100)}       # 6.9% in all
    assert run.judge(rule, ultra, near, reference=reference)["verdict"] == "not shown"
    assert run.judge(rule, ultra, {"far1_5": words(en=[(1, 20)] * 100)}, reference=reference)["verdict"] == "incomplete"
    assert run.judge(rule, ultra, {"far1_5": words(en=[(1, 20)] * 100)}, reference=({"en": 0.069}, "x"))["verdict"] == "pass"


# ----- counts of other kinds -----

def test_kept_needs_every_language_shown_over_the_floor():
    rule = {"check": "kept", "what": "x", "set": "j", "min_kept": 0.95}
    def joined(ru, en):
        return {"j": table("kept", ["found", "total"], ru=ru, en=en)}
    result = run.judge(rule, {}, joined([(10, 10)] * 40, [(10, 10)] * 40))
    assert result["verdict"] == "pass" and result["trained"] == {"en": 1.0, "ru": 1.0}
    assert run.judge(rule, {}, joined([(10, 10)] * 40, [(9, 10)] * 40))["verdict"] == "fail"
    assert run.judge(rule, {}, joined([(10, 10)] * 40, [(10, 10)] * 36 + [(5, 10)] * 4))["verdict"] == "not shown"    # 95% in all


def test_edges_halves_the_words_lost_at_cut_ends():
    rule = {"check": "edges", "what": "x", "set": "c", "max_ratio": 0.5}
    def cut(lost):
        return {"c": table("edges", ["lost", "words"], en=[(n, 12) for n in lost])}
    ultra = cut([1] * 100)
    result = run.judge(rule, ultra, cut([0] * 100))
    assert result["verdict"] == "pass" and result["ultra"] == 100 and result["trained"] == 0
    assert run.judge(rule, ultra, cut([1] * 100))["verdict"] == "fail"
    assert run.judge(rule, ultra, cut([1] * 50 + [0] * 50))["verdict"] == "not shown"       # half in all, from half the clips


def test_pieces_penalty_is_short_minus_long_over_the_files():
    rule = {"check": "pieces", "what": "x", "short": "p20", "long": "p130", "language": "ru", "max_points": 0.5}
    def files(short, long):
        return {"p20": table("pieces", ["errors", "words"], ru=short), "p130": table("pieces", ["errors", "words"], ru=long)}
    ultra = files([(80, 1000)] * 4, [(60, 1000)] * 4)
    result = run.judge(rule, ultra, files([(70, 1000)] * 4, [(66, 1000)] * 4))
    assert result["trained"] == pytest.approx(0.4) and result["ultra"] == pytest.approx(2.0) and result["verdict"] == "pass"
    assert run.judge(rule, ultra, files([(80, 1000)] * 4, [(60, 1000)] * 4))["verdict"] == "fail"
    # four files that differ: a penalty of 0.4 points in all is not shown under 0.5
    uneven = files([(100, 1000), (60, 1000), (64, 1000), (72, 1000)], [(60, 1000), (70, 1000), (70, 1000), (80, 1000)])
    assert run.judge(rule, ultra, uneven)["trained"] == pytest.approx(0.4) and run.judge(rule, ultra, uneven)["verdict"] == "not shown"


def punctuated(clips):
    return {"f": table("punctuation", ["p_tp", "p_fp", "p_fn", "c_tp", "c_fp", "c_fn"], ru=clips)}


def test_punctuation_may_fall_by_its_margin_and_no_more():
    rule = {"check": "punctuation", "what": "x", "set": "f", "language": "ru", "max_drop_points": 0.5}
    ultra = punctuated([(9, 1, 1, 9, 1, 1)] * 200)                                       # F1 0.9 for both
    same = run.judge(rule, ultra, ultra)
    assert same["verdict"] == "pass" and same["ultra"] == {"punctuation_f1": pytest.approx(0.9), "capitals_f1": pytest.approx(0.9)}
    worse = run.judge(rule, ultra, punctuated([(9, 1, 1, 8, 2, 2)] * 200))               # capitals ten points down
    assert worse["verdict"] == "fail" and [p["verdict"] for p in worse["parts"]] == ["pass", "fail"]
    better = run.judge(rule, ultra, punctuated([(10, 0, 0, 10, 0, 0)] * 200))
    assert better["verdict"] == "pass" and better["trained"]["punctuation_f1"] == 1.0


def test_falling_needs_the_whole_margin_of_the_slope_and_of_the_end_below_zero():
    rule = {"check": "falling", "what": "x", "sets": ["h"]}
    def at(*errors):
        """A checkpoint per number: every one of 60 clips has that many errors in 100 words."""
        return [(500 * (i + 1), {"h": table("hebrew", ["errors", "words"], he=[(e, 100)] * 60)}) for i, e in enumerate(errors)]
    result = run.judge(rule, {}, {}, checkpoints=at(90, 50, 35, 30, 31))
    assert result["verdict"] == "pass" and [p["wer"] for p in result["trained"]] == pytest.approx([0.9, 0.5, 0.35, 0.3, 0.31])
    assert result["slope_per_1000_steps"] < 0
    assert run.judge(rule, {}, {}, checkpoints=at(50, 30, 60))["verdict"] == "fail"
    assert run.judge(rule, {}, {}, checkpoints=at(50))["verdict"] == "incomplete"
    # errors fall on half of the clips and rise by as much on the other half, less one clip: falling is not shown
    mixed = [(500, {"h": table("hebrew", ["errors", "words"], he=[(50, 100)] * 60)}),
             (1000, {"h": table("hebrew", ["errors", "words"], he=[(40, 100)] * 31 + [(60, 100)] * 29)})]
    assert run.judge(rule, {}, {}, checkpoints=mixed)["verdict"] == "not shown"


def test_hebrew_reference_is_a_ratio_to_the_separate_model():
    rule = {"check": "hebrew_reference", "what": "x", "set": "h", "max_ratio": 1.25}
    def hebrew(errors):
        return {"h": table("hebrew", ["errors", "words"], he=[(errors, 100)] * 50)}
    assert run.judge(rule, {}, hebrew(26), reference=0.2088)["verdict"] == "pass"
    assert run.judge(rule, {}, hebrew(27), reference=0.2088)["verdict"] == "fail"
    assert run.judge(rule, {}, {"h": table("hebrew", ["errors", "words"], he=[(16, 100)] * 25 + [(36, 100)] * 25)}, reference=0.2088)["verdict"] == "not shown"


# ----- the part 3 rule -----

GATE = {"check": "gate", "what": "x", "groups": [
    {"what": "fleurs", "sets": ["f"], "languages": ["en"], "max_points": 0.25},
    {"what": "noise", "sets": ["n"], "languages": ["en"], "max_points": 0.25}]}


def test_the_gate_needs_better_on_average_shown_and_no_group_shown_worse():
    ultra = {"f": words(en=[(1, 20)] * 200), "n": words(en=[(2, 20)] * 200)}
    better = run.judge(GATE, ultra, {"f": words(en=[(1, 20)] * 200), "n": words(en=[(1, 20)] * 200)})
    assert better["verdict"] == "pass" and better["mean_relative_change"] == pytest.approx(-0.25) and better["worse_than_tolerance"] == []
    assert [g["what"] for g in better["groups"]] == ["fleurs", "noise"] and better["groups"][1]["difference_points"] == pytest.approx(-5.0)
    # better on average, and FLEURS shown five points worse: the gate fails
    traded = run.judge(GATE, ultra, {"f": words(en=[(2, 20)] * 200), "n": words(en=[(0, 20)] * 200)})
    assert traded["mean_relative_change"] == pytest.approx(0.0) and traded["verdict"] == "fail" and traded["worse_than_tolerance"] == ["fleurs"]
    assert run.judge(GATE, ultra, ultra)["verdict"] == "fail"                            # not better at all
    # a few clips better: better on average, and not shown
    few = run.judge(GATE, ultra, {"f": words(en=[(1, 20)] * 200), "n": words(en=[(1, 20)] * 3 + [(2, 20)] * 197)})
    assert few["mean_relative_change"] < 0 and few["verdict"] == "not shown" and few["pass"] is None
    assert run.judge(GATE, ultra, {"f": words(en=[(1, 20)] * 200)})["verdict"] == "incomplete"


def test_a_group_that_is_not_shown_worse_does_not_stop_the_gate():
    ultra = {"f": words(en=[(1, 20)] * 200), "n": words(en=[(2, 20)] * 200)}
    # FLEURS 0.25 points worse in all, from ten clips: its limit lies inside its margin, and it is not shown worse
    trained = {"f": words(en=[(2, 20)] * 10 + [(1, 20)] * 190), "n": words(en=[(1, 20)] * 200)}
    result = run.judge(GATE, ultra, trained)
    assert result["groups"][0]["verdict"] == "not shown" and result["verdict"] == "pass"


# ----- a trial -----

def test_a_trial_passes_only_when_every_check_passes():
    def checks(*verdicts):
        return [{"verdict": verdict} for verdict in verdicts]
    assert run.verdict(checks("pass", "pass")) == "pass"
    assert run.verdict(checks("pass", "not shown")) == "not shown"
    assert run.verdict(checks("pass", "not shown", "fail")) == "fail"
    assert run.verdict(checks("pass", "not shown", "incomplete")) == "incomplete"
    assert run.verdict(checks("pass", "incomplete", "fail")) == "fail"


def test_the_margin_of_every_measured_set_goes_into_the_result():
    ultra = {"s": words(en=[(1, 20)] * 100, ru=[(2, 20)] * 100), "only_ultra": words(en=[(1, 20)] * 10)}
    trained = {"s": words(en=[(2, 20)] * 100, ru=[(2, 20)] * 100)}
    sets = run.set_margins(ultra, trained)
    assert set(sets) == {"s"} and (sets["s"]["en"]["clips"], sets["s"]["en"]["groups"], sets["s"]["en"]["by"]) == (100, 100, "clips")
    assert sets["s"]["en"]["gap_points"] == pytest.approx(5.0) and sets["s"]["en"]["margin"] == pytest.approx([5.0, 5.0])
    assert sets["s"]["ru"]["ultra"] == pytest.approx(0.1) and sets["s"]["ru"]["gap_points"] == 0.0


# ----- a gain is shown over Ultra; a guard names the loss we refuse -----

def takes(bad: int, clips: int = 200) -> dict:
    """A crowd condition: `bad` of the clips are bad takes, in each language."""
    rows = [(int(i < bad), 1) for i in range(clips)]
    return {"g": table("crowd", ["bad", "clip"], en=rows, ru=rows)}


def test_a_gain_is_a_gap_shown_on_the_good_side_of_zero():
    rule = {"check": "gap", "kind": "gain", "what": "x", "sets": ["g"], "languages": ["en", "ru"], "top": "bad", "bottom": "clip", "unit": "points of takes"}
    fewer = run.judge(rule, takes(120), takes(40))
    assert fewer["verdict"] == "pass" and fewer["ultra"] == pytest.approx(60.0) and fewer["trained"] == pytest.approx(20.0)
    assert fewer["parts"][0]["value"] == pytest.approx(-40.0) and fewer["parts"][0]["margin"][1] < 0
    assert run.judge(rule, takes(120), takes(120))["verdict"] == "fail"               # no fewer on any draw
    # ten takes of 200 saved and seven lost in each language: three fewer in all, and not shown
    mixed = [(int(10 <= i < 127), 1) for i in range(200)]
    assert run.judge(rule, takes(120), {"g": table("crowd", ["bad", "clip"], en=mixed, ru=mixed)})["verdict"] == "not shown"
    assert run.judge(rule, takes(120), {})["verdict"] == "incomplete"


def test_a_guard_passes_when_the_worse_end_of_the_margin_is_inside_the_loss_we_refuse():
    rule = {"check": "gap", "kind": "guard", "what": "x", "sets": ["g"], "languages": ["en", "ru"], "top": "bad", "bottom": "clip", "limit": 3.0, "strict": False}
    assert run.judge(rule, takes(120), takes(120))["verdict"] == "pass"               # nothing changed: the whole margin is at zero
    assert run.judge(rule, takes(120), takes(100))["verdict"] == "pass"               # better
    assert run.judge(rule, takes(120), takes(160))["verdict"] == "fail"               # 20 points more: the better end is beyond 3
    near = run.judge(rule, takes(120), takes(126))                                    # 3 points more in all: at the loss, not shown inside it
    assert near["parts"][0]["value"] == pytest.approx(3.0) and near["verdict"] == "not shown"
    assert "the loss we refuse" in near["limit"]


def test_a_guard_on_a_share_that_must_not_fall_reads_the_other_way():
    rule = {"check": "gap", "kind": "guard", "what": "x", "sets": ["j"], "top": "found", "bottom": "total", "good": "above", "limit": -2.0, "strict": False}
    def kept(found):
        return {"j": table("kept", ["found", "total"], ru=[(found, 10)] * 60, en=[(found, 10)] * 60)}
    assert run.judge(rule, kept(9), kept(9))["verdict"] == "pass"
    assert run.judge(rule, kept(9), kept(8))["verdict"] == "fail"                     # ten points of the words lost
    each_language = run.judge({**rule, "per_language": True, "kind": "gain", "limit": 0.0, "strict": True}, kept(8), kept(9))
    assert [p["what"] for p in each_language["parts"]] == ["en trained minus Ultra", "ru trained minus Ultra"] and each_language["verdict"] == "pass"
    assert each_language["trained"] == {"en": pytest.approx(90.0), "ru": pytest.approx(90.0)}


def test_a_watched_check_is_printed_and_is_in_no_rule():
    rule = {"check": "delta", "kind": "guard", "watch": True, "what": "x", "sets": ["s"], "languages": None, "max_points": 2.0}
    ultra = spoken([1] * 6)                                                           # six speakers, as in the Russian gate part of Google's recordings
    unsure = run.judge(rule, ultra, spoken([3] * 2 + [1] * 4))                        # two speakers of six lose two words a clip
    assert unsure["verdict"] == "not shown" and unsure["watch"] is True
    assert run.verdict([{"verdict": "pass"}, unsure]) == "pass"                       # it does not hold the trial back
    worse = run.judge(rule, ultra, spoken([3] * 6))
    assert worse["verdict"] == "fail" and run.verdict([{"verdict": "pass"}, worse]) == "pass"       # nor does it fail one: it is in no rule
    assert run.verdict([{"verdict": "pass"}, {**unsure, "watch": False}]) == "not shown"
    assert run.judge({**rule, "watch": False, "decides": True}, ultra, ultra)["decides"] is True


def test_the_goals_number_on_several_conditions_is_one_number_for_each():
    rule = {"check": "crowd_limits", "what": "x", "sets": ["after10", "g"], "languages": ["en"], "max_bad_takes": 0.13, "max_intruded": 3.5}
    trained = {**pauses((3, 20)), "g": pauses((30, 20))["after10"]}
    result = run.judge(rule, {}, trained)
    assert [p["what"] for p in result["parts"]] == ["after10 en bad takes", "after10 en other person's words per 100", "g en bad takes", "g en other person's words per 100"]
    assert [p["verdict"] for p in result["parts"]] == ["pass", "pass", "fail", "pass"] and result["verdict"] == "fail"
    assert set(result["trained"]) == {"after10 en", "g en"}


def test_a_rule_can_read_the_table_of_the_leaderboards_normalizer():
    def scored(clean_plain, clean_english):
        entry = table("words", ["clean", "clip"], en=[(int(i < clean_plain), 1) for i in range(100)])
        entry["each"]["english"] = {"columns": ["clean", "clip"], "rows": {"en": [[f"en-{i}", int(i < clean_english), 1] for i in range(100)]}}
        return {"s": entry}
    rule = {"check": "gap", "kind": "gain", "what": "x", "sets": ["s"], "languages": ["en"], "top": "clean", "bottom": "clip", "good": "above", "table": "english"}
    assert run.judge(rule, scored(50, 40), scored(50, 70))["verdict"] == "pass"       # 30 points more clean clips under the leaderboard's rules
    assert run.judge({k: v for k, v in rule.items() if k != "table"}, scored(50, 40), scored(50, 70))["verdict"] == "fail"


# ----- drafts that need no edit -----

def test_two_models_are_compared_by_the_clips_only_one_got_clean():
    def scored(errors):
        return {"s": table("words", ["errors", "words", "clean", "clip"], en=[(e, 20, int(e == 0), 1) for e in errors])}
    ultra = scored([0] * 40 + [1] * 60)
    trained = scored([0] * 30 + [1] * 10 + [0] * 30 + [3] * 30)                       # ten clips lost, thirty gained, and more errors in all
    clean = run.set_margins(ultra, trained)["s"]["en"]["clean"]
    assert (clean["ultra"], clean["trained"], clean["only_ultra"], clean["only_trained"]) == (0.4, 0.6, 10, 30)
    assert clean["gap_points"] == pytest.approx(20.0) and clean["margin"][0] > 0
    assert clean["sign_test"] == pytest.approx(run.sign_test(10, 30)) and clean["sign_test"] < 0.01
    assert run.set_margins(ultra, trained)["s"]["en"]["gap_points"] > 0               # word errors went up while clean clips went up
    assert run.sign_test(5, 5) == 1.0 and run.sign_test(0, 0) == 1.0 and run.sign_test(0, 6) == pytest.approx(2 / 64)
