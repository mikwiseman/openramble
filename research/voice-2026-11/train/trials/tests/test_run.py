"""The runner's arithmetic and rules, and the planner port, without a model or audio.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_run.py -q -p no:cacheprovider
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import numpy as np
import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import run  # noqa: E402
import sets  # noqa: E402

TRIALS = json.loads((HERE.parent / "trials.json").read_text())


# ----- trials.json -----

@pytest.mark.parametrize("key", sorted(TRIALS["trials"]))
def test_every_mix_sums_to_one_and_names_known_sets(key):
    trial = TRIALS["trials"][key]
    assert math.isclose(sum(g["share"] for g in trial["mix"]), 1.0, abs_tol=1e-4)
    for name in trial["measure"] + trial.get("every_checkpoint", []):
        assert name in TRIALS["sets"], name
    for rule in trial["rule"]:
        for name in rule.get("sets", []) + [rule[k] for k in ("set", "short", "long") if k in rule]:
            assert name in trial["measure"], (key, name)


def test_replay_is_thirty_percent_except_hebrew_which_is_half():
    for key, trial in TRIALS["trials"].items():
        replay = sum(g["share"] for g in trial["mix"] if g.get("replay"))
        # T2's Russian replay is folded into its GigaAM-labelled Russian (one source, one label each)
        expected = {"T2": 0.25, "T3": 0.5}.get(key, 0.30)
        assert math.isclose(replay, expected, abs_tol=1e-4), (key, replay)


# ----- T1, the crowd trial, in three versions -----

OLD_T1 = {"hours": 300, "train": ["--mode", "distill", "--teacher", "live"],
          "loader": {"corrupt": {"room": 0.5, "voice": 0.3, "voice_snr": [0, 15], "noise": 0.8, "noise_snr": [-5, 20],
                                 "band": 0.15, "clip": 0.05, "level": 0.8, "noise_dir": "$DATA_ROOT/musan",
                                 "rir_dir": "$DATA_ROOT/rirs-noises/RIRS_NOISES/simulated_rirs"}}}


def test_t1_runs_as_three_versions_and_the_others_as_themselves():
    assert run.versions_of(TRIALS, "T1") == ["T1a", "T1b", "T1c", "T1d"]
    assert [run.versions_of(TRIALS, key) for key in ("T2", "T3", "T4", "T5")] == [["T2"], ["T3"], ["T4"], ["T5"]]
    versions = {key: run.trial_of(TRIALS, key) for key in ("T1a", "T1b", "T1c")}
    assert len({v["name"] for v in versions.values()}) == 3
    for version in versions.values():
        assert version["version_of"] == "T1" and version["hours"] == 300 and "versions" not in version and "base" not in version
        assert version["mix"] == TRIALS["trials"]["T1"]["mix"] and version["rule"] == TRIALS["trials"]["T1"]["rule"]
        assert version["measure"] == TRIALS["trials"]["T1"]["measure"] and version["train"] == OLD_T1["train"]
        assert "only_if" not in version
    assert run.trial_of(TRIALS, "T2") is TRIALS["trials"]["T2"]


def test_t1d_is_t1c_with_the_loss_of_writing_nothing():
    silent, empty = run.trial_of(TRIALS, "T1d"), run.trial_of(TRIALS, "T1c")
    assert silent["loader"] == empty["loader"] and silent["rule"] == empty["rule"] and silent["hours"] == 300
    assert silent["train"][: len(OLD_T1["train"])] == OLD_T1["train"]
    weight = float(silent["train"][silent["train"].index("--empty-loss-weight") + 1])
    assert 0 < weight < 1
    assert silent["only_if"] == {"version": "T1c", "fails": "only_babble4"} and silent["name"] != empty["name"]


def write_t1c(folder, passed, scale=1.0):
    """T1c's result with its checks in the rule's order, the one on only_babble4 passed or failed."""
    rule = run.trial_of(TRIALS, "T1c")["rule"]
    checks = [{"what": r["what"], "pass": passed if r.get("set") == "only_babble4" else True} for r in rule]
    name = run.trial_of(TRIALS, "T1c")["name"] + ("" if scale == 1 else f"-x{scale:g}")
    (folder / f"{name}.json").write_text(json.dumps({"verdict": "fail", "rule": checks}))


def test_t1d_is_due_only_when_t1c_fails_on_only_babble4(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "RESULTS", tmp_path)
    assert run.wanted(TRIALS, "T1c", 1.0) == (True, "")                          # no condition: always
    due, why = run.wanted(TRIALS, "T1d", 1.0)
    assert due is False and "no result yet" in why
    write_t1c(tmp_path, True)
    assert run.wanted(TRIALS, "T1d", 1.0)[0] is False                            # T1c is silent enough
    write_t1c(tmp_path, None)
    assert run.wanted(TRIALS, "T1d", 1.0)[0] is False                            # not measured is not failed
    write_t1c(tmp_path, False)
    due, why = run.wanted(TRIALS, "T1d", 1.0)
    assert due is True and "you say nothing" in why
    assert run.wanted(TRIALS, "T1d", 0.0005)[0] is False                         # another scale has its own results
    write_t1c(tmp_path, False, scale=0.0005)
    assert run.wanted(TRIALS, "T1d", 0.0005)[0] is True


def test_t1a_is_the_mix_t1_had():
    old = run.trial_of(TRIALS, "T1a")
    assert {key: old[key] for key in OLD_T1} == OLD_T1                 # as trials.json had T1 on 26 November 2026


def test_t1b_adds_the_crowd_and_t1c_adds_items_without_a_speaker():
    crowd, empty = run.trial_of(TRIALS, "T1b")["loader"], run.trial_of(TRIALS, "T1c")["loader"]
    assert crowd["corrupt"]["crowd"] > 0 and "empty" not in crowd
    assert crowd["corrupt"]["voice_dir"].endswith("musan/speech") and "ami-sdm" in crowd["corrupt"]["voice_manifest"]
    assert empty == {**crowd, "empty": 0.015}
    # the rest of the old mix stays, so T1a against T1b shows the crowd alone
    same = ("room", "noise", "noise_snr", "band", "clip", "level", "noise_dir", "rir_dir")
    assert {k: crowd["corrupt"][k] for k in same} == {k: OLD_T1["loader"]["corrupt"][k] for k in same}


def test_every_loader_setting_of_a_trial_is_one_the_loader_knows():
    from dataclasses import fields

    sys.path.insert(0, str(HERE.parent.parent))
    from data.corrupt import Settings
    from data.loader import Config

    known, corruptions = {f.name for f in fields(Config)}, {f.name for f in fields(Settings)}
    for key in [version for trial in TRIALS["trials"] for version in run.versions_of(TRIALS, trial)]:
        loader = run.deep_update(TRIALS["common"]["loader"], run.trial_of(TRIALS, key).get("loader", {}))
        assert set(loader) <= known and set(loader["corrupt"]) <= corruptions, key


def test_the_crowd_rule_is_the_one_crowd_md_gives():
    rule = TRIALS["trials"]["T1"]["rule"]
    by_set = {}
    for check in rule:
        by_set.setdefault(check.get("set") or check["sets"][0], []).append(check)
    for name in ("after15", "after10", "before15"):
        assert [(c["check"], c["languages"], c["max_bad_takes"], c["max_intruded"]) for c in by_set[name]] == [("crowd_limits", ["en", "ru"], 0.13, 3.5)]
    assert [(c["check"], c["below"]) for c in by_set["only_babble4"]] == [("words_per_minute", 5.0)]
    assert by_set["far1_5"][0]["otherwise"] == {"en": 0.069} and by_set["cross5"][0]["otherwise"] == {"en": 0.103}
    for name in ("far1_5", "cross5"):
        assert by_set[name][0]["check"] == "below_reference" and by_set[name][0]["otherwise_from"]
    for name in ("babble4_5", "babble4_0", "babble8_5"):
        assert [(c["check"], c["max_ratio"], c["strict"], c["languages"]) for c in by_set[name]] == [("pooled_ratio", 1.0, True, ["en", "ru"])]
    assert [(c["check"], c["language"], c["max_points"]) for c in by_set["fleurs_full"]] == [("delta", "en", 0.1), ("delta", "ru", 0.1)]
    assert [(c["check"], c["languages"], c["max_points"]) for c in by_set["quiet30"]] == [("delta", ["en", "ru"], 0.25)]
    crowd = [name for name, entry in TRIALS["sets"].items() if entry.get("measure") == "crowd"]
    assert len(crowd) == 11 and set(crowd) <= set(TRIALS["trials"]["T1"]["measure"])
    assert set(OLD_SETS) | {"quiet30"} <= set(TRIALS["trials"]["T1"]["measure"])


OLD_SETS = ["fleurs_full", "pink10", "pink5", "pink0", "voice10", "voice5", "echo"]      # what T1 measured before


# ----- the mix -----

def test_hour_shares_split_by_hours_or_equally_and_add_up_across_groups():
    catalog = {"english": ["a", "b"], "others": ["x", "y", "z"]}
    mix = [{"group": "English", "share": 0.6, "sources": "english"},
           {"group": "replay a", "share": 0.1, "sources": ["a"]},
           {"group": "others", "share": 0.3, "sources": "others", "split": "equal"}]
    hours = {"a": 100.0, "b": 300.0, "x": 1.0, "y": 50.0, "z": 500.0}
    shares = run.hour_shares(mix, catalog, hours)
    assert shares["a"] == pytest.approx(0.6 * 0.25 + 0.1)
    assert shares["b"] == pytest.approx(0.6 * 0.75)
    assert shares["x"] == shares["y"] == shares["z"] == pytest.approx(0.1)
    assert sum(shares.values()) == pytest.approx(1.0)


def test_row_shares_turn_hours_into_rows():
    # The loader interleaves rows, so a source of 20 s clips needs half the rows of one of 10 s clips.
    rows = run.row_shares({"long": 0.5, "short": 0.5}, {"long": 20.0, "short": 10.0})
    assert rows["short"] == pytest.approx(2 * rows["long"])
    assert sum(rows.values()) == pytest.approx(1.0)


def test_steps_follow_hours_and_batch_seconds():
    assert run.steps_for(300, 1.0, 300) == 3600
    assert run.steps_for(1000, 1.0, 300) == 12000
    assert run.steps_for(300, 0.0005, 12) == 45


def test_trial_flags_override_common_ones():
    merged = run.merged(["--lr", "2e-5", "--warmup-steps", "300", "--save-weights"], ["--warmup-steps", "500", "--extend-vocab"])
    assert merged == ["--lr", "2e-5", "--warmup-steps", "500", "--save-weights", "--extend-vocab"]


def test_flags_of_lists_every_option_a_command_uses():
    assert run.flags_of(["--mode", "full", "--lr", "2e-5", "--save-weights", "-m", "x"]) == {"--mode", "--lr", "--save-weights"}


# ----- the rules -----

def wer(errors, words):
    return {"wer": errors / words, "reference_words": words, "errors": errors}


def test_delta_allows_a_tenth_of_a_point():
    rule = {"check": "delta", "what": "x", "set": "s", "language": "en", "max_points": 0.1}
    ultra = {"s": {"en": wer(500, 10_000)}}
    assert run.judge(rule, ultra, {"s": {"en": wer(509, 10_000)}})["pass"] is True
    assert run.judge(rule, ultra, {"s": {"en": wer(511, 10_000)}})["pass"] is False
    assert run.judge(rule, ultra, {})["pass"] is None


def test_pooled_ratio_pools_errors_over_sets_and_languages():
    rule = {"check": "pooled_ratio", "what": "x", "sets": ["a", "b"], "languages": ["en", "ru"], "max_ratio": 0.9}
    ultra = {"a": {"en": wer(100, 1000), "ru": wer(100, 1000)}, "b": {"en": wer(200, 1000), "ru": wer(0, 1000)}}
    trained = {"a": {"en": wer(80, 1000), "ru": wer(100, 1000)}, "b": {"en": wer(180, 1000), "ru": wer(0, 1000)}}
    result = run.judge(rule, ultra, trained)
    assert result["ultra"] == pytest.approx(0.1) and result["trained"] == pytest.approx(0.09)
    assert result["pass"] is True
    trained["b"]["ru"] = wer(1, 1000)
    assert run.judge(rule, ultra, trained)["pass"] is False


def test_a_delta_over_two_languages_pools_them():
    rule = {"check": "delta", "what": "x", "set": "q", "languages": ["en", "ru"], "max_points": 0.25}
    ultra = {"q": {"en": wer(100, 2000), "ru": wer(100, 2000)}}
    assert run.judge(rule, ultra, {"q": {"en": wer(120, 2000), "ru": wer(90, 2000)}})["pass"] is True      # 10 of 4,000: 0.25 points
    assert run.judge(rule, ultra, {"q": {"en": wer(121, 2000), "ru": wer(90, 2000)}})["pass"] is False
    assert run.judge(rule, ultra, {"q": {"en": wer(100, 2000)}})["pass"] is None


def test_below_ultra_means_fewer_errors_not_as_many():
    rule = {"check": "pooled_ratio", "what": "x", "sets": ["b"], "languages": ["en", "ru"], "max_ratio": 1.0, "strict": True}
    ultra = {"b": {"en": wer(200, 2000), "ru": wer(300, 2000)}}
    assert run.judge(rule, ultra, {"b": {"en": wer(210, 2000), "ru": wer(289, 2000)}})["pass"] is True
    assert run.judge(rule, ultra, {"b": {"en": wer(210, 2000), "ru": wer(290, 2000)}})["pass"] is False


def pauses(en, ru=None):
    """A condition with a voice in the speaker's pauses: (bad takes, the other person's words per 100) per language."""
    rows = {"en": {"bad_takes": en[0], "intruded": en[1]}}
    if ru:
        rows["ru"] = {"bad_takes": ru[0], "intruded": ru[1]}
    return {"after10": {"crowd": rows}}


def test_a_voice_in_the_pauses_must_stay_under_both_limits_in_both_languages():
    rule = {"check": "crowd_limits", "what": "x", "set": "after10", "languages": ["en", "ru"], "max_bad_takes": 0.13, "max_intruded": 3.5}
    ultra = pauses((0.65, 23.67), (0.91, 33.9))
    result = run.judge(rule, ultra, pauses((0.12, 3.09), (0.13, 3.19)))             # Fluid Speech Pro's own numbers pass
    assert result["pass"] is True and result["ultra"]["ru"] == {"bad_takes": 0.91, "intruded": 33.9}
    assert run.judge(rule, ultra, pauses((0.12, 3.09), (0.14, 3.19)))["pass"] is False   # one language over on bad takes
    assert run.judge(rule, ultra, pauses((0.12, 3.6), (0.13, 3.19)))["pass"] is False    # one language over on the words
    assert run.judge(rule, ultra, pauses((0.33, 12.0), (0.45, 16.0)))["pass"] is False   # half of Ultra's is not enough
    assert run.judge(rule, ultra, pauses((0.05, 1.0)))["pass"] is None                   # Russian not measured
    assert run.judge(rule, ultra, {})["pass"] is None


def test_words_a_minute_must_be_under_the_limit_in_every_language():
    rule = {"check": "words_per_minute", "what": "x", "set": "only_babble4", "below": 5.0}
    def said(en, ru):
        return {"only_babble4": {"crowd": {"en": {"words_per_minute": en}, "ru": {"words_per_minute": ru}}}}
    result = run.judge(rule, said(52.8, 67.8), said(4.9, 0.0))
    assert result["pass"] is True and result["ultra"] == {"en": 52.8, "ru": 67.8}
    assert run.judge(rule, said(52.8, 67.8), said(4.9, 5.0))["pass"] is False
    assert run.judge(rule, said(52.8, 67.8), {})["pass"] is None


def test_below_reference_compares_each_language_with_its_fixed_number():
    rule = {"check": "below_reference", "what": "x", "set": "far1_5"}
    reference = ({"en": 0.069, "ru": 0.083}, "somewhere")
    ultra = {"far1_5": {"en": wer(104, 1000), "ru": wer(121, 1000)}}
    result = run.judge(rule, ultra, {"far1_5": {"en": wer(68, 1000), "ru": wer(82, 1000)}}, reference=reference)
    assert result["pass"] is True and result["ultra"] == {"en": 0.104, "ru": 0.121} and "somewhere" in result["limit"]
    assert run.judge(rule, ultra, {"far1_5": {"en": wer(69, 1000), "ru": wer(82, 1000)}}, reference=reference)["pass"] is False
    assert run.judge(rule, ultra, {"far1_5": {"en": wer(68, 1000)}}, reference=reference)["pass"] is None
    assert run.judge(rule, ultra, {"far1_5": {"en": wer(68, 1000)}}, reference=({"en": 0.069}, "x"))["pass"] is True


def test_the_fixed_numbers_come_from_the_board_or_from_the_rule_until_it_is_written(tmp_path):
    rule = {"check": "below_reference", "what": "x", "set": "far1_5", "languages": ["en", "ru"],
            "file": str(tmp_path / "crowd.json"), "models": ["fluid-speech-pro", "fluid-speech-mini"],
            "otherwise": {"en": 0.069}, "otherwise_from": "CROWD.md"}
    numbers, source = run.reference_numbers(rule)
    assert numbers == {"en": 0.069} and "CROWD.md" in source and "not written yet" in source
    (tmp_path / "crowd.json").write_text(json.dumps({
        "fluid-speech-pro": {"far1_5": {"en": {"wer": 0.0691}, "ru": {"wer": 0.0912}}},
        "fluid-speech-mini": {"far1_5": {"en": {"wer": 0.0784}}}, "ultra": {"far1_5": {"en": {"wer": 0.01}}}}))
    numbers, source = run.reference_numbers(rule)
    assert numbers == {"en": 0.0691, "ru": 0.0912} and "crowd.json" in source     # the lower of the two, never Ultra's


def test_kept_needs_every_language():
    rule = {"check": "kept", "what": "x", "set": "j", "min_kept": 0.95}
    trained = {"j": {"kept": {"ru": {"found": 99, "total": 100}, "en": {"found": 94, "total": 100}}}}
    result = run.judge(rule, {}, trained)
    assert result["pass"] is False and result["trained"] == {"en": 0.94, "ru": 0.99}


def test_edges_halves_the_words_lost_at_cut_ends():
    rule = {"check": "edges", "what": "x", "set": "c", "max_ratio": 0.5}
    ultra = {"c": {"edges": {"lost": 40, "edge_clips": 150}}}
    assert run.judge(rule, ultra, {"c": {"edges": {"lost": 20, "edge_clips": 150}}})["pass"] is True
    assert run.judge(rule, ultra, {"c": {"edges": {"lost": 21, "edge_clips": 150}}})["pass"] is False


def test_pieces_penalty_is_short_minus_long():
    rule = {"check": "pieces", "what": "x", "short": "p20", "long": "p130", "language": "ru", "max_points": 0.5}
    trained = {"p20": {"ru": wer(70, 1000)}, "p130": {"ru": wer(66, 1000)}}
    result = run.judge(rule, {"p20": {"ru": wer(80, 1000)}, "p130": {"ru": wer(60, 1000)}}, trained)
    assert result["trained"] == pytest.approx(0.4) and result["ultra"] == pytest.approx(2.0)
    assert result["pass"] is True


def test_punctuation_must_not_get_worse():
    rule = {"check": "punctuation", "what": "x", "set": "f", "language": "ru"}
    ultra = {"f": {"punctuation": {"ru": {"punctuation_f1": 0.92, "capitals_f1": 0.93}}}}
    same = {"f": {"punctuation": {"ru": {"punctuation_f1": 0.92, "capitals_f1": 0.93}}}}
    worse = {"f": {"punctuation": {"ru": {"punctuation_f1": 0.93, "capitals_f1": 0.92}}}}
    assert run.judge(rule, ultra, same)["pass"] is True
    assert run.judge(rule, ultra, worse)["pass"] is False


def test_falling_needs_a_negative_slope_and_an_end_below_the_start():
    rule = {"check": "falling", "what": "x", "sets": ["h"]}
    def at(*rates):
        return [(500 * (i + 1), {"h": {"he": wer(int(r * 1000), 1000)}}) for i, r in enumerate(rates)]
    assert run.judge(rule, {}, {}, checkpoints=at(0.9, 0.5, 0.35, 0.3, 0.31))["pass"] is True
    assert run.judge(rule, {}, {}, checkpoints=at(0.5, 0.3, 0.6))["pass"] is False
    assert run.judge(rule, {}, {}, checkpoints=at(0.5))["pass"] is None


def test_hebrew_reference_is_a_ratio_to_the_separate_model():
    rule = {"check": "hebrew_reference", "what": "x", "set": "h", "max_ratio": 1.25}
    assert run.judge(rule, {}, {"h": {"he": wer(26, 100)}}, reference=0.2088)["pass"] is True
    assert run.judge(rule, {}, {"h": {"he": wer(27, 100)}}, reference=0.2088)["pass"] is False


def test_verdict_is_incomplete_when_a_check_has_no_numbers():
    assert run.verdict([{"pass": True}, {"pass": None}]) == "incomplete"
    assert run.verdict([{"pass": True}, {"pass": False}, {"pass": None}]) == "fail"
    assert run.verdict([{"pass": True}, {"pass": True}]) == "pass"


# ----- the planner port (apps/cli/src/plan.rs, gate off) -----

def speech(seconds: int, seed: int) -> np.ndarray:
    """plan.rs tests' speech(): u32 arithmetic, f32 values."""
    state = (seed * 2_654_435_761 + 1) & 0xFFFFFFFF
    out = np.empty(seconds * 50, dtype=np.float32)
    for i in range(len(out)):
        state = (state * 1_664_525 + 1_013_904_223) & 0xFFFFFFFF
        out[i] = np.float32(0.1) * (np.float32(0.6) + np.float32(0.8) * np.float32(state >> 8) / np.float32(1 << 24))
    return out


