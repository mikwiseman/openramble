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

VERSIONS = [version for trial in TRIALS["trials"] for version in run.versions_of(TRIALS, trial)]


@pytest.mark.parametrize("key", sorted(TRIALS["trials"]))
def test_every_mix_sums_to_one_and_names_known_sets(key):
    trial = run.trial_of(TRIALS, key)
    assert math.isclose(sum(g["share"] for g in trial["mix"]), 1.0, abs_tol=1e-4)
    for name in trial["measure"] + trial.get("every_checkpoint", []):
        assert name in TRIALS["sets"], name
    for rule in trial["rule"]:
        for name in run.rule_sets(rule) + run.rule_sets(rule.get("target", {})):
            assert name in trial["measure"], (key, name)


def test_no_rule_and_no_checkpoint_reads_a_test_set():
    """Rule 4: the clips that decide are not the clips we report. A test set is read once, at the final stage."""
    tests = {name for name, entry in TRIALS["sets"].items() if entry.get("test")}
    assert {"fleurs_full", "quiet30", "after10", "golos_crowd", "fleurs-he", "ivrit-eval-d1-test"} <= tests
    assert not tests & {"fleurs_gate", "gate_after10", "golos_crowd_gate", "fleurs-dev-he", "ivrit-eval-d1-gate", "en_clean_gate"}
    rules = [(key, run.with_guard(TRIALS, run.trial_of(TRIALS, key))) for key in VERSIONS]
    rules.append(("combined", {"rule": [{"check": "gate", "what": "x", "sets": [n for g in TRIALS["combined"]["gate"] for n in g["sets"]]}], "measure": []}))
    for key, trial in rules:
        for rule in trial["rule"]:
            read = set(run.rule_sets(rule)) | set(run.rule_sets(rule.get("target", {})))
            assert not read & tests, (key, rule["what"], read & tests)
        assert not set(trial.get("every_checkpoint", [])) & tests, key
        assert not set(trial["measure"]) & tests, key                    # a trial does not even measure one


def test_a_plan_refuses_a_rule_that_reads_a_test_set(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "M", tmp_path / "m")
    monkeypatch.setitem(run.VARS, "TRAIN_ROOT", tmp_path)
    trial = {**run.trial_of(TRIALS, "T4"), "measure": ["fleurs_full"],
             "rule": [{"check": "delta", "kind": "guard", "what": "x", "set": "fleurs_full", "language": "en", "max_points": 0.5}]}
    plan = run.Plan(TRIALS, "T4", 0.01, True, {"--mode"}, nvidia=True, trial=trial)
    assert any("fleurs_full is a test set" in problem for problem in plan.problems)


def test_replay_is_thirty_percent_except_hebrew_which_is_half():
    for key in TRIALS["trials"]:
        trial = run.trial_of(TRIALS, key)
        replay = sum(g["share"] for g in trial["mix"] if g.get("replay"))
        # the 23 other languages are 15% of the hours in every trial, shared equally by language (more where the mix is smaller)
        others = next(g for g in trial["mix"] if g["sources"] == "replay_others")
        assert others["share"] >= 0.15 and isinstance(TRIALS["sources"]["replay_others"], dict) and len(TRIALS["sources"]["replay_others"]) == 23
        # T2's Russian replay is folded into its GigaAM-labelled Russian (one source, one label each), and T6's English
        # replay into its Qwen3-ASR-labelled English
        expected = {"T2": 0.25, "T2h": 0.52632, "T3": 0.5, "T6": 0.25}.get(key, 0.30)
        assert math.isclose(replay, expected, abs_tol=1e-4), (key, replay)


# ----- T1, the crowd trial, in three versions -----

OLD_T1 = {"hours": 300, "train": ["--mode", "distill", "--teacher", "live"],
          "loader": {"corrupt": {"room": 0.5, "voice": 0.3, "voice_snr": [0, 15], "noise": 0.8, "noise_snr": [-5, 20],
                                 "band": 0.15, "clip": 0.05, "level": 0.8, "noise_dir": "$DATA_ROOT/musan",
                                 "rir_dir": "$DATA_ROOT/rirs-noises/RIRS_NOISES/simulated_rirs"}}}


