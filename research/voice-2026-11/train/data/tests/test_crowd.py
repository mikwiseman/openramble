"""The crowd mix, items without a speaker, and the promise that the old mix keeps its batches."""
import hashlib
import itertools
import json
import os

import numpy as np
import pytest
import soundfile as sf
import torch
from conftest import RATE, make_source, need_tokenizer, speechlike, write_clip

from data import compose, corrupt
from data.audio import rms
from data.loader import Config, Loader, fits
from data.manifest import TestOnlyRefused

OLD_MIX = {"room": 0.5, "voice": 0.3, "voice_snr": [0, 15], "noise": 0.8, "noise_snr": [-5, 20],
           "band": 0.15, "clip": 0.05, "level": 0.8}       # trials.json T1 before the crowd, and T1a now
CROWD = {"crowd": 1.0, "crowd_extend": 0.5, "room": 0.3, "noise": 0.5, "level": 0.5}


def rows_of(workdir, languages=("en", "ru"), count=6, durations=(2.0, 6.0)):
    return [row for seed, language in enumerate(languages)
            for row in make_source(workdir, language, count, seed + 1, durations=durations)]


def scene_of(rows, samples, spare=0, languages=("en",), pool=None):
    return corrupt.Scene(samples=samples, spare=spare, languages=frozenset(languages), near=rows, pool=pool or [])


def on_mask(crowd, samples):
    mask = np.zeros(samples, dtype=bool)
    for talker in crowd["talkers"]:
        mask[talker["at"] : talker["at"] + talker["samples"]] = True
    return mask


def db_under(speech, background, mask):
    return 20 * np.log10(rms(speech) / np.sqrt(np.sum(background.astype(np.float64) ** 2) / np.count_nonzero(mask)))


# ----- levels -----

@pytest.mark.parametrize("talkers", [1, 4, 8])
@pytest.mark.parametrize("snr", [0.0, 5.0, 10.0, 20.0])
def test_the_crowd_sits_at_the_planned_level_under_the_speaker(workdir, talkers, snr):
    rows = rows_of(workdir)
    clean = 0.3 * speechlike(5.0, 40)                   # quiet enough that no sum reaches full scale
    settings = corrupt.Settings(crowd=1.0, crowd_talkers=(talkers, talkers), crowd_extend=1.0)
    crowd = corrupt.plan_crowd(np.random.default_rng(talkers), settings, [], scene_of(rows, len(clean), spare=4 * RATE))
    crowd["snr"] = snr
    mixed, report = corrupt.apply(clean, {"crowd": crowd})
    assert "scaled_to_full_scale" not in report and len(crowd["talkers"]) == talkers
    lead = crowd["lead"]
    background = mixed.copy()
    background[lead : lead + len(clean)] -= clean                 # what is left is the crowd alone
    assert abs(db_under(clean, background, on_mask(crowd, len(mixed))) - snr) < 0.5
    assert abs(report["crowd_snr"] - snr) < 0.5


def test_each_talker_sits_at_its_own_level(workdir):
    rows = rows_of(workdir)
    clean = 0.3 * speechlike(6.0, 41)
    half = len(clean) // 2
    room = {"rt60": 0.4, "drr": -15.0, "seed": 3}
    talkers = [{"audio": rows[0]["audio"], "offset": 0.0, "duration": rows[0]["duration"], "phase": 0.2,
                "at": 0, "samples": half, "db": -4.0, "room": room},
               {"audio": rows[7]["audio"], "offset": 0.0, "duration": rows[7]["duration"], "phase": 0.6,
                "at": half, "samples": len(clean) - half, "db": 5.0, "room": dict(room, seed=4)}]
    crowd = {"snr": 6.0, "lead": 0, "trail": 0, "talkers": talkers}
    mixed, report = corrupt.apply(clean, {"crowd": crowd})
    background = mixed - clean
    first, second = (20 * np.log10(rms(clean) / rms(piece)) for piece in (background[:half], background[half:]))
    assert abs((first - second) - 9.0) < 0.5                       # 5 dB above and 4 dB below: 9 dB apart
    assert abs(report["crowd_levels"][0] - first) < 0.5 and abs(report["crowd_levels"][1] - second) < 0.5
    assert abs(db_under(clean, background, np.ones(len(clean), bool)) - 6.0) < 0.5


