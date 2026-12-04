"""label_en.py's rule on texts written here. No model runs.

    python3 -m pytest label/test_label_en.py     (or any pytest; the rule needs only the scorecard's norm)
"""
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import label_en  # noqa: E402

LABEL = "We moved the release to Friday, because the tests were still running."        # 12 words
SAME = "we moved the release to friday because the tests were still running"          # the same words
OTHER = "We moved the release to Friday, because the desks were still running."       # one word of 12 differs: 8%
FAR = "He walked to the station and bought a ticket for the morning train."


def test_qwen_writes_the_label_when_either_other_model_agrees_with_it():
    assert label_en.pick(LABEL, SAME, FAR, 0.05)[:2] == ("qwen", ["check"])
    assert label_en.pick(LABEL, FAR, SAME, 0.05)[:2] == ("qwen", ["third"])
    writer, agreed, rate = label_en.pick(LABEL, SAME, SAME, 0.05)
    assert (writer, agreed, rate) == ("qwen", ["check", "third"], 0.0)


def test_the_check_model_writes_the_label_when_only_it_and_the_third_agree():
    """Qwen3-ASR stands alone, as when it wrote a second speaker's words: the other two carry the clip.
    The text is one model's own, whole. Nothing is voted word by word."""
    assert label_en.pick(FAR, LABEL, SAME, 0.05)[:2] == ("check", ["third"])


def test_a_clip_no_two_models_agree_on_is_dropped():
    assert label_en.pick(LABEL, OTHER, FAR, 0.05) == (None, [], None)
    assert label_en.pick(LABEL, OTHER, FAR, 0.10)[:2] == ("qwen", ["check"])          # one word of twelve passes at 10%
    assert label_en.pick("", "", SAME, 0.05) == (None, [], None)                      # one model alone is not two


def test_without_a_third_text_the_rule_is_the_old_pair_rule():
    assert label_en.pick(LABEL, SAME, None, 0.05)[:2] == ("qwen", ["check"])
    assert label_en.pick(FAR, LABEL, None, 0.05) == (None, [], None)


def folder(tmp_path, clips, third, ultra):
    rows = [{"id": name, "path": f"/x/{name}.wav", "duration": 3.6, "source": "yodas-granary-en", "license": "CC-BY-3.0",
             "use": "train", "qwen": qwen, "check": check} for name, qwen, check in clips]
    lines = lambda items: "".join(json.dumps(item) + "\n" for item in items)  # noqa: E731
    (tmp_path / "labels.jsonl").write_text(lines(rows))
    (tmp_path / "third.jsonl").write_text(lines({"id": name, "text": text} for name, text in third))
    (tmp_path / "ultra.jsonl").write_text(lines({"id": name, "text": text} for name, text in ultra))


def test_agree_writes_the_label_who_wrote_it_and_how_far_ultra_is_from_it(tmp_path):
    folder(tmp_path,
           clips=[("pair", LABEL, SAME), ("with-third", LABEL, FAR), ("without-qwen", FAR, LABEL), ("none", LABEL, OTHER),
                  ("late", LABEL, SAME)],
           third=[("pair", FAR), ("with-third", SAME), ("without-qwen", SAME), ("none", FAR)],
           ultra=[("pair", SAME), ("with-third", OTHER), ("without-qwen", FAR), ("none", SAME), ("late", SAME)])
    summary = label_en.agree(tmp_path, 0.05)
    kept = {row["id"]: row for row in map(json.loads, (tmp_path / "train.jsonl").read_text().splitlines())}
    assert set(kept) == {"pair", "with-third", "without-qwen"}
    assert kept["pair"]["text"] == LABEL and kept["pair"]["teacher"] == "Qwen/Qwen3-ASR-1.7B"
    assert kept["pair"]["agreed"] == ["check"] and kept["pair"]["ultra_wer"] == 0.0
    assert kept["with-third"]["agreed"] == ["third"] and kept["with-third"]["ultra_wer"] == pytest.approx(1 / 12, abs=1e-4)
    assert kept["without-qwen"]["text"] == LABEL and kept["without-qwen"]["teacher"] == "TheStageAI/thewhisper-large-v3-turbo"
    assert kept["without-qwen"]["ultra_wer"] > 0.5 and kept["without-qwen"]["use"] == "train"
    dropped = {row["id"]: row["reason"] for row in map(json.loads, (tmp_path / "dropped.jsonl").read_text().splitlines())}
    assert dropped == {"none": "no two agree", "late": "not labelled yet"}
    assert summary["kept"] == 3 and summary["kept_by"] == {"qwen with check": 1, "qwen with third": 1, "check with third": 1}
    assert summary["kept_where_ultra_differs"] == 2 and summary["clips"] == 5
    assert summary["kept_under_the_pair_rule"] == 1


def test_an_empty_or_failed_ultra_counts_as_fully_different(tmp_path):
    folder(tmp_path, clips=[("a", LABEL, SAME)], third=[("a", SAME)], ultra=[("a", "")])
    label_en.agree(tmp_path, 0.05)
    assert json.loads((tmp_path / "train.jsonl").read_text())["ultra_wer"] == 1.0


def test_label_quality_gives_the_pair_rule_and_two_of_three_against_a_persons_text(tmp_path):
    sys.path.insert(0, str(Path(__file__).resolve().parent / "study"))
    import label_quality

    (tmp_path / "labels").mkdir()
    folder(tmp_path / "labels",
           clips=[("pair", LABEL, SAME), ("with-third", LABEL, FAR), ("none", LABEL, OTHER)],
           third=[("pair", SAME), ("with-third", SAME), ("none", FAR)],
           ultra=[("pair", SAME), ("with-third", OTHER), ("none", SAME)])
    clips = [{"id": name, "duration": 3.6, "text": human} for name, human in (("pair", SAME), ("with-third", OTHER), ("none", SAME))]
    result = label_quality.report_en(clips, tmp_path / "labels")
    before, after = result["before_the_pair_rule"], result["after_two_of_three"]
    assert (before["kept_clips"], after["kept_clips"]) == (1, 2)
    assert before["label_errors_on_kept"] == 0.0 and after["label_errors_on_kept"] == pytest.approx(1 / 24)
    assert after["share_of_kept_clips_where_ultra_differs_from_the_label"] == 0.5
    assert result["errors_alone_on_all_clips"]["qwen"] == pytest.approx(1 / 36)