def test_t1_runs_as_three_versions_and_the_others_as_themselves():
    assert run.versions_of(TRIALS, "T1") == ["T1a", "T1b", "T1c", "T1d", "T1b2", "T1b3"]
    assert [run.versions_of(TRIALS, key) for key in ("T2", "T3", "T4", "T5", "T6")] == [["T2"], ["T3"], ["T4"], ["T5"], ["T6"]]
    assert run.TRIALS == [key for key in TRIALS["trials"]]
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
    assert silent["only_if"] == {"version": "T1c", "fails": "gate_only_babble4"} and silent["name"] != empty["name"]


def write_t1c(folder, passed, scale=1.0):
    """T1c's result with its checks in the rule's order, the one on the gate's only_babble4 passed or failed, and the
    checks of the guard every trial carries after them."""
    rule = run.with_guard(TRIALS, run.trial_of(TRIALS, "T1c"))["rule"]
    checks = [{"what": r["what"], "pass": passed if "gate_only_babble4" in run.rule_sets(r) else True} for r in rule]
    name = run.trial_of(TRIALS, "T1c")["name"] + ("" if scale == 1 else f"-x{scale:g}")
    (folder / f"{name}.json").write_text(json.dumps({"verdict": "fail", "rule": checks}))


def test_t1d_is_due_only_when_t1c_fails_on_the_gates_only_babble4(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "RESULTS", tmp_path)
    assert run.wanted(TRIALS, "T1c", 1.0) == (True, "")                          # no condition: always
    due, why = run.wanted(TRIALS, "T1d", 1.0)
    assert due is False and "no result yet" in why
    write_t1c(tmp_path, True)
    assert run.wanted(TRIALS, "T1d", 1.0)[0] is False                            # T1c is silent enough
    write_t1c(tmp_path, None)
    assert run.wanted(TRIALS, "T1d", 1.0)[0] is False                            # not measured, or not shown, is not failed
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


def test_the_crowd_model_is_judged_by_bad_takes_and_by_words_when_the_speaker_is_silent():
    trial = TRIALS["trials"]["T1"]
    deciding = [check for check in trial["rule"] if check.get("decides")]
    takes, silent = deciding
    # the one sized gain: bad takes with a far voice before or after the speaker, three conditions and both languages pooled
    assert (takes["check"], takes["kind"], takes["top"], takes["bottom"], takes["languages"]) == ("gap", "gain", "bad", "clip", ["en", "ru"])
    assert takes["sets"] == ["gate_after15", "gate_after10", "gate_before15"] and "per_language" not in takes and takes["sized"]
    target = takes["target"]             # the goal's own number, per condition and language, as a target
    assert (target["check"], target["max_bad_takes"], target["max_intruded"], target["file"], target["models"]) == (
        "crowd_limits", 0.13, 3.5, "$BOARDS/results/crowd-gate.json", ["fluid-speech-pro"])
    assert target["sets"] == takes["sets"] and target["conditions"] == ["after15", "after10", "before15"]
    assert (silent["sets"], silent["top"], silent["bottom"], silent["scale"], silent["target"]["below"]) == (["gate_only_babble4"], "written", "seconds", 60.0, 5.0)
    # every other gain is watched: the gate cannot show what it would ask (four voices 5 dB under), or has too few speakers
    watched = {run.rule_sets(check)[0] for check in trial["rule"] if check.get("watch") and check["kind"] == "gain"}
    assert watched == {"gate_far1_5", "gate_cross5", "gate_babble4_5", "gate_babble4_0", "gate_babble8_5", "en_background_speech_gate", "ru_background_speech_gate"}
    assert not [check for check in trial["rule"] if check["kind"] == "gain" and not check.get("decides") and not check.get("watch")]
    # guards: clean speech in each language, and the two-language trial's gate; recorded quiet speech is watched
    guards = [check for check in trial["rule"] if check["kind"] == "guard" and not check.get("watch")]
    assert [(c.get("sets"), c.get("max_points", c.get("limit"))) for c in guards] == [
        (["fleurs_gate", "fleurs-dev-en"], 0.5), (["fleurs_gate", "fleurs-dev-ru"], 0.5), (["step9"], -2.0)]
    (recorded,) = [check for check in trial["rule"] if check["kind"] == "guard" and check.get("watch")]
    assert recorded["sets"] == ["en_clean_gate", "ru_clean_gate"]
    crowd_gate = [name for name, entry in TRIALS["sets"].items() if entry.get("gate") == "crowd"]
    assert len(crowd_gate) == 11 and set(crowd_gate) <= set(trial["measure"])