def test_the_sum_is_0_to_20_db_under_with_most_clips_at_0_to_10(workdir):
    rows = rows_of(workdir)
    rng = np.random.default_rng(0)
    settings = corrupt.Settings(crowd=1.0)
    levels = np.array([corrupt.plan_crowd(rng, settings, [], scene_of(rows, 5 * RATE))["snr"] for _ in range(4000)])
    assert levels.min() >= 0.0 and levels.max() <= 20.0
    assert 0.70 < np.mean(levels < 10.0) < 0.80
    own = [t["db"] for _ in range(300) for t in corrupt.plan_crowd(rng, settings, [], scene_of(rows, 5 * RATE))["talkers"]]
    assert min(own) >= -3.0 and max(own) <= 3.0 and np.std(own) > 1.0


# ----- how many talkers, where they come from, when they talk -----

def test_one_to_eight_talkers_every_count_as_likely(workdir):
    rows = rows_of(workdir)
    rng = np.random.default_rng(1)
    counts = [len(corrupt.plan_crowd(rng, corrupt.Settings(crowd=1.0), [], scene_of(rows, 4 * RATE))["talkers"])
              for _ in range(4000)]
    shares = np.bincount(counts, minlength=9) / len(counts)
    assert shares[0] == 0 and len(shares) == 9 and all(0.09 < share < 0.16 for share in shares[1:])
    few = corrupt.Settings(crowd=1.0, crowd_talkers=(2, 3))
    assert {len(corrupt.plan_crowd(rng, few, [], scene_of(rows, 4 * RATE))["talkers"]) for _ in range(200)} == {2, 3}


def test_talkers_come_from_the_same_language_another_one_or_the_far_pool(workdir):
    rows = rows_of(workdir, languages=("en", "ru", "de"))
    language = {row["audio"]: row["language"] for row in rows}
    pool = [{"audio": str(write_clip(workdir / "far.wav", 30.0, 77)), "offset": 0.0, "duration": 30.0}]
    rng = np.random.default_rng(2)
    settings = corrupt.Settings(crowd=1.0, crowd_pool=0.3)
    talkers = [t for _ in range(600) for t in corrupt.plan_crowd(rng, settings, [], scene_of(rows, 4 * RATE, pool=pool))["talkers"]]
    share = {name: np.mean([t["from"] == name for t in talkers]) for name in ("same", "other", "pool")}
    assert 0.25 < share["pool"] < 0.35 and 0.30 < share["same"] < 0.40 and 0.30 < share["other"] < 0.40
    assert all(language[t["audio"]] == "en" for t in talkers if t["from"] == "same")
    assert all(language[t["audio"]] != "en" for t in talkers if t["from"] == "other")
    # a pool clip longer than its stretch gives a window of it, read once and not repeated
    for talker in (t for t in talkers if t["from"] == "pool"):
        assert talker["phase"] == 0.0 and abs(talker["duration"] - talker["samples"] / RATE) < 1e-9
        assert 0.0 <= talker["offset"] <= 30.0 - talker["duration"] + 1e-9
    # without a pool, and without another language, every talker is of the speaker's language
    only = [row for row in rows if row["language"] == "en"]
    assert {t["from"] for _ in range(50) for t in corrupt.plan_crowd(rng, settings, [], scene_of(only, 4 * RATE))["talkers"]} == {"same"}
    assert corrupt.plan_crowd(rng, settings, [], scene_of([], 4 * RATE)) is None


def test_one_item_does_not_get_the_same_clip_twice_while_others_are_left(workdir):
    rows = rows_of(workdir, languages=("en",), count=8)
    rng = np.random.default_rng(3)
    settings = corrupt.Settings(crowd=1.0, crowd_talkers=(8, 8))
    for _ in range(50):
        talkers = corrupt.plan_crowd(rng, settings, [], scene_of(rows, 4 * RATE))["talkers"]
        assert len({t["audio"] for t in talkers}) == 8


