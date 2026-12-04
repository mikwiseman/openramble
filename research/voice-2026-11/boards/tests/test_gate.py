"""The margins of the boards and the verdicts of the ship gate, on made-up numbers.

    cd research/voice-2026-11/train
    uv run --quiet --with jiwer==4.0.0 --with numpy --with pytest python -m pytest ../boards/tests -q -p no:cacheprovider
"""
from __future__ import annotations

import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parents[1] / "train" / "trials"))
sys.path.insert(0, str(HERE.parents[1] / "train"))

import intervals  # noqa: E402
import margins  # noqa: E402


def made_up(seed: int, clips: int = 300) -> list[tuple[int, int]]:
    rng = random.Random(seed)
    return [(rng.randrange(0, 6), rng.randrange(5, 30)) for _ in range(clips)]


def test_a_margin_is_the_one_intervals_gives():
    rows = made_up(1)
    theirs = intervals.one(rows)
    value, margin = margins.ratio([e for e, _ in rows], [w for _, w in rows])
    assert value == theirs["wer"] and tuple(margin) == theirs["wer_interval"]
    bad, bad_margin = margins.ratio([e / w > 0.25 for e, w in rows], [1] * len(rows))
    assert bad == theirs["bad_takes"] and tuple(bad_margin) == theirs["bad_takes_interval"]


def test_a_gap_is_the_one_intervals_gives():
    a, b = made_up(1), made_up(2)
    theirs = intervals.gap(a, b)
    ours = margins.gap([e for e, _ in a], [w for _, w in a], [e for e, _ in b], [w for _, w in b])
    assert ours["gap"] == theirs["wer_gap"] and tuple(ours["margin"]) == theirs["wer_gap_interval"]
    assert ours["shown"] == theirs["shown"]


def test_a_model_against_itself_is_exactly_zero_and_not_shown():
    a = made_up(3)
    top, bottom = [e for e, _ in a], [w for _, w in a]
    same = margins.gap(top, bottom, top, bottom)
    assert same == {"gap": 0.0, "margin": [0.0, 0.0], "shown": False}
    assert margins.relative_gap(top, bottom, top, bottom) == {"gap": 0.0, "margin": [0.0, 0.0]}


def test_groups_are_drawn_whole_and_widen_the_margin():
    rng = random.Random(4)
    speakers = [index // 30 for index in range(300)]                  # ten speakers of thirty clips
    hard = {speaker: rng.randrange(0, 8) for speaker in set(speakers)}
    rows = [(hard[speaker] + rng.randrange(0, 2), 20) for speaker in speakers]
    top, bottom = [e for e, _ in rows], [w for _, w in rows]
    value, by_speaker = margins.ratio(top, bottom, groups=speakers)
    same_value, by_clip = margins.ratio(top, bottom)
    assert value == same_value
    assert by_speaker[1] - by_speaker[0] > 2 * (by_clip[1] - by_clip[0])
    sums = [(sum(e for (e, _), s in zip(rows, speakers) if s == speaker), 600) for speaker in range(10)]
    assert tuple(by_speaker) == intervals.one(sums)["wer_interval"]   # the seeded draw of ten groups
    assert margins.gap(top, bottom, top, bottom, groups=speakers)["margin"] == [0.0, 0.0]


def test_a_verdict_reads_the_margin_and_not_the_number():
    import gate_report

    assert gate_report.judged([-3.0, -1.0], 0.0) == "pass"            # a gain: the whole margin under the limit
    assert gate_report.judged([-3.0, 0.5], 0.0) == "not shown"        # the limit lies inside the margin
    assert gate_report.judged([0.2, 3.0], 0.0) == "fail"              # the whole margin beyond it
    assert gate_report.judged([0.0, 0.0], 0.0) == "not shown"         # no gain is shown by no change
    assert gate_report.judged([0.0, 0.0], 0.0, guard=True) == "pass"  # and no change passes a guard
    assert gate_report.judged([7.0, 20.0], 13.0, guard=True) == "not shown"   # 13% bad takes on 100 clips


def test_a_long_file_shares_its_errors_over_the_clips_it_is_made_of():
    import gate_report
    from score import scorecard

    gate_report.CARD = card = scorecard()
    by_id = {"a": {"reference": "One two three."}, "b": {"reference": "Four five six seven."}, "c": {"reference": "Eight nine."}}
    fixture = {"id": "long", "components": ["a", "b", "c"], "reference": "One two three. Four five six seven. Eight nine."}
    text = "One two three four fife seven eight nine ten eleven"   # b: one wrong and one lost, then two extra words after c
    def counts(metric: str, written: str) -> dict:   # without each clip's sentence, which is what gets drawn
        return {key: value[:2] for key, value in gate_report.long_file(metric, fixture, written, by_id).items()}

    shared = counts("wer", text)
    assert shared == {"long:0": (0, 3), "long:1": (2, 4), "long:2": (2, 2)}
    whole = card.wer_counts([(fixture["reference"], text)])
    assert sum(wrong for wrong, _ in shared.values()) == whole["substitutions"] + whole["deletions"] + whole["insertions"]
    assert sum(wrong for wrong, _ in counts("deleted", text).values()) == whole["deletions"] == 1
    assert counts("wer", "") == {"long:0": (3, 3), "long:1": (4, 4), "long:2": (2, 2)}
    assert gate_report.long_file("wer", fixture, text, by_id)["long:1"][2] == "Four five six seven."