def test_every_model_has_one_gain_that_decides_and_the_crowd_model_two():
    for key in TRIALS["trials"]:
        rule = run.trial_of(TRIALS, key)["rule"]
        deciding = [check for check in rule if check.get("decides")]
        assert len(deciding) == (2 if key == "T1" else 1), key
        assert all(check["kind"] == "gain" and not check.get("watch") for check in deciding)
        # nothing else asks for a gain inside the rule
        assert not [check for check in rule if check["kind"] == "gain" and not check.get("decides") and not check.get("watch")], key
    consequence = TRIALS["not_shown"]
    assert "double the hours" in consequence["gain"] and "does not ship" in consequence["gain"] and "pooled with a second set" in consequence["guard"]


def test_a_check_that_is_not_shown_says_what_that_leads_to(tmp_path, monkeypatch):
    from types import SimpleNamespace

    monkeypatch.setattr(run, "EVAL", tmp_path / "eval")
    monkeypatch.setattr(run, "RESULTS", tmp_path / "results")
    gain = {"check": "pooled_ratio", "kind": "gain", "decides": True, "what": "the gain", "sets": ["s"], "languages": ["en"], "max_ratio": 1.0, "strict": True}
    guard = {"check": "delta", "kind": "guard", "what": "the guard", "set": "s", "language": "en", "max_points": 0.03}
    def model(name, errors):
        folder = tmp_path / "eval" / name
        folder.mkdir(parents=True)
        rows = [[f"c{i}", e, 20] for i, e in enumerate(errors)]
        (folder / "s.words.measure.json").write_text(json.dumps({"each": {"words": {"columns": ["errors", "words"], "rows": {"en": rows}}}}))
    model("ultra", [1] * 400)
    model("run", [2] * 20 + [0] * 18 + [1] * 362)         # twenty clips worse and eighteen better: neither check is shown
    plan = SimpleNamespace(sets={"s": "x"}, ultra_name="ultra", name="run", trial={"rule": [gain, guard]}, gate_step=None, device="cpu")
    record = {}
    assert run.finish(TRIALS, plan, record, {}, 0.0) == "not shown"
    by_what = {check["what"]: check for check in record["rule"]}
    assert "does not ship" in by_what["the gain"]["leads_to"] and "pooled with a second set" in by_what["the guard"]["leads_to"]
    assert record["not_shown_leads_to"] == TRIALS["not_shown"]



def test_the_two_language_trial_guards_the_crowd_trials_gate():
    assert "per_language" not in TRIALS["trials"]["T4"]["rule"][0] and TRIALS["trials"]["T4"]["rule"][0]["decides"]
    guard = TRIALS["trials"]["T4"]["rule"][-1]
    assert (guard["kind"], guard["top"], guard["bottom"], guard["limit"]) == ("guard", "bad", "clip", 3.0)
    assert guard["sets"] == ["gate_after15", "gate_after10", "gate_before15"] and set(guard["sets"]) <= set(TRIALS["trials"]["T4"]["measure"])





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


