"""The combined run's mix from the trials that passed, and prepare's hours and downloads, without data.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_combined.py -q -p no:cacheprovider
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import combined  # noqa: E402
import prepare  # noqa: E402

CONFIG = json.loads((HERE.parent / "trials.json").read_text())
LABELLED = {"yodas-granary-ru": [Path("/l/ru/train.flac.jsonl")], "yodas-granary-en": [Path("/l/en/train.jsonl")],
            "ivrit-knesset-plenums": [Path("/l/he/train.jsonl")]}
LANGUAGE = {"yodas-granary-ru": "ru", "yodas-granary-en": "en", "ivrit-knesset-plenums": "he"}


def sources(trial):
    return trial["mix"][0]["sources"]


def test_nothing_passed_keeps_english_labels_and_replays_russian_with_granary():
    trial = combined.assemble(CONFIG, [], LABELLED, LANGUAGE, scaled=False)
    names = sources(trial)
    assert "yodas-granary-en" in trial["files"] and "yodas-granary-ru" not in trial["files"]
    assert "yodas-granary-ru" in names                      # Granary's own labels as replay
    assert "ivrit-knesset-plenums" not in names and "sova-rudevices" not in names
    assert "fleurs-train-mt" in names and "fleurs-train-en" in names and "yodas-granary-de" in names
    assert trial["loader"] == {} and "--extend-vocab" not in trial["train"] and not trial["word_times"]
    assert not any(CONFIG["sets"][n].get("hebrew") for n in trial["measure"])


def test_each_passed_trial_adds_its_own_thing():
    trial = combined.assemble(CONFIG, ["T1", "T2", "T3", "T4", "T5"], LABELLED, LANGUAGE, scaled=False)
    names = sources(trial)
    assert trial["files"]["yodas-granary-ru"] and "sova-rudevices" in names and "ruls" in names
    assert "ivrit-knesset-plenums" in names and "ivrit-crowd-recital" in names
    assert trial["loader"]["corrupt"] == CONFIG["trials"]["T1"]["loader"]["corrupt"]
    assert trial["loader"]["joined"] == 0.1
    # a tenth of the items cut, though only 12% of the rows carry word times
    assert trial["word_times"] == pytest.approx(0.12) and trial["loader"]["cut"] * 0.12 == pytest.approx(0.1)
    assert trial["train"][trial["train"].index("--head-lr-mult") + 1] == "10" and "--extend-vocab" in trial["eval"]
    assert "fleurs-he" in trial["measure"] and trial["every_checkpoint"] == trial["measure"]
    assert trial["rule"][0]["check"] == "gate" and len(trial["rule"][0]["groups"]) == 3


def test_a_failed_trial_leaves_its_thing_out():
    trial = combined.assemble(CONFIG, ["T1", "T3", "T4", "T5"], LABELLED, LANGUAGE, scaled=False)
    assert "yodas-granary-ru" not in trial["files"] and "sova-rudevices" not in sources(trial)


def test_prepare_fetches_the_hours_a_trial_draws_and_always_the_tests_models_and_noise():
    lock = prepare.lock_sources()
    wanted = prepare.needs(CONFIG, ["T4"], 1.0, lock)
    # English is 35% of 200 h split by the lock's hours of LibriSpeech and YODAS English, plus replay's 10%
    books, youtube = (sum(f.get("hours") or 0 for f in lock[n]["files"]) for n in ("librispeech", "yodas-granary-en"))
    assert wanted["librispeech"] == pytest.approx(0.35 * 200 * books / (books + youtube) * 1.25)
    assert wanted["yodas-granary-en"] == pytest.approx((0.35 * 200 * youtube / (books + youtube) + 0.10 * 200) * 1.25)
    steps = {s["fetch"]: s for s in prepare.fetch_plan(CONFIG, wanted, lock)}
    for name in CONFIG["prepare"]["always"]:
        assert name in steps
    assert steps["fleurs-train"]["hours"] is None                 # every language's archive, whole
    assert steps["yodas-granary-lv"]["hours"] > 0 and steps["librispeech-pc"]["hours"] is None
    assert steps["commonvoice"]["manual"]


def test_t2_labels_for_the_kept_hours_at_the_measured_yield():
    lock = prepare.lock_sources()
    wanted = prepare.needs(CONFIG, ["T2"], 1.0, lock)
    share, _ = prepare.run.measured_yield(prepare.run.CODE / "label/results/yield-ru.json", "base", 0.5)
    assert wanted["yodas-granary-ru"] == pytest.approx(400 / share * 1.25)
