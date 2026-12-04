"""server/label_speed.py: labelled hours per paid hour from the chain's own label steps, and part 3's cut rule.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_label_speed.py -q -p no:cacheprovider
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent.parent / "server"))

import label_speed  # noqa: E402


def write(folder, name, **labels):
    (folder / f"{name}.json").write_text(json.dumps({"name": name, "labels": labels}))


def test_the_speed_is_the_hours_labelled_over_the_seconds_they_took(tmp_path):
    write(tmp_path, "T2-russian-x0.01", **{"yodas-granary-ru": {"teacher": "ru", "audio_hours": 11.2, "seconds": 40.0}})
    write(tmp_path, "T6-english-x0.01", **{"peoples-speech": {"teacher": "en", "audio_hours": 2.8, "seconds": 36.0},
                                           "yodas-granary-en": {"teacher": "en", "audio_hours": 2.8, "seconds": 36.0}})
    write(tmp_path, "T3-hebrew-x0.01", **{"ivrit-knesset-plenums": {"teacher": "he", "audio_hours": 0.1, "seconds": 9.0},
                                          "a stand-in": {"teacher": "he", "skipped": "stand-in"}})
    found = label_speed.speeds(tmp_path)
    assert found["ru"]["labelled_hours_per_hour"] == pytest.approx(1008.0) and found["en"]["labelled_hours_per_hour"] == pytest.approx(280.0)
    assert found["en"]["hours"] == pytest.approx(5.6) and len(found["en"]["steps"]) == 2
    assert found["he"]["too_short_to_trust"] and not found["ru"]["too_short_to_trust"] and len(found["he"]["steps"]) == 1


def test_part_three_is_cut_when_labelling_would_pass_its_budget():
    found = {"ru": {"labelled_hours_per_hour": 1000.0}, "en": {"labelled_hours_per_hour": 250.0}}
    cheap = label_speed.plan(found, price=2.5, budget=105.0)
    assert cheap["teachers"]["ru"]["card_hours"] == pytest.approx(8.0, abs=0.01) and cheap["teachers"]["en"]["usd"] == pytest.approx(47.01)
    assert cheap["within_budget"] and "cut" not in cheap and cheap["not_measured"] == ["he"]
    dear = label_speed.plan({"ru": {"labelled_hours_per_hour": 100.0}, "en": {"labelled_hours_per_hour": 100.0}}, price=2.5, budget=105.0)
    assert not dear["within_budget"] and dear["usd"] == pytest.approx(317.57, abs=0.02)        # 12,703 hours at 100 an hour
    assert dear["cut"]["keep_share"] == pytest.approx(0.331, abs=0.001) and dear["cut"]["hours_to_label"]["ru"] == pytest.approx(2646, abs=2)