def test_no_replay_language_is_drawn_for_more_than_three_passes():
    assert run.capped(0.1, [None, None, None]) == pytest.approx([0.1, 0.1, 0.1])
    assert run.capped(0.1, [0.02, None, None]) == pytest.approx([0.02, 0.14, 0.14])          # what the small one cannot take goes to the others
    assert run.capped(0.1, [0.02, 0.12, None]) == pytest.approx([0.02, 0.12, 0.16])
    assert run.capped(0.1, [0.02, 0.03, 0.04]) == pytest.approx([0.02, 0.03, 0.04])          # all at their caps: the group shrinks
    catalog = {"replay": {"mt": ["fleurs-train-mt"], "de": ["yodas-granary-de"], "fr": ["yodas-granary-fr"]}}
    mix = [{"group": "main", "share": 0.85, "sources": ["big"]},
           {"group": "replay", "share": 0.15, "sources": "replay", "cap_passes": 3.0}]
    hours = {"big": 10_000.0, "fleurs-train-mt": 8.0, "yodas-granary-de": 80.0, "yodas-granary-fr": 80.0}
    shares = run.hour_shares(mix, catalog, hours, trained_hours=2_000.0)        # 15% is 300 h, 100 h a language: Maltese holds 8
    assert shares["fleurs-train-mt"] * 2_000 == pytest.approx(24.0)             # three passes over its 8 hours
    assert shares["yodas-granary-de"] * 2_000 == pytest.approx(138.0) and shares["big"] == pytest.approx(0.85)
    assert sum(shares.values()) == pytest.approx(1.0)
    small = run.hour_shares(mix, catalog, hours, trained_hours=100.0)           # a trial: 5 h a language, and nobody is at a cap
    assert small["fleurs-train-mt"] == small["yodas-granary-de"] == pytest.approx(0.05)
    for key in TRIALS["trials"]:
        assert all(g.get("cap_passes") == 3.0 for g in run.trial_of(TRIALS, key)["mix"] if g["sources"] == "replay_others"), key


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


# ----- the rules: how each check reads its margin is in test_rules.py -----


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


# ----- clips with no speech -----

def test_a_clip_with_no_speech_is_silence_or_noise_at_its_level():
    rng = np.random.default_rng(1)
    assert not sets.quiet_clip("silence", None, 5, rng).any()
    for kind in ("room", "pink"):
        for dbfs in sets.NOSPEECH_LEVELS:
            wave = sets.quiet_clip(kind, dbfs, 5, rng)
            assert len(wave) == 5 * sets.RATE and wave.dtype == np.float32
            assert 20 * np.log10(np.sqrt(np.mean(wave.astype(np.float64) ** 2))) == pytest.approx(dbfs, abs=0.01)
    # room tone holds more of its power under 200 Hz than pink noise does
    def low_share(wave):
        power = np.abs(np.fft.rfft(wave)) ** 2
        return power[: 200 * 5].sum() / power.sum()
    assert low_share(sets.quiet_clip("room", -40, 5, rng)) > low_share(sets.quiet_clip("pink", -40, 5, rng))


def test_the_set_without_speech_is_the_same_every_time(tmp_path, monkeypatch):
    monkeypatch.setattr(sets, "OUT", tmp_path)
    first = sets.build_nospeech()
    rows = json.loads((tmp_path / "nospeech.json").read_text())
    assert first["clips"] == len(rows) == 35 and {r["language"] for r in rows} == {"none"} and not any(r["reference"] for r in rows)
    digest = [Path(r["path"]).read_bytes() for r in rows]
    sets.build_nospeech()
    assert digest == [Path(r["path"]).read_bytes() for r in json.loads((tmp_path / "nospeech.json").read_text())]


# ----- guards and their margins -----

def test_every_check_asks_for_a_gain_or_guards_and_every_guard_names_the_loss_we_refuse():
    rules = [(key, check) for key in TRIALS["trials"] for check in run.trial_of(TRIALS, key)["rule"]]
    rules += [("every trial", check) for check in TRIALS["nothing_worse"]["rule"]]
    for key, check in rules:
        assert check.get("kind") in ("gain", "guard"), (key, check["what"])
        if check["kind"] == "guard":
            assert check.get("refuse") and check.get("margin_note"), (key, check["what"])
        else:
            # a trial asks for a gain over Ultra that is shown; the goal's own number is a target beside it
            limit = check.get("max_ratio", 1.0) if check["check"] in ("pooled_ratio", "edges") else check.get("limit", 0.0)
            assert check["check"] == "falling" or limit in (0.0, 1.0), (key, check["what"])
    for group in TRIALS["combined"]["gate"]:
        assert group["refuse"] and "margin_of" in group