def test_planner_cuts_continuous_speech_at_its_pauses():
    envelope = speech(95, 7)
    length = len(envelope)
    planted = []
    for k, shift in zip(range(1, 6), [75, -95, 20, -40, 100]):
        at = k * length // 6 + shift
        for offset in range(-5, 6):
            envelope[at + offset] = np.float32(0.05 * abs(offset) / 6.0)
        planted.append(at)
    pieces = sets.plan_frames(envelope, 0, length, 20.0)
    assert len(pieces) == 6 and pieces[0][0] == 0 and pieces[-1][1] == length
    assert [b[0] for b in pieces[1:]] == planted
    assert all(a[1] == b[0] for a, b in zip(pieces, pieces[1:]))


@pytest.mark.parametrize("seconds,count", [(12, 1), (20, 1), (30, 2), (60, 4), (240, 15)])
def test_planner_splits_long_regions_near_sixteen_seconds(seconds, count):
    envelope = speech(seconds, seconds)
    pieces = sets.plan_frames(envelope, 0, len(envelope), 20.0)
    assert len(pieces) == count
    assert all(10 * 50 <= b - a <= 20 * 50 for a, b in pieces)


def test_envelope_frames_are_twenty_milliseconds_of_high_passed_rms():
    wave = np.zeros(16000 + 100, dtype=np.float32)
    wave[8000:8320] = 0.5
    envelope = sets.envelope(wave)
    assert len(envelope) == 51                       # the last frame is shorter, as plan.rs keeps it
    assert envelope[0] == 0 and envelope[25] > 0.01 and envelope[40] < 1e-3   # a pulse through a 100 Hz high-pass


