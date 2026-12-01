"""report.py prints each number with its margin and a three-way mark.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_report.py -q -p no:cacheprovider
"""
from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import report  # noqa: E402


def piece(what, value, margin, verdict, limit=0.25, unit="points"):
    return {"what": what, "value": value, "margin": margin, "limit": limit, "unit": unit, "good": "below", "verdict": verdict}


def test_a_number_is_printed_with_its_margin():
    assert report.margin(piece("x", 0.25, [0.146, 0.362], "not shown")) == "+0.25 [+0.15, +0.36] points"
    assert report.margin(piece("x", 12.0, [6.0, 19.0], "not shown", unit="%")) == "12.00 [6.00, 19.00] %"
    assert report.margin(piece("x", None, None, "incomplete")) == "-"


def test_the_mark_has_three_ways_and_a_dash_for_a_missing_number():
    assert [report.mark({"verdict": v}) for v in ("pass", "fail", "not shown", "incomplete")] == ["pass", "FAIL", "not shown", "-"]
    assert [report.mark({"pass": p}) for p in (True, False, None)] == ["pass", "FAIL", "-"]       # a result written before the margins


def test_a_check_with_one_number_is_one_row_and_with_several_a_row_for_each():
    one = {"check": "delta", "what": "fleurs_full English", "ultra": 0.05, "trained": 0.0525, "limit": "trained <= Ultra + 0.25 points",
           "verdict": "not shown", "pass": None, "parts": [piece("trained minus Ultra", 0.25, [0.15, 0.36], "not shown")]}
    assert report.check_rows(one) == [("fleurs_full English", "5.00%", "5.25%", "+0.25 [+0.15, +0.36] points", "not shown", "trained <= Ultra + 0.25 points")]
    two = {"check": "kept", "what": "words kept", "ultra": None, "trained": {"en": 0.99, "ru": 0.9}, "limit": "every language >= 0.95",
           "verdict": "fail", "pass": False, "parts": [piece("en words kept", 99.0, [98.0, 100.0], "pass", 95.0, "%"),
                                                        piece("ru words kept", 90.0, [86.0, 93.5], "fail", 95.0, "%")]}
    rows = report.check_rows(two)
    assert rows[0] == ("words kept", "-", "en 99.0% ru 90.0%", "", "FAIL", "every language >= 0.95")
    assert rows[1:] == [("  en words kept", "", "", "99.00 [98.00, 100.00] %", "pass", "limit 95"),
                        ("  ru words kept", "", "", "90.00 [86.00, 93.50] %", "FAIL", "limit 95")]
    unsure = {**one, "decides": True, "leads_to": "The same run is made larger once."}
    assert report.check_rows(unsure)[0][0] == "fleurs_full English (decides)"
    assert report.check_rows(unsure)[-1] == ("  not shown leads to", "", "", "", "", "The same run is made larger once.")


def run_result(name, gaps, second_of=None):
    """A run's result with one set: per language, (Ultra's errors, the run's errors, the margin of its gap to Ultra)."""
    sets = {"gate_far1_5": {language: {"clips": 611, "ultra": ultra, "trained": trained, "gap_points": (trained - ultra) * 100, "margin": margin}
                            for language, (ultra, trained, margin) in gaps.items()}}
    return {"name": name, "trial": name, "second_run_of": second_of, "sets": sets}


def test_two_runs_of_one_mix_stand_side_by_side_with_the_margin_of_the_clips():
    first = run_result("T1b", {"en": (0.104, 0.071, [-3.9, -2.7]), "ru": (0.121, 0.083, [-4.4, -3.2])})
    second = run_result("T1b2", {"en": (0.104, 0.074, [-3.6, -2.4]), "ru": (0.121, 0.070, [-5.7, -4.5])}, second_of="T1b")
    rows = report.between_runs(first, second)
    assert rows[0] == ("gate_far1_5", "en", "611", "10.40%", "7.10%", "7.40%", "+0.30", "0.60", "inside the margin")
    # 1.3 points between two runs where the clips alone move a gap by 0.6: the runs differ by more than the clips explain
    assert rows[1] == ("gate_far1_5", "ru", "611", "12.10%", "8.30%", "7.00%", "-1.30", "0.60", "more than the margin")
    assert report.between_runs(first, run_result("T1b2", {"en": (0.1, 0.07, None)}, "T1b")) == []       # no margin, no row