def test_crowd_talker_longer_than_one_clip_chains_distinct_clips_instead_of_looping(workdir):
    rows = rows_of(workdir, languages=("en",), count=8, durations=(1.5, 2.0))
    rng = np.random.default_rng(11)
    settings = corrupt.Settings(crowd=1.0, crowd_talkers=(3, 3), crowd_extend=1.0, crowd_seconds=(2.0, 2.0))
    crowd = corrupt.plan_crowd(rng, settings, [], scene_of(rows, 6 * RATE, spare=6 * RATE), empty=True)
    first = crowd["talkers"][0]
    assert first["samples"] == 10 * RATE
    assert "pieces" in first and len(first["pieces"]) >= 5
    audios = [piece["audio"] for piece in first["pieces"]]
    assert len(audios) == len(set(audios))
    total, on, levels = corrupt.crowd_sum(crowd, 10 * RATE)
    assert len(total) == 10 * RATE and on.all() and all(level > 0 for level in levels)


def test_talkers_start_and_stop_at_random_times(workdir):
    rows = rows_of(workdir)
    rng = np.random.default_rng(4)
    total = 8 * RATE
    talkers = [t for _ in range(800) for t in corrupt.plan_crowd(rng, corrupt.Settings(crowd=1.0, crowd_extend=0.0), [],
                                                                 scene_of(rows, total))["talkers"]]
    starts = np.array([t["at"] for t in talkers])
    stops = np.array([t["at"] + t["samples"] for t in talkers])
    assert starts.min() >= 0 and stops.max() <= total and (stops - starts).min() >= RATE // 2
    whole = np.mean((starts == 0) & (stops == total))
    late = np.mean(starts > 0)
    early = np.mean(stops < total)
    assert 0.2 < whole < 0.32 and 0.4 < late < 0.6 and 0.4 < early < 0.6       # each end random half the time
    assert np.std(starts[starts > 0]) > RATE and np.std(stops[stops < total]) > RATE


def test_a_talker_is_a_far_voice_with_a_weak_direct_path(workdir):
    rows = rows_of(workdir)
    rng = np.random.default_rng(5)
    rooms = [t["room"] for _ in range(200) for t in corrupt.plan_crowd(rng, corrupt.Settings(crowd=1.0), [], scene_of(rows, 4 * RATE))["talkers"]]
    assert all(-30.0 <= room["drr"] <= -5.0 and 0.2 <= room["rt60"] <= 1.0 for room in rooms)
    assert len({room["seed"] for room in rooms}) == len(rooms)              # each talker its own room
    response = corrupt.far_room({"rt60": 0.5, "drr": -20.0, "seed": 1}).astype(np.float64)
    assert abs(10 * np.log10(response[0] ** 2 / np.sum(response[1:] ** 2)) - (-20.0)) < 0.01
    # a response from a file: its direct sound is turned down to the planned ratio, and never up
    recorded = np.zeros(4000, dtype=np.float32)
    recorded[200], recorded[240:] = 1.0, 0.02 * np.random.default_rng(0).standard_normal(3760)
    sf.write(str(workdir / "rir.wav"), recorded, RATE, subtype="FLOAT")
    def ratio(response):
        response = response.astype(np.float64)
        return 10 * np.log10(np.sum(response[: corrupt.DIRECT] ** 2) / np.sum(response[corrupt.DIRECT :] ** 2))
    natural = ratio(corrupt.file_room(str(workdir / "rir.wav")))
    assert abs(ratio(corrupt.far_room({"file": str(workdir / "rir.wav"), "drr": -12.0})) - (-12.0)) < 0.01
    assert abs(ratio(corrupt.far_room({"file": str(workdir / "rir.wav"), "drr": natural + 6.0})) - natural) < 0.01
    files = [str(workdir / "rir.wav")]
    planned = corrupt.plan_crowd(rng, corrupt.Settings(crowd=1.0), files, scene_of(rows, 4 * RATE))["talkers"]
    assert all(t["room"]["file"] == files[0] and "rt60" not in t["room"] for t in planned)


# ----- background before the speaker and after -----

