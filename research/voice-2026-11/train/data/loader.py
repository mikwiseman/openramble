#!/usr/bin/env python3
"""The loader: manifests in, padded batches out.

    loader = Loader("~/.openramble/voice/train/manifests/mechanics", seed=0, batch_seconds=30)
    for batch in loader.batches(skip=0):      # endless; skip=k resumes after k batches
        batch["audio"], batch["audio_lens"]     # [B, S] float32 at 16 kHz, corrupted
        batch["clean"]                          # the same audio before corruption (pairs=True)
        batch["tokens"], batch["token_lens"]    # [B, U] label ids, padded with 0

How a batch is made, all in the main process and all from one seed:
  1. Each source (the `source` of its manifest files) is an endless stream of its rows,
     shuffled shard by shard and row by row, in a new order on every pass. A row marked
     "use": "test" stops the loader with TestOnlyRefused.
  2. The sources are interleaved by fixed shares (loader.json "shares", equal by default),
     exactly: after n rows each source has had its share of n, give or take one.
  3. Each row becomes a plain item, a joined item (rows in other languages taken from a
     short look-ahead), a cut item or an empty item, whose speaker is left out and whose
     label is empty (compose.py); its label is turned into token ids, and its corruptions
     are planned (corrupt.py). The crowd may add a stretch before and after the speaker,
     within the length limit and the joint bound.
  4. Lhotse's DynamicBucketingSampler groups items of similar length, with a constraint that
     bounds both the padded audio (items x longest) and the joint network's output (items x
     frames x (tokens + 1) of the longest). Lhotse closes a batch after the item that makes it
     full, so a batch can overshoot; such a batch is split until every part fits.
Workers only read audio and carry out the plans, so a batch is the same with any number of
workers, and resuming is replaying the plans of the first k batches without reading audio.

The settings live in the manifest folder's loader.json (all optional):

    {"shares": {"fleurs-en": 1, "fleurs-ru": 1}, "joined": 0.1, "cut": 0.1, "empty": 0, "max_seconds": 30,
     "joint_gb": null, "workers": 2, "num_buckets": 10, "buffer_size": 2000, "bins_estimate": 2000,
     "tokenizer": null,
     "corrupt": {"noise": 0.5, "noise_snr": [0, 30], "noise_dir": "/data/musan/noise", "rir_dir": null}}

Loading speed alone, without the model:

    $TRAIN_PY -m data.loader MANIFEST --workers 1 2 4 6 --batches 40 --batch-seconds 60
"""
from __future__ import annotations

import argparse
import itertools
import json
import os
import sys
import time
import zlib
from collections import Counter, deque
from dataclasses import asdict, dataclass, field, fields
from pathlib import Path

import numpy as np
import torch
from lhotse.dataset.sampling.base import SamplingConstraint
from lhotse.dataset.sampling.dynamic_bucketing import DynamicBucketingSampler

from . import compose, corrupt
from .manifest import first_row, manifest_files, read_rows, refuse_test

TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
N_DURATIONS = 5          # Ultra's TDT durations 0..4: the joint writes vocabulary + blank + 5 scores
LOOKAHEAD = 64           # rows a joined item may look ahead for other languages


@dataclass
class Config:
    shares: dict | None = None
    joined: float = 0.1
    joined_level_gap_db: float = compose.LEVEL_GAP_DB
    cut: float = 0.1
    empty: float = 0.0                 # share of items without a speaker: far talkers, place noise or both, an empty label
    max_seconds: float = 30.0
    joint_gb: float | None = None      # None: 1 GB per 40 s of padded audio (the pilot measured 1.0 GB for 4 x 12 s)
    workers: int = 2
    num_buckets: int = 10
    buffer_size: int = 2000
    bins_estimate: int = 2000
    tokenizer: str | None = None
    corrupt: dict = field(default_factory=dict)

    @classmethod
    def for_manifest(cls, manifest: Path) -> "Config":
        manifest = Path(manifest)
        path = manifest / "loader.json" if manifest.is_dir() else None
        values = json.loads(path.read_text()) if path and path.exists() else {}
        unknown = set(values) - {f.name for f in fields(cls)}
        if unknown:
            raise ValueError(f"{path}: unknown settings {sorted(unknown)}")
        return cls(**values)


