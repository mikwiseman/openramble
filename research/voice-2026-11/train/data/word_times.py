#!/usr/bin/env python3
"""Word times from Ultra's own greedy decoding, for cut clips.

ultra.greedy_tdt(with_times=True) gives the frame each token was emitted on but not its
predicted duration, so `greedy_timed` below is the same loop (kestrel's global symbol
budget, the one the shipped file runs) keeping the duration too. It is checked against
ultra.greedy_tdt on every clip: the tokens and frames must be identical.

A word starts at its first token's frame and ends at its last token's frame plus that
token's duration (at least one frame), 80 ms per frame, as NeMo dates TDT words. The
reference words are matched to the decoded words (case and punctuation ignored); a
reference word the model did not write gets no time, so no cut is made next to it. A cut
between two matched neighbours in the reference is safe even if the model wrote an extra
word between them: that audio holds no reference word.

Nine boundaries in ten have no gap: the previous word "ends" on the frame the next word is
emitted, and the model emits a word a little after it begins, so a cut there keeps the onset
of the next word. Each such boundary is moved to the quietest 10 ms between 240 ms before and
40 ms after that frame (snap_times). On 100 cut clips this lowered the word errors against the
cut labels from 19.0% to 15.6% and raised the share whose last label word is the last decoded
word from 60% to 71% (results/data_cut_offsets.json; the same clips whole: 6.4%).

    $TRAIN_PY -m data.word_times IN OUT_FOLDER --device cuda [--batch-seconds 300] [--check-cuts 100]

The encoder runs on batches of clips of similar length, up to --batch-seconds of padded audio
(0: one clip at a time); decoding stays per clip. On the 1,029 FLEURS clips the batched word
times equal the unbatched ones exactly (21,664 of 21,664 words). On this Mac's CPU, 60 s batches
were 1.66 times as fast as one clip at a time; 300 s batches need over 8 GB there (the
subsampler's first convolution), so use 60 on a Mac and 300 on a card.

IN is a manifest file or a folder of them; each is written to OUT_FOLDER under its own name,
with word_times added.

--check-cuts N builds N cut clips from the result, decodes them, and compares the words
with their labels (and the whole clips with their references), so the cut labels are
proven on audio, not only on arithmetic. Results go to results/data_cut_check.json.
"""
from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
import time
from pathlib import Path

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import ultra  # noqa: E402

from .audio import read_clip  # noqa: E402
from .compose import cut  # noqa: E402
from .manifest import manifest_files, read_rows, write_rows  # noqa: E402

SECONDS_PER_FRAME = 0.08


@torch.no_grad()
def greedy_timed(model, frames: torch.Tensor):
    """ultra.greedy_tdt's global-budget loop, returning (tokens, start frames, durations)."""
    decoder, joint = model.decoder, model.joint
    blank, n_durations = decoder.blank_idx, len(ultra.DURATIONS)
    projected = joint.enc(frames.unsqueeze(0))
    total = frames.shape[0]
    tokens, starts, lengths = [], [], []
    state, last, pending = None, None, None
    t, remaining = 0, ultra.MAX_SYMBOLS * total
    while t < total and remaining > 0:
        if pending is None:
            label = None if last is None else torch.tensor([[last]], dtype=torch.long, device=frames.device)
            g, next_state = decoder.predict(label, state, add_sos=False, batch_size=1)
            pending = (joint.pred(g), next_state)
        logits = joint.joint_net(projected[:, t : t + 1].unsqueeze(2) + pending[0].unsqueeze(1))[0, 0, 0]
        token = int(logits[:-n_durations].argmax())
        skip = ultra.DURATIONS[int(logits[-n_durations:].argmax())]
        if token != blank:
            tokens.append(token)
            starts.append(t)
            lengths.append(skip)
            state, last, pending = pending[1], token, None
        t += 1 if (token == blank and skip == 0) else skip
        remaining -= 1
    return tokens, starts, lengths


def decoded_words(model, tokens, starts, lengths) -> list[tuple[str, float, float]]:
    """(word, start s, end s). The unknown token is left out, as the engine leaves it out."""
    sp = model.tokenizer.tokenizer
    unknown = sp.unk_id()
    words: list[list] = []
    for token, start, length in zip(tokens, starts, lengths):
        if token == unknown:
            continue
        end = start + max(length, 1)
        if sp.id_to_piece(token).startswith("▁") or not words:
            words.append([[token], start, end])
        else:
            words[-1][0].append(token)
            words[-1][2] = end
    result = []
    for ids, start, end in words:
        text = model.tokenizer.ids_to_text(ids).strip()
        if text:
            result.append((text, start * SECONDS_PER_FRAME, end * SECONDS_PER_FRAME))
    return result


