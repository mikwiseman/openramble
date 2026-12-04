import itertools
import json

import numpy as np
import pytest
import torch
from conftest import TRAIN_ROOT, make_source, need_tokenizer

from data.loader import Config, Loader, cost, fits
from data.manifest import TestOnlyRefused, write_rows

pytestmark = need_tokenizer


def sources(workdir, **kw):
    for seed, language in enumerate(("en", "ru", "de")):
        make_source(workdir, language, 30, seed + 1, **kw)
    return workdir


def test_a_test_set_is_refused_at_start(workdir):
    sources(workdir)
    make_source(workdir / "held", "en", 3, 9, use="test", source="board")
    with pytest.raises(TestOnlyRefused):
        Loader(workdir)


def test_a_test_row_is_refused_while_streaming(workdir):
    rows = make_source(workdir, "en", 5, 1)
    rows[3]["use"] = "test"
    write_rows(workdir / "synthetic-en.jsonl", rows)
    loader = Loader(workdir, config=Config(buffer_size=10, bins_estimate=20, num_buckets=2))
    with pytest.raises(TestOnlyRefused):
        list(itertools.islice(loader.stream, 10))


@pytest.mark.skipif(not (TRAIN_ROOT / "manifests" / "test").exists(), reason="the board manifests are not built here")
def test_the_russian_boards_and_hebrew_fleurs_are_refused():
    folder = TRAIN_ROOT / "manifests" / "test"
    for path in sorted(folder.glob("*.jsonl")):
        with pytest.raises(TestOnlyRefused):
            Loader(path)


def test_the_batch_bound_holds(workdir):
    sources(workdir)
    (workdir / "loader.json").write_text(json.dumps({"joint_gb": 0.25, "joined": 0.3, "buffer_size": 200,
                                                     "bins_estimate": 200}))
    loader = Loader(workdir, batch_seconds=40.0)
    batches = [items for _, items in itertools.islice(loader.jobs(), 300)]
    assert all(fits(items, 40.0, loader.max_cells) for items in batches)
    used = [max(cost(items)[0] / 40.0, cost(items)[1] / loader.max_cells) for items in batches]
    assert np.median(used) > 0.6                                       # and batches are not left nearly empty
    assert any(len(items) > 1 for items in batches)


def test_the_bound_holds_on_real_tensors(workdir):
    sources(workdir)
    loader = Loader(workdir, batch_seconds=30.0, config=Config(joint_gb=0.2, buffer_size=100, bins_estimate=100, workers=0))
    for batch in itertools.islice(loader.batches(), 20):
        count, samples = batch["audio"].shape
        assert int(batch["audio_lens"].max()) == samples and count * samples / 16000 <= 30.0 + 1e-6
        from data.compose import encoder_frames
        cells = count * encoder_frames(samples) * (int(batch["token_lens"].max()) + 1)
        assert cells <= loader.max_cells


def test_one_seed_gives_identical_batches_with_any_number_of_workers(workdir):
    sources(workdir, word_times=True)
    (workdir / "loader.json").write_text(json.dumps({"joined": 0.3, "cut": 0.3, "buffer_size": 100, "bins_estimate": 100}))
    runs = [list(itertools.islice(Loader(workdir, seed=5, pairs=True).batches(workers=w), 8)) for w in (0, 2, 2)]
    for a, b in zip(runs[0], runs[1]):
        assert a["ids"] == b["ids"] and a["recipes"] == b["recipes"]
        assert torch.equal(a["audio"], b["audio"]) and torch.equal(a["clean"], b["clean"])
        assert torch.equal(a["tokens"], b["tokens"])
    assert all(torch.equal(a["audio"], b["audio"]) for a, b in zip(runs[1], runs[2]))
    other = list(itertools.islice(Loader(workdir, seed=6).batches(workers=0), 8))
    assert [b["ids"] for b in other] != [b["ids"] for b in runs[0]]


def test_skip_resumes_at_the_same_batch(workdir):
    sources(workdir)
    config = Config(buffer_size=100, bins_estimate=100, workers=0)
    whole = list(itertools.islice(Loader(workdir, seed=3, config=config).batches(), 9))
    resumed = list(itertools.islice(Loader(workdir, seed=3, config=config).batches(skip=6), 3))
    for a, b in zip(whole[6:], resumed):
        assert a["index"] == b["index"] and a["ids"] == b["ids"] and torch.equal(a["audio"], b["audio"])


def test_shares_are_fixed(workdir):
    sources(workdir)
    config = Config(shares={"synthetic-en": 3, "synthetic-ru": 1, "synthetic-de": 0}, joined=0.0, cut=0.0)
    loader = Loader(workdir, config=config)
    stream = iter(loader.stream)
    counts = {}
    for n in range(1, 401):
        item = next(stream)
        counts[item.parts[0]["source"]] = counts.get(item.parts[0]["source"], 0) + 1
        assert abs(counts.get("synthetic-en", 0) - 0.75 * n) <= 1.0    # exact after every row, give or take one
    assert "synthetic-de" not in counts


def test_joined_and_cut_items_come_out_of_the_stream(workdir):
    sources(workdir, word_times=True)
    loader = Loader(workdir, batch_seconds=30.0, config=Config(joined=0.3, cut=0.3))
    items = list(itertools.islice(loader.stream, 400))
    joined = [i for i in items if i.kind == "joined"]
    cut = [i for i in items if i.kind == "cut"]
    assert 80 < len(joined) < 160 and 60 < len(cut) < 160
    assert all(len({p["language"] for p in i.parts}) == len(i.parts) >= 2 for i in joined)
    assert all(i.duration <= 30.0 for i in items)
    assert any(len(i.parts) == 3 for i in joined)


def test_labels_outside_the_vocabulary_are_dropped_and_yo_is_folded(workdir):
    make_source(workdir, "he", 10, 1)
    rows = make_source(workdir, "ru", 10, 2)
    rows[0]["text"] = "ёлка"
    write_rows(workdir / "synthetic-ru.jsonl", rows)
    loader = Loader(workdir, config=Config(joined=0.0))
    stream = iter(loader.stream)
    items = list(itertools.islice(stream, 30))
    assert all(i.language == "ru" for i in items)
    assert loader.stream.stats["dropped, letters not in the vocabulary: synthetic-he"] > 0
    yo = loader.labels.ids("ёлка")
    assert loader.labels.unknown not in yo and yo == loader.labels.ids("елка")
    assert loader.labels.writable('He said "hello" — «привет»') and not loader.labels.writable("ok שלום")


def test_pairs_give_the_clean_clip_beside_the_corrupted_one(workdir):
    sources(workdir)
    loader = Loader(workdir, pairs=True, config=Config(workers=0, buffer_size=100, bins_estimate=100))
    seen_changed = seen_same = False
    for batch in itertools.islice(loader.batches(), 10):
        for row, recipe in enumerate(batch["recipes"]):
            same = torch.equal(batch["audio"][row], batch["clean"][row])
            seen_changed |= not same
            seen_same |= same and not recipe
            assert same == (not recipe)
    assert seen_changed