class Labels:
    """Label text to token ids with the model's SentencePiece vocabulary.

    The v3 vocabulary has no "ё", which would become the unknown token; it is written "е", as
    the model writes it. Punctuation the vocabulary lacks (quotes, long dashes) stays the unknown
    token, as in the pilot. A label with a letter the vocabulary cannot write at all (Hebrew
    before the vocabulary is extended) is refused by the stream."""

    def __init__(self, path: str | Path | None = None):
        import sentencepiece

        self.path = str(path or TRAIN_ROOT / "v3-skeleton" / "tokenizer.model")
        self.sp = sentencepiece.SentencePieceProcessor(model_file=self.path)
        self.unknown = self.sp.unk_id()
        self.size = self.sp.get_piece_size()
        self.fold_yo = self.unknown in self.sp.encode_as_ids("ё")
        self._letter_ok: dict[str, bool] = {}

    def _fold(self, text: str) -> str:
        return text.replace("ё", "е").replace("Ё", "Е") if self.fold_yo else text

    def ids(self, text: str) -> list[int]:
        return self.sp.encode_as_ids(self._fold(text))

    def writable(self, text: str) -> bool:
        """Every letter of the text has a piece in the vocabulary."""
        for char in set(self._fold(text)):
            if char not in self._letter_ok:
                self._letter_ok[char] = not char.isalpha() or self.unknown not in self.sp.encode_as_ids(char)
            if not self._letter_ok[char]:
                return False
        return True


# ----- 1 and 2: sources and shares -----

def source_rows(files: list[Path], name: str, seed: int):
    for epoch in itertools.count():
        rng = np.random.default_rng([seed, zlib.crc32(name.encode()), epoch])
        count = 0
        for file_index in rng.permutation(len(files)):
            rows = list(read_rows(files[file_index]))
            for row_index in rng.permutation(len(rows)):
                row = rows[row_index]
                if row["source"] != name:
                    raise ValueError(f"{files[file_index]} mixes sources {name} and {row['source']}")
                yield refuse_test(row, str(files[file_index]))
                count += 1
        if count == 0:
            raise ValueError(f"source {name} has no rows")


def interleave(streams: dict, shares: dict):
    """Smooth weighted round robin: the source with the most unspent share goes next."""
    names = sorted(n for n in streams if shares[n] > 0)
    total = sum(shares[n] for n in names)
    credit = dict.fromkeys(names, 0.0)
    while True:
        for name in names:
            credit[name] += shares[name]
        best = max(names, key=credit.__getitem__)
        credit[best] -= total
        yield next(streams[best])


# ----- 3: items -----

