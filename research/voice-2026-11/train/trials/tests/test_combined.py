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
import run  # noqa: E402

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
    trial = combined.assemble(CONFIG, ["T1c", "T2", "T3", "T4", "T5"], LABELLED, LANGUAGE, scaled=False)
    names = sources(trial)
    assert trial["files"]["yodas-granary-ru"] and "sova-rudevices" in names and "ruls" in names
    assert "ivrit-knesset-plenums" in names and "ivrit-crowd-recital" in names
    assert trial["loader"]["corrupt"] == run.trial_of(CONFIG, "T1c")["loader"]["corrupt"] and trial["loader"]["empty"] == 0.015
    assert trial["loader"]["joined"] == 0.1
    # a tenth of the items cut, though only 12% of the rows carry word times
    assert trial["word_times"] == pytest.approx(0.12) and trial["loader"]["cut"] * 0.12 == pytest.approx(0.1)
    assert trial["train"][trial["train"].index("--head-lr-mult") + 1] == "10" and "--extend-vocab" in trial["eval"]
    assert "fleurs-he" in trial["measure"] and trial["every_checkpoint"] == trial["measure"]
    assert trial["rule"][0]["check"] == "gate" and len(trial["rule"][0]["groups"]) == 3


def test_a_failed_trial_leaves_its_thing_out():
    trial = combined.assemble(CONFIG, ["T1b", "T3", "T4", "T5"], LABELLED, LANGUAGE, scaled=False)
    assert "yodas-granary-ru" not in trial["files"] and "sova-rudevices" not in sources(trial)
    assert trial["loader"]["corrupt"]["crowd"] > 0 and "empty" not in trial["loader"]       # T1b's mix, without T1c's share


def test_the_old_mix_carries_over_when_only_t1a_passed():
    trial = combined.assemble(CONFIG, ["T1a"], LABELLED, LANGUAGE, scaled=False)
    assert trial["loader"] == {"corrupt": CONFIG["trials"]["T1"]["loader"]["corrupt"]}


def result(verdict, bad, words):
    """A version's result with one condition where the speaker talks and one where the speaker says nothing."""
    crowd = {"after15": {"crowd": {"en": {"clips": 100, "bad": bad}, "ru": {"clips": 100, "bad": bad}}},
             "only_babble4": {"crowd": {"en": {"words": words, "minutes": 10.0}, "ru": {"words": 0, "minutes": 10.0}}}}
    return {"verdict": verdict, "scores": {"trained": crowd}}


def write_results(folder, **results):
    for key, record in results.items():
        (folder / f"{run.trial_of(CONFIG, key)['name']}.json").write_text(json.dumps(record))


def test_the_combined_run_takes_the_best_version_that_passed(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "RESULTS", tmp_path)
    write_results(tmp_path, T1a=result("pass", 5, 0), T1b=result("pass", 20, 40), T1c=result("fail", 1, 0), T3={"verdict": "pass"})
    passed, verdicts = combined.passed_trials(CONFIG, 1.0, None)
    assert passed == ["T1a", "T3"]                                  # fewest bad takes of those that passed: T1c failed
    assert verdicts["T1c"] == "fail" and verdicts["T2"] == "not run"
    write_results(tmp_path, T1a=result("fail", 5, 0), T1c=result("pass", 20, 39))
    assert combined.passed_trials(CONFIG, 1.0, None)[0] == ["T1c", "T3"]       # as many bad takes, fewer words in silence
    write_results(tmp_path, T1c=result("pass", 20, 40))
    assert combined.passed_trials(CONFIG, 1.0, None)[0] == ["T1b", "T3"]       # equal: the first


def test_passed_names_a_version_or_lets_the_results_choose(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "RESULTS", tmp_path)
    assert combined.passed_trials(CONFIG, 1.0, "T1a,T4")[0] == ["T1a", "T4"]
    with pytest.raises(SystemExit, match="name one of T1a, T1b, T1c"):
        combined.passed_trials(CONFIG, 1.0, "T1,T4")
    with pytest.raises(SystemExit, match="one version"):
        combined.passed_trials(CONFIG, 1.0, "T1a,T1b")
    write_results(tmp_path, T1b=result("pass", 9, 3), T1c=result("pass", 8, 3))
    assert combined.passed_trials(CONFIG, 1.0, "T1,T4")[0] == ["T1c", "T4"]
    assert combined.passed_trials(CONFIG, 1.0, None)[0] == ["T1c"]


def test_t1d_is_a_candidate_like_the_others(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "RESULTS", tmp_path)
    write_results(tmp_path, T1b=result("pass", 9, 30), T1c=result("fail", 9, 20), T1d=result("pass", 9, 2))
    assert combined.passed_trials(CONFIG, 1.0, None)[0] == ["T1d"]            # as many bad takes as T1b, fewer words in silence
    assert combined.passed_trials(CONFIG, 1.0, "T1d,T4")[0] == ["T1d", "T4"]
    trial = combined.assemble(CONFIG, ["T1d"], LABELLED, LANGUAGE, scaled=False)
    # its mix is T1c's; the combined run trains every label with the transducer loss, the empty ones too
    assert trial["loader"] == {k: run.trial_of(CONFIG, "T1c")["loader"][k] for k in ("corrupt", "empty")}
    assert "--empty-loss-weight" not in trial["train"]


def test_prepare_fetches_the_far_talkers_for_the_crowd_trial():
    lock = prepare.lock_sources()
    wanted = prepare.needs(CONFIG, ["T1"], 1.0, lock)
    assert wanted["ami"] is None                                    # whole: its far microphone is the far pool
    assert "ami" in {step["fetch"] for step in prepare.fetch_plan(CONFIG, wanted, lock)}
    built = {step["source"]: step for step in prepare.build_steps(CONFIG, list(wanted))}
    assert str(built["ami"]["out"]).endswith("unlabelled/ami")       # where T1b's voice_manifest looks for ami-sdm*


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