def test_the_clip_grows_by_up_to_five_seconds_before_and_after(workdir):
    rows = rows_of(workdir)
    rng = np.random.default_rng(6)
    settings = corrupt.Settings(crowd=1.0, crowd_extend=1.0)
    plans = [corrupt.plan_crowd(rng, settings, [], scene_of(rows, 6 * RATE, spare=20 * RATE)) for _ in range(600)]
    leads, trails = (np.array([p[key] for p in plans]) / RATE for key in ("lead", "trail"))
    for lengths in (leads, trails):
        assert lengths.min() >= 0.0 and lengths.max() <= 5.0 and lengths.max() > 4.5 and 2.0 < lengths.mean() < 3.0
    for crowd in plans:                                # one talker runs through the whole of the longer item
        first = crowd["talkers"][0]
        assert first["at"] == 0 and first["samples"] == crowd["lead"] + 6 * RATE + crowd["trail"]
    # the length limit comes first
    tight = [corrupt.plan_crowd(rng, settings, [], scene_of(rows, 6 * RATE, spare=RATE)) for _ in range(300)]
    assert max(p["lead"] + p["trail"] for p in tight) <= RATE and max(p["lead"] + p["trail"] for p in tight) > 0.9 * RATE
    none = [corrupt.plan_crowd(rng, settings, [], scene_of(rows, 6 * RATE, spare=0)) for _ in range(50)]
    assert all(p["lead"] == p["trail"] == 0 for p in none)
    share = np.mean([bool(p["lead"] or p["trail"]) for p in
                     (corrupt.plan_crowd(rng, corrupt.Settings(crowd=1.0, crowd_extend=0.3), [],
                                         scene_of(rows, 6 * RATE, spare=20 * RATE)) for _ in range(2000))])
    assert 0.26 < share < 0.34


def test_the_speaker_stays_whole_between_the_added_stretches_and_the_teacher_hears_silence_there(workdir):
    rows = rows_of(workdir)
    clean = 0.3 * speechlike(4.0, 42)
    settings = corrupt.Settings(crowd=1.0, crowd_extend=1.0, crowd_seconds=(1.0, 5.0))
    crowd = corrupt.plan_crowd(np.random.default_rng(7), settings, [], scene_of(rows, len(clean), spare=10 * RATE))
    lead, trail = crowd["lead"], crowd["trail"]
    assert lead >= RATE and trail >= RATE
    recipe = {"crowd": crowd, "noise": {"kind": "pink", "seed": 9, "snr": 15.0}}
    mixed, _ = corrupt.apply(clean, recipe)
    without, _ = corrupt.apply(clean, dict(recipe, mute=True))             # the same scene, the speaker left out
    assert len(mixed) == len(without) == lead + len(clean) + trail
    assert np.allclose(mixed[lead : lead + len(clean)] - without[lead : lead + len(clean)], clean, atol=1e-6)
    assert np.array_equal(mixed[:lead], without[:lead]) and np.array_equal(mixed[lead + len(clean) :], without[lead + len(clean) :])
    assert rms(mixed[:lead]) > 1e-4 and rms(mixed[lead + len(clean) :]) > 1e-4   # background, not silence
    quiet = corrupt.teacher(clean, recipe)
    assert len(quiet) == len(mixed) and not quiet[:lead].any() and not quiet[lead + len(clean) :].any()
    assert np.array_equal(quiet[lead : lead + len(clean)], clean)
    assert not corrupt.teacher(clean, dict(recipe, mute=True)).any()
    assert corrupt.teacher(clean, {"noise": recipe["noise"]}) is clean      # the old mix: the clean clip itself


# ----- the far pool -----

def test_the_far_pool_is_a_folder_a_manifest_or_both_and_never_a_test_set(workdir):
    (workdir / "speech" / "deep").mkdir(parents=True)
    write_clip(workdir / "speech" / "a.wav", 3.0, 1)
    write_clip(workdir / "speech" / "deep" / "b.wav", 7.5, 2)
    rows = make_source(workdir / "far", "en", 4, 5, source="ami-sdm")
    settings = corrupt.Settings(voice_dir=str(workdir / "speech"), voice_manifest=str(workdir / "far" / "ami-sdm.jsonl"))
    pool = corrupt.voice_pool(settings)
    assert sorted(round(entry["duration"], 2) for entry in pool[:2]) == [3.0, 7.5] and len(pool) == 6
    assert [entry["audio"] for entry in pool[2:]] == [row["audio"] for row in rows]
    both = corrupt.Settings.from_dict({"voice_manifest": [str(workdir / "far"), str(workdir / "far" / "ami-s*")]})
    assert len(corrupt.voice_pool(both)) == 8 and corrupt.voice_pool(corrupt.Settings()) == []
    with pytest.raises(FileNotFoundError):
        corrupt.voice_pool(corrupt.Settings(voice_manifest=str(workdir / "far" / "icsi*")))
    make_source(workdir / "held", "en", 2, 6, use="test", source="ami-sdm-test")
    with pytest.raises(TestOnlyRefused):
        corrupt.voice_pool(corrupt.Settings(voice_manifest=str(workdir / "held")))