class Stream:
    """The items, endless. Every iteration starts again from the seed and yields the same items,
    which is what Lhotse's bucket estimate and a resumed run rely on."""

    def __init__(self, files_by_source, shares, config: Config, labels: Labels, settings, noise_files,
                 rir_files, seed: int, limit_seconds: float, max_cells: int, voice_pool: list | None = None):
        self.files_by_source, self.shares, self.config, self.labels = files_by_source, shares, config, labels
        self.settings, self.noise_files, self.rir_files = settings, noise_files, rir_files
        self.voice_pool = voice_pool or []
        self.seed, self.limit, self.max_cells = seed, limit_seconds, max_cells
        self.stats = Counter()

    def __iter__(self):
        self.stats = Counter()
        return self._items()

    def _items(self):
        config, stats = self.config, self.stats
        rng = np.random.default_rng([self.seed, 1])
        rows = interleave({n: source_rows(f, n, self.seed) for n, f in self.files_by_source.items()}, self.shares)
        reserve, recent = deque(), deque(maxlen=256)

        def usable(row) -> bool:
            if row["duration"] > self.limit:
                stats[f"dropped too long: {row['source']}"] += 1
                return False
            if not self.labels.writable(row["text"]):
                stats[f"dropped, letters not in the vocabulary: {row['source']}"] += 1
                return False
            return True

        def fresh():
            while True:
                row = next(rows)
                if usable(row):
                    return row

        while True:
            row = reserve.popleft() if reserve else fresh()
            recent.append(row)
            stats[f"rows: {row['source']}"] += 1
            draw = rng.random()
            item = None
            if draw >= 1.0 - config.empty:                        # the top of the draw, so the other kinds keep theirs
                item = compose.empty(row)
            elif draw < config.joined:
                item = self._join(row, rng, reserve, fresh)
            elif draw < config.joined + config.cut and row.get("word_times"):
                item = compose.cut(row, rng)
            item = item or compose.plain(row)
            item.tokens = self.labels.ids(item.text)
            if item.samples > int(self.limit * compose.RATE):      # rounding to samples can add a fraction of one
                stats[f"dropped over the length limit: {item.kind}"] += 1
                continue
            if item.frames * (len(item.tokens) + 1) > self.max_cells:
                stats[f"dropped over the joint bound: {item.kind}"] += 1
                continue
            other = recent[int(rng.integers(len(recent)))]       # a second voice: a recent clip not in this item
            inside = {p["id"] for p in item.parts}
            voice = None if other["id"] in inside else other
            scene = None
            if self.settings.crowd > 0 or item.kind == "empty":
                # The crowd may make the item longer, as far as the length limit and the joint bound allow.
                spare = min(int(self.limit * compose.RATE),
                            compose.samples_for_frames(self.max_cells // (len(item.tokens) + 1))) - item.samples
                scene = corrupt.Scene(samples=item.samples, spare=max(0, spare),
                                      languages=frozenset(p["language"] for p in item.parts),
                                      near=[r for r in recent if r["id"] not in inside], pool=self.voice_pool)
            item.recipe = corrupt.plan(rng, self.settings, self.noise_files, self.rir_files, voice, scene,
                                       empty=item.kind == "empty")
            if "crowd" in item.recipe:
                item.samples += item.recipe["crowd"]["lead"] + item.recipe["crowd"]["trail"]
                stats["items with a crowd"] += 1
                stats["items made longer by the crowd"] += item.samples > item.speech_samples
            stats[f"items: {item.kind}"] += 1
            yield item

    def _join(self, row, rng, reserve: deque, fresh):
        want = 3 if rng.random() < 1 / 3 else 2
        budget = self.limit - row["duration"] - compose.GAP_SECONDS[1] * (want - 1)
        parts, used, pulled = [row], {row["language"]}, 0
        while len(parts) < want:
            found = next((i for i, r in enumerate(reserve) if r["language"] not in used and r["duration"] <= budget), None)
            if found is None:
                if pulled >= LOOKAHEAD:
                    break
                reserve.append(fresh())
                pulled += 1
                continue
            other = reserve[found]
            del reserve[found]
            parts.append(other)
            used.add(other["language"])
            budget -= other["duration"]
        if len(parts) < 2:
            self.stats["joined fell back to plain: no other language near"] += 1
            return None
        return compose.join([parts[i] for i in rng.permutation(len(parts))], rng,
                            level_gap_db=self.config.joined_level_gap_db)


# ----- 4: the bound and the batches -----

def cost(items) -> tuple[float, int]:
    """(padded seconds, joint output cells) of a batch."""
    longest = max(i.samples for i in items) / compose.RATE
    return len(items) * longest, len(items) * max(i.frames for i in items) * (max(len(i.tokens) for i in items) + 1)


def fits(items, max_seconds: float, max_cells: int) -> bool:
    seconds, cells = cost(items)
    return seconds <= max_seconds + 1e-6 and cells <= max_cells


def split(items, max_seconds: float, max_cells: int) -> list[list]:
    batches, current = [], []
    for item in items:
        if current and not fits(current + [item], max_seconds, max_cells):
            batches.append(current)
            current = []
        current.append(item)
    if current:
        batches.append(current)
    return batches


@dataclass
class JointBound(SamplingConstraint):
    """Lhotse constraint: items x longest <= max_seconds and items x frames x (tokens + 1) <= max_cells."""
    max_seconds: float
    max_cells: int
    count: int = 0
    longest: float = 0.0
    frames: int = 0
    tokens: int = 0

    def add(self, item) -> None:
        self.count += 1
        self.longest = max(self.longest, item.duration)
        self.frames = max(self.frames, item.frames)
        self.tokens = max(self.tokens, len(item.tokens))

    def _over(self, count: int) -> bool:
        return count * self.longest > self.max_seconds + 1e-6 or count * self.frames * (self.tokens + 1) > self.max_cells

    def exceeded(self) -> bool:
        return self._over(self.count)

    def close_to_exceeding(self) -> bool:
        return self._over(self.count + 1)

    def reset(self) -> None:
        self.count, self.longest, self.frames, self.tokens = 0, 0.0, 0, 0

    def measure_length(self, item) -> float:
        return item.duration


def pad(waves: list[np.ndarray]) -> tuple[torch.Tensor, torch.Tensor]:
    lengths = torch.tensor([len(w) for w in waves], dtype=torch.long)
    batch = torch.zeros(len(waves), int(lengths.max()), dtype=torch.float32)
    for row, wave in enumerate(waves):
        batch[row, : len(wave)] = torch.from_numpy(wave)
    return batch, lengths


class Build(torch.utils.data.Dataset):
    """Runs in the workers: reads the audio and carries out the plans of one batch."""

    def __init__(self, pairs: bool):
        self.pairs = pairs

    def __getitem__(self, job):
        index, items = job
        clean = [compose.render(item) for item in items]
        done = [corrupt.apply(wave, item.recipe) for wave, item in zip(clean, items)]
        audio, audio_lens = pad([wave for wave, _ in done])
        lengths = torch.tensor([len(i.tokens) for i in items], dtype=torch.long)
        tokens = torch.zeros(len(items), max(1, int(lengths.max())), dtype=torch.long)
        for row, item in enumerate(items):
            tokens[row, : len(item.tokens)] = torch.tensor(item.tokens, dtype=torch.long)
        batch = {"index": index, "audio": audio, "audio_lens": audio_lens, "tokens": tokens, "token_lens": lengths,
                 "ids": [i.id for i in items], "kinds": [i.kind for i in items], "languages": [i.language for i in items],
                 "sources": [[p["source"] for p in i.parts] for i in items], "texts": [i.text for i in items],
                 "parts": [len(i.parts) for i in items], "recipes": [i.recipe for i in items],
                 "reports": [report for _, report in done]}
        if self.pairs:
            # What a clean teacher hears: silence where the crowd adds time, and for an item without a speaker.
            batch["clean"] = pad([corrupt.teacher(wave, item.recipe) for wave, item in zip(clean, items)])[0]
        return batch


def keep(batch):
    return batch


class Loader:
    def __init__(self, manifest, seed: int = 0, batch_seconds: float = 30.0, pairs: bool = False,
                 config: Config | None = None, tokenizer: str | None = None):
        """`tokenizer` is the model's SentencePiece file (train.py --extend-vocab passes the 9,206-piece
        one); it must agree with loader.json's "tokenizer" when both are given."""
        self.manifest = Path(manifest).expanduser()
        self.config = config or Config.for_manifest(self.manifest)
        if tokenizer:
            if self.config.tokenizer and Path(self.config.tokenizer).resolve() != Path(tokenizer).resolve():
                raise ValueError(f"loader.json names the tokenizer {self.config.tokenizer}, the model uses {tokenizer}")
            self.config.tokenizer = str(tokenizer)
        if self.config.joined + self.config.cut + self.config.empty > 1.0 + 1e-9:
            raise ValueError("joined, cut and empty are shares of the items: together they are over 1")
        self.seed, self.pairs, self.batch_seconds = seed, pairs, batch_seconds
        files_by_source: dict[str, list[Path]] = {}
        for path in manifest_files(self.manifest):
            row = refuse_test(first_row(path), str(path))
            files_by_source.setdefault(row["source"], []).append(path)
        shares = self.config.shares or dict.fromkeys(files_by_source, 1.0)
        missing, extra = set(files_by_source) - set(shares), set(shares) - set(files_by_source)
        if missing or extra:
            raise ValueError(f"shares must name every source: missing {sorted(missing)}, unknown {sorted(extra)}")
        self.shares = {name: float(shares[name]) for name in files_by_source}
        self.labels = Labels(self.config.tokenizer)
        joint_gb = self.config.joint_gb if self.config.joint_gb is not None else batch_seconds / 40.0
        self.max_cells = int(joint_gb * 1e9 / (4 * (self.labels.size + 1 + N_DURATIONS)))
        self.limit = min(self.config.max_seconds, batch_seconds)
        self.settings = corrupt.Settings.from_dict(self.config.corrupt)
        self.voice_pool = corrupt.voice_pool(self.settings)
        self.stream = Stream(files_by_source, self.shares, self.config, self.labels, self.settings,
                             corrupt.audio_files(self.settings.noise_dir), corrupt.audio_files(self.settings.rir_dir),
                             seed, self.limit, self.max_cells, self.voice_pool)

    def describe(self) -> dict:
        return {"manifest": str(self.manifest), "shares": self.shares, "seed": self.seed, "pairs": self.pairs,
                "batch_seconds": self.batch_seconds, "item_seconds_limit": self.limit, "max_cells": self.max_cells,
                "tokenizer": self.labels.path, "config": asdict(self.config), "corrupt": asdict(self.settings),
                "far_pool_clips": len(self.voice_pool)}

    def jobs(self):
        """(batch index, items) forever, in the main process, without audio."""
        sampler = DynamicBucketingSampler(
            self.stream, constraint=JointBound(self.batch_seconds, self.max_cells), num_buckets=self.config.num_buckets,
            shuffle=True, seed=self.seed, buffer_size=self.config.buffer_size,
            num_cuts_for_bins_estimate=self.config.bins_estimate, drop_last=False)
        index = 0
        for cuts in sampler:
            for items in split(list(cuts), self.batch_seconds, self.max_cells):
                yield index, items
                index += 1

    def batches(self, skip: int = 0, workers: int | None = None):
        jobs = self.jobs()
        for _ in range(skip):
            next(jobs)
        workers = self.config.workers if workers is None else workers
        loader = torch.utils.data.DataLoader(
            Build(self.pairs), batch_size=None, sampler=jobs, num_workers=workers, collate_fn=keep,
            prefetch_factor=4 if workers else None, generator=torch.Generator().manual_seed(self.seed))
        return iter(loader)


# ----- loading speed alone -----

def tree_rss() -> int:
    import psutil

    process = psutil.Process()
    total = process.memory_info().rss
    for child in process.children(recursive=True):
        try:
            total += child.memory_info().rss
        except psutil.Error:
            pass
    return total


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--workers", type=int, nargs="+", default=[1, 2, 4, 6])
    parser.add_argument("--batches", type=int, default=40)
    parser.add_argument("--warmup", type=int, default=4)
    parser.add_argument("--batch-seconds", type=float, default=60.0)
    parser.add_argument("--pairs", action="store_true")
    parser.add_argument("--out", type=Path, default=Path(__file__).resolve().parent.parent / "results" / "data_loader_speed.json")
    args = parser.parse_args()
    torch.set_num_threads(1)
    results = []
    for workers in args.workers:
        loader = Loader(args.manifest, batch_seconds=args.batch_seconds, pairs=args.pairs)
        batches = loader.batches(workers=workers)
        started = time.perf_counter()
        for _ in range(args.warmup):
            next(batches)
        warm = time.perf_counter()
        items = clips = 0
        audio = peak = 0.0
        for _ in range(args.batches):
            batch = next(batches)
            items += len(batch["ids"])
            clips += sum(batch["parts"])
            audio += float(batch["audio_lens"].sum()) / compose.RATE
            peak = max(peak, tree_rss())
        seconds = time.perf_counter() - warm
        row = {"workers": workers, "batches": args.batches, "items": items, "source_clips": clips,
               "audio_hours": audio / 3600, "seconds": seconds, "items_per_second": items / seconds,
               "source_clips_per_second": clips / seconds, "audio_hours_per_hour": audio / seconds,
               "startup_seconds": warm - started, "peak_rss_with_workers_gb": peak / 1e9}
        results.append(row)
        print(json.dumps(row), flush=True)
        del batches
    summary = {"manifest": str(args.manifest), "batch_seconds": args.batch_seconds, "pairs": args.pairs,
               "cpu": os.cpu_count(), "torch_threads": 1, "results": results,
               "loader": Loader(args.manifest, batch_seconds=args.batch_seconds).describe()}
    args.out.parent.mkdir(exist_ok=True)
    args.out.write_text(json.dumps(summary, indent=1) + "\n")
    print(f"wrote {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
