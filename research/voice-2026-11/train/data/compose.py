"""Items: what one training example is made of, and how its clean audio is built.

    plain   one manifest row as recorded
    joined  two or three rows in different languages, 0.1 to 0.5 s of silence between them,
            each part at its own level: parts are first brought to one level, then each is
            lowered by 0 to 25 dB, so the gaps between parts are 0 to 25 dB (step 9 of the pilot:
            the model drops a language exactly where it is quieter). The label is the texts in order.
    cut     one row cut at a random word boundary at the start, the end or both; the label is
            the words inside the cut. Needs the row's word_times (word_times.py).
    empty   one row whose speaker is left out: corrupt.py puts the talkers and the noise that
            would be behind the speaker at their levels, and the label is empty.

`join()` and `cut()` decide everything from a seeded generator in the loader's main process;
`render()` reads the audio in a worker. Lengths are planned in samples: the rendered speech has
exactly `item.speech_samples` samples, and the item `item.samples`, which is longer when the
crowd adds a stretch before or after the speaker (corrupt.py).
"""
from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

from .audio import RATE, gain_for, read_clip

GAP_SECONDS = (0.1, 0.5)
LEVEL_GAP_DB = 25.0
PART_LEVEL_DB = -30.0     # loudest part of a joined clip, before any level corruption
MIN_CUT_WORDS = 2
MIN_CUT_SECONDS = 1.0


@dataclass
class Item:
    id: str
    kind: str                    # plain, joined, cut or empty
    parts: list                  # [{"id", "audio", "offset", "samples", "at", "level_db" or None, "language", "source", "text"}]
    samples: int                 # length at 16 kHz, with what the crowd adds before and after the speech
    text: str                    # the label
    tokens: list = field(default_factory=list)
    recipe: dict = field(default_factory=dict)

    @property
    def duration(self) -> float:
        return self.samples / RATE

    @property
    def language(self) -> str:
        return "+".join(p["language"] for p in self.parts)

    @property
    def frames(self) -> int:
        return encoder_frames(self.samples)

    @property
    def speech_samples(self) -> int:
        return max(part["at"] + part["samples"] for part in self.parts)


def encoder_frames(samples: int) -> int:
    """Encoder output frames for a clip, as the encoder reports them: NeMo's valid mel length
    (FilterbankFeatures.get_seq_len: (samples + 512 - 512) // 160, no +1), then calc_length of
    three stride-2 convolutions with kernel 3 and padding 1, as Ultra's subsampler has.
    train.py checks it against the encoder on every batch."""
    frames = samples // 160
    for _ in range(3):
        frames = (frames - 1) // 2 + 1
    return frames


def samples_for_frames(frames: int) -> int:
    """The longest clip, in samples, that the encoder turns into `frames` frames or fewer."""
    return frames * 1280 + 159


def part_of(row: dict, samples: int | None = None, offset: float = 0.0, text: str | None = None) -> dict:
    return {"id": row["id"], "audio": row["audio"], "offset": row["offset"] + offset,
            "samples": samples if samples is not None else int(round(row["duration"] * RATE)),
            "at": 0, "level_db": None, "language": row["language"], "source": row["source"],
            "text": row["text"] if text is None else text}


def plain(row: dict) -> Item:
    part = part_of(row)
    return Item(id=row["id"], kind="plain", parts=[part], samples=part["samples"], text=row["text"])


def empty(row: dict) -> Item:
    """The row with its speaker left out. The row's audio is still read, because the talkers and the
    noise are set at the levels they would have behind it."""
    part = part_of(row, text="")
    return Item(id=f"empty:{row['id']}", kind="empty", parts=[part], samples=part["samples"], text="")


def join(rows: list[dict], rng: np.random.Generator, level_gap_db: float = LEVEL_GAP_DB) -> Item:
    """Rows in the order given, with silences and level gaps drawn from `rng`."""
    assert len({r["language"] for r in rows}) == len(rows) >= 2, "a joined clip needs parts in different languages"
    lowered = rng.uniform(0.0, level_gap_db, size=len(rows))
    lowered -= lowered.min()                       # the loudest part sits at PART_LEVEL_DB
    parts, at = [], 0
    for index, row in enumerate(rows):
        if index:
            at += int(round(rng.uniform(*GAP_SECONDS) * RATE))
        part = part_of(row)
        part["at"], part["level_db"] = at, PART_LEVEL_DB - float(lowered[index])
        parts.append(part)
        at += part["samples"]
    return Item(id="join:" + "+".join(r["id"] for r in rows), kind="joined", parts=parts, samples=at,
                text=" ".join(r["text"] for r in rows if r["text"]))


def boundaries(row: dict) -> list[tuple[int, float]]:
    """(index of the first word after the boundary, time in seconds from the row's offset) for every
    boundary between two words that both have a time."""
    times = row.get("word_times") or []
    found = []
    for index in range(1, len(times)):
        before, after = times[index - 1], times[index]
        if before is None or after is None:
            continue
        found.append((index, (before[1] + after[0]) / 2.0 if before[1] <= after[0] else after[0]))
    return found


def cut(row: dict, rng: np.random.Generator) -> Item | None:
    """The row cut at random word boundaries: at the start, the end or both. None when the row
    has no boundary that leaves at least MIN_CUT_WORDS words and MIN_CUT_SECONDS seconds."""
    words = row["text"].split()
    marks = boundaries(row)
    if not marks:
        return None
    mode = ("start", "end", "both")[int(rng.integers(3))]
    start_choices = [(0, 0.0)] if mode == "end" else marks
    end_choices = [(len(words), row["duration"])] if mode == "start" else marks
    pairs = [(a, b) for a in start_choices for b in end_choices
             if b[0] - a[0] >= MIN_CUT_WORDS and b[1] - a[1] >= MIN_CUT_SECONDS]
    if not pairs:
        return None
    (first, start), (last, end) = pairs[int(rng.integers(len(pairs)))]
    samples = int(round((end - start) * RATE))
    text = " ".join(words[first:last])
    part = part_of(row, samples=samples, offset=start, text=text)
    return Item(id=f"cut:{row['id']}:{first}-{last}", kind="cut", parts=[part], samples=samples, text=text)


def render(item: Item) -> np.ndarray:
    """The item's clean speech, exactly item.speech_samples long."""
    if len(item.parts) == 1 and item.parts[0]["level_db"] is None:
        part = item.parts[0]
        return read_clip(part["audio"], part["offset"], part["samples"])
    wave = np.zeros(item.speech_samples, dtype=np.float32)
    for part in item.parts:
        piece = read_clip(part["audio"], part["offset"], part["samples"])
        if part["level_db"] is not None:
            piece = piece * gain_for(piece, part["level_db"])
        wave[part["at"] : part["at"] + part["samples"]] = piece
    peak = float(np.max(np.abs(wave))) if len(wave) else 0.0
    return (wave / peak).astype(np.float32) if peak > 1.0 else wave