def test_a_guards_set_is_large_enough_or_the_file_says_it_is_not():
    """EVAL.md: half the margin's width at most half the refused loss, so a model that changed nothing passes almost always."""
    measured = json.loads((HERE.parent / "gate_margins.json").read_text())["guards"]
    for name in ("clean English", "clean Russian", "Russian punctuation and capitals", "clean English and Russian pooled"):
        entry = measured[name]
        assert entry["refused_loss"] > 0 and 0 <= entry["unchanged_runs_that_pass"] <= 1
        assert entry["large_enough"] == (entry["half_width"] <= entry["refused_loss"] / 2 + 1e-9)
    clean = [c for c in TRIALS["trials"]["T2"]["rule"] if c["check"] == "delta"][0]
    assert measured["clean English"]["refused_loss"] == clean["max_points"]





# ----- T1b a second time, T6, and the guard every trial carries -----

def test_the_crowd_mix_runs_three_times_with_three_seeds():
    first = run.trial_of(TRIALS, "T1b")
    same = ("loader", "mix", "hours", "rule", "measure")
    for key, seed in (("T1b2", "1"), ("T1b3", "2")):
        again = run.trial_of(TRIALS, key)
        assert {k: again[k] for k in same} == {k: first[k] for k in same}
        assert again["second_run_of"] == "T1b" and again["name"] != first["name"] and "only_if" not in again
        assert run.merged(TRIALS["common"]["train"], again["train"])[-2:] == ["--seed", seed] and again["train"][:4] == first["train"]
    assert "--seed" not in first["train"]                                           # train.py's own seed is 0



def test_the_english_trial_mirrors_the_russian_one():
    english, russian = TRIALS["trials"]["T6"], TRIALS["trials"]["T2"]
    labels = run.label_specs(english)
    assert [(spec["teacher"], spec["source"], spec["kept_hours"]) for spec in labels] == [("en", "peoples-speech", 150), ("en", "yodas-granary-en", 150)]
    assert run.label_specs(russian) == [russian["label"]] and run.label_specs(TRIALS["trials"]["T4"]) == []
    assert english["hours"] / sum(spec["kept_hours"] for spec in labels) == russian["hours"] / russian["label"]["kept_hours"]
    assert [group["share"] for group in english["mix"]] == [group["share"] for group in russian["mix"]]
    shares = run.hour_shares(english["mix"], TRIALS["sources"], {"peoples-speech": 150, "yodas-granary-en": 150, "librispeech": 960, "yodas-granary-ru": 8000})
    assert shares["peoples-speech"] == shares["yodas-granary-en"] == pytest.approx(0.2625)
    gain, watched, read, clean = english["rule"]
    # the measure is the share of clips with no error, after the leaderboard's normalizer, on the headset AMI and VoxPopuli
    assert (gain["check"], gain["kind"], gain["top"], gain["bottom"], gain["good"], gain["table"]) == ("gap", "gain", "clean", "clip", "above", "english")
    assert gain["sets"] == ["ami-validation-ihm", "voxpopuli-en-validation"] and "5.43%" in gain["target"]["note"]
    assert all(TRIALS["sets"][name]["score"] == "english" for name in gain["sets"]) and "ami-validation-sdm" not in english["measure"]
    assert watched["watch"] and watched["table"] == "english"
    assert (read["check"], read["kind"], read["set"], read["max_points"]) == ("delta", "guard", "librispeech-dev-other", 0.5)
    assert (clean["kind"], clean["languages"]) == ("guard", ["ru"])


def test_a_row_where_ultra_differs_is_written_more_often_up_to_a_cap():
    rule = TRIALS["trials"]["T6"]["draw_more"]
    assert (rule["field"], rule["per"], rule["max"]) == ("ultra_wer", 0.05, 4)
    assert [run.copies({"ultra_wer": value}, rule) for value in (0.0, 0.04, 0.05, 0.12, 0.2, 1.0)] == [1, 1, 2, 3, 4, 4]
    assert run.copies({}, rule) == 1                                               # a row that does not say is drawn as before


