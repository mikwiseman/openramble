import numpy as np
import pytest
from conftest import RATE, make_source

from data import compose
from data.audio import level_db


def test_joined_clip_has_the_right_duration_label_gaps_and_levels(workdir):
    rows = [make_source(workdir, language, 1, seed)[0] for seed, language in enumerate(("en", "ru", "de"))]
    for seed in range(20):
        rng = np.random.default_rng(seed)
        chosen = rows[: 2 + seed % 2]
        item = compose.join(chosen, rng)
        wave = compose.render(item)
        assert len(wave) == item.samples
        assert item.text == " ".join(r["text"] for r in chosen)
        assert item.language == "+".join(r["language"] for r in chosen)
        assert item.samples == sum(p["samples"] for p in item.parts) + sum(
            b["at"] - (a["at"] + a["samples"]) for a, b in zip(item.parts, item.parts[1:]))
        for a, b in zip(item.parts, item.parts[1:]):
            gap = (b["at"] - (a["at"] + a["samples"])) / RATE
            assert compose.GAP_SECONDS[0] - 1e-4 <= gap <= compose.GAP_SECONDS[1] + 1e-4
            assert np.all(wave[a["at"] + a["samples"] : b["at"]] == 0)
        levels = [level_db(wave[p["at"] : p["at"] + p["samples"]]) for p in item.parts]
        assert abs(max(levels) - compose.PART_LEVEL_DB) < 0.05           # the loudest part at the reference level
        for level, part in zip(levels, item.parts):
            assert abs(level - part["level_db"]) < 0.05                    # every part where it was planned
        assert max(levels) - min(levels) <= compose.LEVEL_GAP_DB + 0.05   # gaps of 0 to 25 dB


def test_joined_parts_must_differ_in_language(workdir):
    rows = make_source(workdir, "en", 2, 1)
    with pytest.raises(AssertionError):
        compose.join(rows, np.random.default_rng(0))


def words_inside(row, start, end):
    """The words whose whole time lies inside [start, end]."""
    words = row["text"].split()
    return [w for w, (a, b) in zip(words, row["word_times"]) if a >= start - 1e-9 and b <= end + 1e-9]


def test_cut_labels_are_the_words_inside_the_cut(workdir):
    rows = make_source(workdir, "en", 6, 2, durations=(6.0, 14.0), word_times=True)
    modes = set()
    for seed in range(200):
        row = rows[seed % len(rows)]
        item = compose.cut(row, np.random.default_rng(seed))
        assert item is not None
        part = item.parts[0]
        start, end = part["offset"] - row["offset"], part["offset"] - row["offset"] + part["samples"] / RATE
        assert item.text.split() == words_inside(row, start, end)
        assert len(item.text.split()) >= compose.MIN_CUT_WORDS and item.duration >= compose.MIN_CUT_SECONDS - 1e-3
        assert len(compose.render(item)) == item.samples
        modes.add((start > 0, end < row["duration"] - 1e-6))
    assert modes == {(True, False), (False, True), (True, True)}       # start, end and both


def test_no_cut_next_to_a_word_without_time(workdir):
    row = make_source(workdir, "en", 1, 3, durations=(10.0, 10.0), word_times=True)[0]
    row["word_times"][4] = None
    assert all(index not in (4, 5) for index, _ in compose.boundaries(row))
    row["word_times"] = [None] * len(row["word_times"])
    assert compose.cut(row, np.random.default_rng(0)) is None


def test_plain_item_is_the_row_as_recorded(workdir):
    row = make_source(workdir, "ru", 1, 4)[0]
    item = compose.plain(row)
    assert item.text == row["text"] and item.samples == int(round(row["duration"] * RATE))
    assert len(compose.render(item)) == item.samples


def test_encoder_frames_follow_nemo():
    import torch
    from nemo.collections.asr.parts.submodules.subsampling import calc_length

    samples = torch.arange(1600, 16000 * 31, 37)
    mel = torch.floor_divide(samples + 512 - 512, 160)          # FilterbankFeatures.get_seq_len, n_fft 512, hop 160
    nemo = calc_length(mel, all_paddings=2, kernel_size=3, stride=2, ceil_mode=False, repeat_num=3)
    assert [compose.encoder_frames(int(n)) for n in samples] == nemo.tolist()


def test_reference_words_take_times_only_where_the_model_wrote_them():
    from data.word_times import reference_times

    decoded = [("as", 0.0, 0.2), ("knowledge", 0.3, 0.8), ("of", 0.9, 1.0), ("greek", 1.1, 1.5),
               ("uh", 1.6, 1.7), ("decline", 1.8, 2.3), ("the", 2.5, 2.6), ("west", 2.7, 3.0)]
    times = reference_times("As knowledge of Greek declined, the West.", decoded)
    assert times == [[0.0, 0.2], [0.3, 0.8], [0.9, 1.0], [1.1, 1.5], None, [2.5, 2.6], [2.7, 3.0]]
    row = {"text": "As knowledge of Greek declined, the West.", "word_times": times, "duration": 3.2}
    # no boundary next to the word the model wrote differently; the inserted "uh" lies between Greek and declined
    assert [index for index, _ in compose.boundaries(row)] == [1, 2, 3, 6]


def test_a_boundary_snaps_to_the_quiet_point_before_the_emission():
    from data.word_times import snap_times

    wave = np.full(RATE * 3, 0.1, dtype=np.float32)
    wave[int(0.95 * RATE) : int(1.0 * RATE)] = 0.0                       # the real gap, 100 ms before the emission
    times = [[0.2, 1.1], [1.1, 1.8], [2.0, 2.6]]                          # contiguous, then a real pause
    snapped = snap_times(wave, times)
    assert abs(snapped[0][1] - 0.97) < 0.03 and snapped[1][0] == snapped[0][1]
    assert snapped[1][1] == 1.8 and snapped[2][0] == 2.0                  # a pause is left alone
    assert times[0][1] == 1.1                                             # the input is not changed