# ----- per-language groups, optional sources, labelling yields, the part 3 gate -----

def test_a_dict_group_shares_equally_by_language_then_by_hours():
    catalog = {"replay": {"mt": ["fleurs-train-mt"], "lv": ["yodas-granary-lv", "fleurs-train-lv"]}}
    mix = [{"group": "replay", "share": 0.2, "sources": "replay"}]
    shares = run.hour_shares(mix, catalog, {"fleurs-train-mt": 8.0, "yodas-granary-lv": 1.0, "fleurs-train-lv": 3.0})
    assert shares["fleurs-train-mt"] == pytest.approx(0.1)
    assert shares["yodas-granary-lv"] == pytest.approx(0.025) and shares["fleurs-train-lv"] == pytest.approx(0.075)
    assert run.group_sources(mix[0], catalog) == ["fleurs-train-mt", "yodas-granary-lv", "fleurs-train-lv"]


def test_a_source_without_hours_takes_no_share_of_an_hours_split():
    # Common Voice is manual: when its archive is absent its share goes to the other human Russian sets
    shares = run.hour_shares([{"group": "g", "share": 1.0, "sources": ["cv", "sova"]}], {}, {"sova": 10.0})
    assert shares["cv"] == 0 and shares["sova"] == pytest.approx(1.0)