def test_the_russian_trial_is_judged_on_golos_and_has_an_arm_without_the_teachers_labels():
    russian, human = run.trial_of(TRIALS, "T2"), run.trial_of(TRIALS, "T2h")
    gain, golos, unseen, familiar, mixed, clean, marks = russian["rule"]
    # the one gain: Russian that nothing trains on, which is Golos and the two sets no model has seen, pooled
    assert gain["sets"] == ["golos_farfield_gate", "golos_crowd_gate", "openstt_youtube", "openstt_calls"] and gain["decides"]
    assert (gain["kind"], gain["strict"], gain["max_ratio"], gain["target"]["max_ratio"]) == ("gain", True, 1.0, 0.75)      # the goal: 25% fewer errors
    assert golos["watch"] and golos["sets"] == gain["sets"][:2] and unseen["watch"] and unseen["sets"] == gain["sets"][2:]
    assert (mixed["sets"], mixed["top"], mixed["bottom"], mixed["good"]) == (["ru-mixed-gate"], "latin_kept", "latin_words", "above")
    # the sets whose training parts the trial trains on are printed apart and are in no rule
    assert familiar["watch"] and familiar["sets"] == ["ruls_gate", "sova_devices_gate"]
    decided_on = {name for check in russian["rule"] if not check.get("watch") for name in run.rule_sets(check)}
    assert not {"ruls_gate", "sova_devices_gate"} & decided_on
    # the arm: the same rule and sets, the same human and replay hours, and no label step
    assert human["rule"] == russian["rule"] and human["measure"] == russian["measure"] and human["arm_of"] == "T2" and "base" not in human
    assert run.label_specs(human) == [] and human["name"] != russian["name"]
    hours = lambda trial: {g["group"].split(",")[0]: round(g["share"] * trial["hours"]) for g in trial["mix"]}  # noqa: E731
    assert hours(human) == {"Russian": 135, "replay English": 60, "replay 23 languages": 90}
    assert hours(russian)["replay English"] == 60 and hours(russian)["replay 23 languages"] == 90
    assert round(russian["mix"][1]["share"] * russian["hours"]) == 135



def test_every_trial_carries_the_guard_that_nothing_gets_worse():
    guard = TRIALS["nothing_worse"]["rule"]
    assert [check["check"] for check in guard] == ["languages", "silence", "alphabet"] and all(check["check"] in run.GUARD for check in guard)
    languages = guard[0]["sets"]
    assert len(languages) == 23 and not {"en", "ru"} & set(languages) and all(names[0] == f"fleurs-dev-{language}" for language, names in languages.items())
    # beside FLEURS validation, a validation set from another source where one is pinned; it may be missing
    assert languages["de"] == ["fleurs-dev-de", "voxpopuli-de-validation"] and TRIALS["sets"]["voxpopuli-de-validation"]["optional"]
    # Maltese and Latvian have 7 to 10 hours of replay, so they get a second guard where Common Voice validation is pinned
    assert languages["mt"] == ["fleurs-dev-mt", "commonvoice-mt-validation"] and languages["lv"][1] == "commonvoice-lv-validation"
    assert TRIALS["sets"]["commonvoice-mt-validation"]["optional"]
    assert {"nospeech", "nospeech_recorded", "gate_only_far1", "gate_only_babble4"} == set(guard[1]["sets"]) and TRIALS["sets"]["nospeech_recorded"]["draw_by"] == "source"
    for key in VERSIONS:
        plain = run.trial_of(TRIALS, key)
        trial = run.with_guard(TRIALS, plain)
        assert trial["rule"] == plain["rule"] + guard and {name for check in guard for name in run.rule_sets(check)} <= set(trial["measure"])
        assert all(name in TRIALS["sets"] for name in trial["measure"]), key
        assert run.with_guard(TRIALS, trial) is trial                                  # once
        assert trial.get("every_checkpoint", []) == plain.get("every_checkpoint", [])   # a trial reads it at its end