def test_every_guard_is_listed_with_the_margin_its_set_gave():
    result = {"name": "final-x0.01", "rule": [
        {"check": "delta", "kind": "guard", "what": "read English", "parts": [piece("trained minus Ultra", 0.02, [-0.31, 0.35], "not shown")]},
        {"check": "delta", "kind": "guard", "what": "fleurs_full English", "parts": [piece("trained minus Ultra", 0.0, [-0.1, 0.1], "pass")]},
        {"check": "pooled_ratio", "kind": "gain", "what": "a gain", "parts": [piece("trained over Ultra", 0.9, [0.8, 1.0], "not shown", 1.0, "x")]},
        {"check": "gate", "kind": None, "what": "part 3", "parts": [piece("mean relative change", -1.0, [-2.0, 0.5], "not shown", 0.0, "%"),
                                                                     piece("noise sets", 0.05, [-0.2, 0.3], "pass", 0.4)]}]}
    assert report.guard_margins(result) == [
        ("read English", "trained minus Ultra", "0.25", "-0.31 to +0.35", "0.33", "the set is too small for this loss: it needs 7.0 times the clips"),
        ("fleurs_full English", "trained minus Ultra", "0.25", "-0.10 to +0.10", "0.10", ""),
        ("part 3", "noise sets", "0.4", "-0.20 to +0.30", "0.25", "the set is too small for this loss: it needs 1.6 times the clips")]


def test_a_check_prints_how_far_the_run_got_towards_the_goal():
    check = {"check": "gap", "what": "fewer bad takes", "ultra": 60.0, "trained": 41.0, "limit": "bad per clip: trained under Ultra", "verdict": "pass",
             "parts": [piece("trained minus Ultra", -19.0, [-24.0, -14.0], "pass", 0.0, "points of takes")],
             "target": {"note": "The goal: 13%.", "limit": "every language at most 13% bad takes", "verdict": "fail",
                        "parts": [piece("en bad takes", 41.0, [35.0, 47.0], "fail", 13.0, "%")]}}
    rows = report.check_rows(check)
    assert rows[-1] == ("  the goal", "", "", "41.00 [35.00, 47.00] %", "not reached", "every language at most 13% bad takes")
    text_only = {**check, "target": {"note": "The goal: 5.43% on the leaderboard."}}
    assert report.check_rows(text_only)[-1] == ("  the goal", "", "", "", "", "The goal: 5.43% on the leaderboard.")


def test_a_share_is_printed_in_its_own_unit():
    assert report.shown(60.0, "gap") == "60.00" and report.shown({"en": 90.0, "ru": 85.5}, "gap") == "en 90.0 ru 85.5"
    assert report.shown(0.0525, "delta") == "5.25%"


def test_every_set_is_printed_with_its_clean_clips_and_the_sign_test():
    result = {"sets": {"s": {"en": {"clips": 100, "groups": 60, "by": "sentences", "ultra": 0.05, "trained": 0.06, "gap_points": 1.0, "margin": [0.2, 1.8],
                                    "clean": {"ultra": 0.4, "trained": 0.6, "gap_points": 20.0, "margin": [9.0, 31.0], "only_ultra": 10, "only_trained": 30, "sign_test": 0.0022}}}}}
    assert report.set_rows(result) == [("s", "en", "100 in 60 sentences", "5.00%", "6.00%", "+1.00 [+0.20, +1.80]", "40.0%", "60.0%", "+20.0 [+9.0, +31.0]",
                                        "30 against 10, p 0.002")]