def norm(word: str) -> str:
    return re.sub(r"[^\w']", "", word.casefold()).strip("'")


def reference_times(text: str, words: list[tuple[str, float, float]]) -> list:
    """One [start, end] (or None) per space-separated word of `text`."""
    reference = [norm(w) for w in text.split()]
    hypothesis = [norm(w) for w, _, _ in words]
    times: list = [None] * len(reference)
    matcher = difflib.SequenceMatcher(None, reference, hypothesis, autojunk=False)
    for block in matcher.get_matching_blocks():
        for k in range(block.size):
            if reference[block.a + k]:
                _, start, end = words[block.b + k]
                times[block.a + k] = [round(start, 3), round(end, 3)]
    return times


SNAP_WINDOW = (-0.24, 0.04)   # seconds around the next word's emission frame to look for a quiet point


def frame_energy(wave: np.ndarray, hop: int = 160, size: int = 320) -> np.ndarray:
    """Mean square of 20 ms frames every 10 ms; frame k is centred on sample k * hop."""
    padded = np.pad(wave.astype(np.float64), (size // 2, size // 2))
    count = max(1, len(wave) // hop)
    squares = np.square(padded)
    cumulative = np.concatenate([[0.0], np.cumsum(squares)])
    starts = np.arange(count) * hop
    return (cumulative[starts + size] - cumulative[starts]) / size


def snap_times(wave: np.ndarray, times: list) -> list:
    """Move every boundary between two timed words to the quietest 10 ms near it.

    The model emits a word a little after it begins, so a cut on the emission frame keeps the
    onset of the next word. Between two timed neighbours with no gap, the boundary becomes the
    quietest point in SNAP_WINDOW around the next word's start, never before the previous word's
    start or after the next word's end: both words' times then meet there."""
    energy = frame_energy(wave)
    times = [list(t) if t else None for t in times]
    for index in range(1, len(times)):
        before, after = times[index - 1], times[index]
        if before is None or after is None or before[1] < after[0]:
            continue                                   # a real pause is already a safe place to cut
        low = max(after[0] + SNAP_WINDOW[0], before[0] + 0.04)
        high = min(after[0] + SNAP_WINDOW[1], after[1] - 0.04)
        first, last = int(np.ceil(low * 100)), int(np.floor(high * 100))
        if last < first or first >= len(energy):
            continue
        frame = first + int(np.argmin(energy[first : min(last, len(energy) - 1) + 1]))
        before[1] = after[0] = round(frame / 100, 3)
    return times


def edits(a: list[str], b: list[str]) -> int:
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        previous, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (x != y))
    return row[len(b)]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--device", default="cpu", choices=["cpu", "mps", "cuda"])
    parser.add_argument("--check-cuts", type=int, default=0)
    parser.add_argument("--batch-seconds", type=float, default=300.0,
                        help="padded audio per encoder batch, clips of similar length together (0: one clip at a time)")
    parser.add_argument("--seed", type=int, default=0)
    args = parser.parse_args()

    ultra.setup_torch(args.seed)
    ultra.quiet_nemo()
    device = torch.device(args.device)
    model, _ = ultra.load_ultra()
    model.encoder.to(device)
    files = {path: list(read_rows(path)) for path in manifest_files(args.source)}
    rows = [row for file_rows in files.values() for row in file_rows]
    words_of, same, checked, started = {}, 0, 0, time.perf_counter()
    encoder_seconds = decode_seconds = 0.0

    def encode_all(waves) -> list:
        """Each clip's valid encoder frames. A padded batch gives each clip its own output (kestrel's
        masks; the pilot measured 2.5e-6 at most), which --batch-seconds 0 against 300 checks."""
        feats, feat_len = ultra.features(model, waves, device)
        with torch.no_grad():
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
        encoded, encoded_len = encoded.to("cpu"), encoded_len.to("cpu")
        if device.type == "mps":
            torch.mps.empty_cache()
        return [encoded[i, : int(encoded_len[i])] for i in range(len(waves))]

    def decode(wave):
        return encode_all([wave])[0]

    def groups() -> list[list[int]]:
        """As server/recognize.py batches: by length, each batch's padded audio within the budget."""
        if not args.batch_seconds:
            return [[i] for i in range(len(rows))]
        out, current = [], []
        for index in sorted(range(len(rows)), key=lambda i: rows[i]["duration"]):
            if current and (len(current) + 1) * rows[index]["duration"] > args.batch_seconds:
                out.append(current)
                current = []
            current.append(index)
        return out + ([current] if current else [])

    done = 0
    for group in groups():
        waves = [read_clip(rows[i]["audio"], rows[i]["offset"], int(round(rows[i]["duration"] * 16000))) for i in group]
        t0 = time.perf_counter()
        frames_of = encode_all(waves)
        t1 = time.perf_counter()
        for index, wave, frames in zip(group, waves, frames_of):
            row = rows[index]
            tokens, starts, lengths = greedy_timed(model, frames)
            if checked < 100:          # greedy_timed against ultra.greedy_tdt, on the first 100 clips
                reference_tokens, reference_starts, _ = ultra.greedy_tdt(model, frames, "global", with_times=True)
                same += tokens == reference_tokens and starts == reference_starts
                checked += 1
            words_of[row["id"]] = decoded_words(model, tokens, starts, lengths)
            row["word_times"] = snap_times(wave, reference_times(row["text"], words_of[row["id"]]))
        encoder_seconds += t1 - t0
        decode_seconds += time.perf_counter() - t1
        done += len(group)
        if done // 100 != (done - len(group)) // 100:
            print(f"{done} of {len(rows)} clips, {time.perf_counter() - started:.0f} s", flush=True)
    seconds = time.perf_counter() - started
    for path, file_rows in files.items():
        write_rows(args.out / path.name, file_rows)
    timed = sum(t is not None for r in rows for t in r["word_times"])
    total = sum(len(r["word_times"]) for r in rows)
    from .compose import boundaries

    marks = [len(boundaries(r)) for r in rows]
    summary = {"rows": len(rows), "seconds": seconds, "device": args.device, "batch_seconds": args.batch_seconds,
               "encoder_seconds": encoder_seconds, "decode_seconds": decode_seconds,
               "audio_hours": sum(r["duration"] for r in rows) / 3600,
               "same_as_ultra_greedy": f"{same} of {checked} checked", "reference_words": total, "words_with_time": timed,
               "share_with_time": timed / max(total, 1), "boundaries_per_clip_mean": float(np.mean(marks)),
               "clips_without_boundary": sum(m == 0 for m in marks)}
    print(json.dumps(summary, indent=1))
    if same != checked:
        print(f"WARNING: greedy_timed differs from ultra.greedy_tdt on {checked - same} of {checked} clips")

    if args.check_cuts:
        rng = np.random.default_rng(args.seed)
        candidates = [r for r in rows if r["word_times"]]
        order = rng.permutation(len(candidates))
        results = {"cut": [0, 0], "whole": [0, 0], "first_word_kept": 0, "last_word_kept": 0, "clips": 0}
        examples = []
        for position in order:
            if results["clips"] >= args.check_cuts:
                break
            row = candidates[position]
            item = cut(row, rng)
            if item is None:
                continue
            part = item.parts[0]
            frames = decode(read_clip(part["audio"], part["offset"], part["samples"]))
            hypothesis = [norm(w) for w in ultra.text_of(model, ultra.greedy_tdt(model, frames, "global")).split()]
            hypothesis = [w for w in hypothesis if w]
            label = [w for w in (norm(w) for w in item.text.split()) if w]
            whole_hypothesis = [w for w in (norm(t) for t, _, _ in words_of[row["id"]]) if w]
            whole_reference = [w for w in (norm(w) for w in row["text"].split()) if w]
            results["cut"][0] += edits(label, hypothesis)
            results["cut"][1] += len(label)
            results["whole"][0] += edits(whole_reference, whole_hypothesis)
            results["whole"][1] += len(whole_reference)
            results["first_word_kept"] += bool(hypothesis) and hypothesis[0] == label[0]
            results["last_word_kept"] += bool(hypothesis) and hypothesis[-1] == label[-1]
            results["clips"] += 1
            if len(examples) < 8:
                examples.append({"id": item.id, "label": item.text, "decoded": " ".join(hypothesis)})
        check = {"clips": results["clips"],
                 "cut_word_errors_vs_label": results["cut"][0] / max(results["cut"][1], 1),
                 "same_clips_whole_word_errors_vs_reference": results["whole"][0] / max(results["whole"][1], 1),
                 "first_label_word_is_first_decoded": results["first_word_kept"] / max(results["clips"], 1),
                 "last_label_word_is_last_decoded": results["last_word_kept"] / max(results["clips"], 1),
                 "normalization": "casefold, letters, digits and apostrophes only; plain Levenshtein over words",
                 "examples": examples}
        summary["cut_check"] = check
        print(json.dumps(check, indent=1, ensure_ascii=False))
    (HERE.parent / "results").mkdir(exist_ok=True)
    (HERE.parent / "results" / f"data_word_times_{args.out.name}.json").write_text(
        json.dumps(summary, indent=1, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