def nothing_worse(**trained):
    """Ultra and a trained model on two of the languages and the kinds of clips the guard reads."""
    def model(bg=1, de=1, words=0, wrong=0):
        return {"fleurs-dev-bg": {"each": {"words": {"columns": ["errors", "words"], "rows": {"bg": [[f"b{i}", bg, 20] for i in range(100)]}}}},
                "fleurs-dev-de": {"each": {"words": {"columns": ["errors", "words"], "rows": {"de": [[f"d{i}", de, 20] for i in range(100)]}}}},
                "nospeech": {"each": {"words": {"columns": ["written", "seconds"], "rows": {"none": [[f"n{i}", words, 30.0] for i in range(35)]}}}},
                "fleurs_gate": {"each": {"words": {"columns": ["wrong_script", "clip"],
                                                   "rows": {language: [[f"{language}{i}", int(i < wrong), 1] for i in range(100)] for language in ("en", "ru")}}}}}
    return model(), model(**trained)


LANGUAGES = {"check": "languages", "what": "x", "max_points": 0.5, "max_points_each": 2.0, "sets": {"bg": ["fleurs-dev-bg"], "de": ["fleurs-dev-de", "vox-de"]}}


def test_the_languages_pooled_must_hold_and_each_alone_is_watched():
    same = run.judge(LANGUAGES, *nothing_worse())
    assert same["verdict"] == "pass" and same["parts"][0]["what"] == "all languages pooled" and same["parts"][0]["clips"] == 200
    assert [p["what"] for p in same["parts"][1:]] == ["bg", "de, fleurs-dev-de", "de, vox-de"] and all(p["fails_only"] for p in same["parts"][1:])
    assert same["trained"]["not measured"] == ["de, vox-de"]              # a set that is not on the machine does not hold the check back
    worse = run.judge(LANGUAGES, *nothing_worse(de=2))                    # German five points worse on every clip
    assert worse["verdict"] == "fail" and worse["trained"]["shown worse"] == ["all languages pooled", "de, fleurs-dev-de"]
    # Bulgarian one point worse in all, from 20 clips of 100: pooled it is 0.5 points, which is the loss we refuse and is not shown under it
    ultra, trained = nothing_worse()
    trained["fleurs-dev-bg"]["each"]["words"]["rows"]["bg"][:20] = [[f"b{i}", 2, 20] for i in range(20)]
    noisy = run.judge(LANGUAGES, ultra, trained)
    assert noisy["parts"][0]["value"] == pytest.approx(0.5) and noisy["verdict"] == "not shown"
    assert noisy["parts"][1]["verdict"] in ("pass", "not shown")           # alone it is watched: only a shown loss of 2 points counts
    del trained["fleurs-dev-de"]
    assert run.judge(LANGUAGES, ultra, trained)["verdict"] == "incomplete"  # a language whose FLEURS set was not measured


def test_words_on_clips_without_speech_and_the_wrong_alphabet_are_guards_with_a_named_loss():
    silence = {"check": "silence", "what": "x", "sets": ["nospeech"], "max_more": 1.0}
    assert run.judge(silence, *nothing_worse())["verdict"] == "pass"
    wordy = run.judge(silence, *nothing_worse(words=2))                                    # four words a minute on every clip
    assert wordy["verdict"] == "fail" and wordy["ultra"] == {"nospeech": 0.0} and wordy["trained"] == {"nospeech": 4.0}
    alphabet = {"check": "alphabet", "what": "x", "sets": {"fleurs_gate": ["en", "ru"]}, "max_points": 0.5}
    assert run.judge(alphabet, *nothing_worse())["verdict"] == "pass"
    assert run.judge(alphabet, *nothing_worse(wrong=1))["verdict"] == "not shown"          # one clip in a hundred: at the loss, and not shown under it
    wrong = run.judge(alphabet, *nothing_worse(wrong=20))
    assert wrong["verdict"] == "fail" and wrong["trained"] == pytest.approx(0.2)









# ----- sets by name, stand-ins, and a run at reduced scale on a card -----