# ----- through the loader -----

def digest(loader, batches):
    rows = []
    for index, items in itertools.islice(loader.jobs(), batches):
        for item in items:
            recipe = json.loads(json.dumps(item.recipe))
            if "voice" in recipe:
                recipe["voice"]["audio"] = os.path.basename(recipe["voice"]["audio"])
            rows.append([index, item.id, item.kind, item.samples, item.tokens, recipe])
    return hashlib.sha256(json.dumps(rows, sort_keys=True).encode()).hexdigest()


def three_sources(workdir, **kw):
    for seed, language in enumerate(("en", "ru", "de")):
        make_source(workdir, language, 30, seed + 1, **kw)
    return workdir


@need_tokenizer
def test_the_old_mix_keeps_its_batches(workdir):
    """Sixty batches of plans (ids, lengths, labels, every corruption) as the loader made them on 30 November
    2026, before the crowd was added. T1a trains on the old mix, and it must be the mix T1 had."""
    three_sources(workdir, word_times=True)
    small = {"buffer_size": 100, "bins_estimate": 100}
    for config, expected in ((Config(joined=0.0, cut=0.0, corrupt=dict(OLD_MIX), **small), "ee633fb7c0ee2fce6c1fe1e7892ca3b67d5fd1746c3e8645330f1f0197688eb6"),
                             (Config(joined=0.3, cut=0.3, corrupt=dict(OLD_MIX), **small), "a8543aeb49986ea214d9f7428a9c38f60d51c31b4e56072c2b3605a8da4f7291"),
                             (Config(**small), "f063f22f6cc647ff91d974b26d41a9920bf3b943ea9c19d517d06c880397420b")):
        assert digest(Loader(workdir, seed=5, batch_seconds=30.0, config=config), 60) == expected


@need_tokenizer
def test_crowd_and_empty_items_are_the_same_with_any_number_of_workers(workdir):
    three_sources(workdir, word_times=True)
    write_clip(workdir / "far-speech.wav", 40.0, 99)
    (workdir / "pool").mkdir()
    os.replace(workdir / "far-speech.wav", workdir / "pool" / "far-speech.wav")
    (workdir / "loader.json").write_text(json.dumps({"joined": 0.2, "cut": 0.2, "empty": 0.15, "buffer_size": 100, "bins_estimate": 100,
                                                     "corrupt": dict(CROWD, voice_dir=str(workdir / "pool"))}))
    runs = [list(itertools.islice(Loader(workdir, seed=5, pairs=True).batches(workers=w), 10)) for w in (0, 1, 3)]
    for other in runs[1:]:
        for a, b in zip(runs[0], other):
            assert a["ids"] == b["ids"] and a["recipes"] == b["recipes"] and a["kinds"] == b["kinds"]
            assert torch.equal(a["audio"], b["audio"]) and torch.equal(a["clean"], b["clean"])
            assert torch.equal(a["audio_lens"], b["audio_lens"]) and torch.equal(a["tokens"], b["tokens"])
    kinds = [kind for batch in runs[0] for kind in batch["kinds"]]
    recipes = [recipe for batch in runs[0] for recipe in batch["recipes"]]
    assert "empty" in kinds and any(r.get("crowd", {}).get("lead") for r in recipes)
    assert any(t["from"] == "pool" for r in recipes for t in r.get("crowd", {}).get("talkers", []))
    again = list(itertools.islice(Loader(workdir, seed=5, pairs=True).batches(skip=7, workers=0), 3))
    for a, b in zip(runs[0][7:], again):                                    # and a resumed run gets them too
        assert a["index"] == b["index"] and torch.equal(a["audio"], b["audio"])