def test_the_language_of_a_source():
    catalog = {"languages": {"librispeech": "en"}}
    assert [run.language_of(n, catalog) for n in ("librispeech", "fleurs-train-mt", "yodas-granary-lv", "icsi")] == ["en", "mt", "lv", None]


def test_label_hours_follow_the_measured_yield(tmp_path):
    path = tmp_path / "yield-ru.json"
    assert run.measured_yield(path, "base", 0.5) == (0.5, "default 0.5: no yield file")
    path.write_text(json.dumps({"rules": {"base": {"kept_share_of_hours": 0.4}}}))
    share, where = run.measured_yield(path, "base", 0.5)
    assert share == 0.4 and "yield-ru.json" in where


def test_the_gate_needs_better_on_average_and_no_group_worse_than_its_tolerance():
    rule = {"check": "gate", "what": "x", "groups": [
        {"what": "fleurs", "sets": ["f"], "languages": ["en"], "max_points": 0.1},
        {"what": "noise", "sets": ["n"], "languages": ["en"], "max_points": 0.1}]}
    ultra = {"f": {"en": wer(500, 10_000)}, "n": {"en": wer(1000, 10_000)}}
    assert run.judge(rule, ultra, {"f": {"en": wer(505, 10_000)}, "n": {"en": wer(800, 10_000)}})["pass"] is True
    assert run.judge(rule, ultra, {"f": {"en": wer(520, 10_000)}, "n": {"en": wer(800, 10_000)}})["pass"] is False
    assert run.judge(rule, ultra, {"f": {"en": wer(500, 10_000)}, "n": {"en": wer(1005, 10_000)}})["pass"] is False
    assert run.judge(rule, ultra, {"f": {"en": wer(500, 10_000)}})["pass"] is None


def test_a_full_scale_run_stops_when_the_first_pass_is_not_better(tmp_path):
    from types import SimpleNamespace

    check = {"pass": False, "mean_relative_change": 0.003, "worse_than_tolerance": [],
             "groups": [{"what": "noise", "ultra": 0.0882, "trained": 0.0889}]}
    (tmp_path / "gate.json").write_text(json.dumps({"step": 8, "check": check}))
    plan = SimpleNamespace(run_dir=tmp_path, gate_step=8, scaled=False)
    record = {}
    with pytest.raises(RuntimeError, match="not better than Ultra"):
        run.train_with_gate(plan, ["train.py"], tmp_path / "log", record)
    assert record["gate"]["stopped"] is True