def test_a_set_named_by_its_manifest_is_found_anywhere_under_the_manifests(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "M", tmp_path)
    entry = {"manifest": "librispeech-dev-other"}
    assert run.spec_of(entry) == str(tmp_path / "gate" / "librispeech-dev-other.jsonl")    # where it is looked for until it is built
    (tmp_path / "trials" / "x").mkdir(parents=True)
    (tmp_path / "trials" / "x" / "librispeech-dev-other.jsonl").write_text("{}\n")         # a trial's mix is not a set
    (tmp_path / "test").mkdir()
    (tmp_path / "test" / "librispeech-dev-other.jsonl").write_text("{}\n")
    assert run.spec_of(entry) == str(tmp_path / "test" / "librispeech-dev-other.jsonl")


def test_the_fixed_numbers_of_a_gate_condition_are_read_under_the_boards_own_name(tmp_path):
    rule = {"check": "below_reference", "what": "x", "set": "gate_far1_5", "condition": "far1_5", "languages": ["en", "ru"],
            "file": str(tmp_path / "crowd-gate.json"), "models": ["fluid-speech-pro", "fluid-speech-mini"], "otherwise": {"en": 0.069}, "otherwise_from": "x"}
    (tmp_path / "crowd-gate.json").write_text(json.dumps({"fluid-speech-pro": {"far1_5": {"en": {"wer": 0.07, "wer_margin": [0.06, 0.08]}, "ru": {"wer": 0.09}}}}))
    assert run.reference_numbers(rule)[0] == {"en": 0.07, "ru": 0.09}


def test_a_stand_in_is_taken_only_when_its_file_and_key_are_there(tmp_path, monkeypatch):
    monkeypatch.setitem(run.VARS, "HOME", tmp_path)
    monkeypatch.setitem(run.VARS, "M", tmp_path / "m")
    gate = "$HOME/.openramble/voice/boards/crowd-gate/inputs.json:far1_5"
    assert run.standin_spec(TRIALS, "gate_far1_5", run.expand(gate)) is None
    board = tmp_path / ".openramble/voice/boards/crowd/inputs.json"
    board.parent.mkdir(parents=True)
    board.write_text(json.dumps({"far1_5": []}))
    assert run.standin_spec(TRIALS, "gate_far1_5", run.expand(gate)) == f"{board}:far1_5"   # the crowd test, the same condition
    assert run.standin_spec(TRIALS, "gate_cross5", run.expand(gate.replace("far1_5", "cross5"))) is None
    assert run.standin_spec(TRIALS, "nospeech", "x") is None


def test_a_run_at_reduced_scale_on_a_card_keeps_the_cards_settings(tmp_path, monkeypatch):
    monkeypatch.setattr(run, "M", tmp_path / "m")
    monkeypatch.setattr(run, "TRAIN_ROOT", tmp_path)
    monkeypatch.setitem(run.VARS, "TRAIN_ROOT", tmp_path)
    monkeypatch.setitem(run.VARS, "M", tmp_path / "m")
    flags = {"--mode", "--optimizer", "--device", "--autocast"}
    plan = run.Plan(TRIALS, "T3", 0.01, True, flags, nvidia=True)
    assert not any("test set" in problem for problem in plan.problems)
    train = dict(run.options(plan.train_args))
    assert plan.device == "cuda" and not plan.cpu and plan.scaled and train["--device"] == ["cuda"] and train["--autocast"] == ["bf16"]
    assert plan.batch_seconds == 300 and plan.steps == 120 and "--freeze-encoder-below" not in train       # 1,000 h x 0.01 in 300 s batches
    assert train["--warmup-steps"] == ["5"] and plan.checkpoint_every == 40                              # three checkpoints for the rule to read
    assert plan.ultra_name == "ultra-subset"                                                             # its own folder, beside the real baseline
    assert not any("NVIDIA" in problem for problem in plan.problems)
    full = run.Plan(TRIALS, "T3", 1.0, True, flags, nvidia=True)
    assert dict(run.options(full.train_args))["--warmup-steps"] == ["500"] and full.checkpoint_every == 500 and full.ultra_name == "ultra"