@need_tokenizer
def test_the_empty_share_is_kept_and_such_an_item_has_no_speaker_and_no_label(workdir):
    three_sources(workdir)
    config = Config(joined=0.0, cut=0.0, empty=0.2, workers=0, buffer_size=100, bins_estimate=100, corrupt={"crowd": 0.6, "noise": 0.5})
    loader = Loader(workdir, seed=1, batch_seconds=30.0, pairs=True, config=config)
    items = list(itertools.islice(loader.stream, 3000))
    empty = [item for item in items if item.kind == "empty"]
    assert 0.18 < len(empty) / len(items) < 0.22
    assert all(item.text == "" and item.tokens == [] and item.recipe["mute"] for item in empty)
    assert all("crowd" in item.recipe or "noise" in item.recipe for item in empty)       # never nothing at all
    holds = [("crowd" in item.recipe, "noise" in item.recipe) for item in empty[20:]]     # the first have few clips near
    for kind in ((True, False), (False, True), (True, True)):
        assert 0.25 < holds.count(kind) / len(holds) < 0.42
    assert not any(item.kind == "empty" for item in itertools.islice(Loader(workdir, config=Config()).stream, 500))
    with pytest.raises(ValueError):
        Loader(workdir, config=Config(joined=0.5, cut=0.4, empty=0.2))
    seen = 0
    for batch in itertools.islice(loader.batches(), 25):
        for row, kind in enumerate(batch["kinds"]):
            if kind != "empty":
                continue
            seen += 1
            length = int(batch["audio_lens"][row])
            assert int(batch["token_lens"][row]) == 0 and batch["texts"][row] == ""
            assert not batch["clean"][row].any()                             # the teacher hears silence
            assert rms(batch["audio"][row, :length].numpy()) > 1e-5           # the student hears the room
    assert seen >= 5


@need_tokenizer
def test_an_empty_item_is_the_scene_without_its_speaker(workdir):
    three_sources(workdir)
    config = Config(joined=0.0, cut=0.0, empty=1.0, workers=0, buffer_size=50, bins_estimate=50,
                    corrupt={"crowd": 1.0, "band": 0, "clip": 0, "level": 0})
    loader = Loader(workdir, seed=2, batch_seconds=30.0, config=config)
    checked = 0
    for item in itertools.islice(loader.stream, 60):
        if "crowd" not in item.recipe or "noise" in item.recipe:
            continue
        speech = compose.render(item)
        alone, report = corrupt.apply(speech, item.recipe)
        if "scaled_to_full_scale" in report:
            continue
        crowd = item.recipe["crowd"]
        assert len(alone) == item.samples == crowd["lead"] + len(speech) + crowd["trail"]
        # the talkers sit where they would with the speaker there: the planned dB under the speech that is left out
        assert abs(db_under(speech, alone, on_mask(crowd, len(alone))) - crowd["snr"]) < 0.5
        checked += 1
    assert checked >= 5


@need_tokenizer
def test_longer_items_stay_inside_the_batch_bound(workdir):
    three_sources(workdir)
    config = Config(joined=0.2, cut=0.0, joint_gb=0.25, workers=0, buffer_size=200, bins_estimate=200,
                    corrupt={"crowd": 1.0, "crowd_extend": 1.0})
    loader = Loader(workdir, seed=3, batch_seconds=40.0, config=config)
    batches = [items for _, items in itertools.islice(loader.jobs(), 200)]
    assert all(fits(items, 40.0, loader.max_cells) for items in batches)
    items = [item for batch in batches for item in batch]
    longer = [item for item in items if item.samples > item.speech_samples]
    assert len(longer) > len(items) // 2 and all(item.samples <= 40 * RATE for item in items)
    assert all(item.samples - item.speech_samples <= 10 * RATE for item in longer)
    assert all(item.frames * (len(item.tokens) + 1) <= loader.max_cells for item in items)
    for batch in itertools.islice(loader.batches(), 12):
        lengths = [int(n) for n in batch["audio_lens"]]
        planned = [r["crowd"]["lead"] + r["crowd"]["trail"] if "crowd" in r else 0 for r in batch["recipes"]]
        assert int(batch["audio"].shape[1]) == max(lengths) and all(extra <= length for extra, length in zip(planned, lengths))


def test_the_longest_clip_for_a_number_of_frames():
    for frames in (1, 2, 7, 150, 500):
        longest = compose.samples_for_frames(frames)
        assert compose.encoder_frames(longest) == frames and compose.encoder_frames(longest + 1) == frames + 1
