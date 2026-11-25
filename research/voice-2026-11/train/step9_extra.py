#!/usr/bin/env python3
"""Step 9, two additions that narrow down where inside the encoder the loss happens.

    g  the mel features of the whole clip (one normalization over both languages),
       cut at the middle of the silence, and each half sent through the encoder alone.
       If g is as good as d, sharing the feature normalization is harmless and the
       damage is done by the encoder's layers seeing both languages at once.

    similarity  for the FIRST utterance of each clip, whose frames line up exactly with
       the frames of the same utterance encoded alone: the cosine similarity of the two
       encoder outputs, frame by frame. It says how much the encoder's output for an
       utterance changes because another language follows it.

    $TRAIN_PY step9_extra.py        # after step9_mixed.py; then step9_score.py picks it up
"""
from __future__ import annotations

import json
import time

import torch
import torch.nn.functional as F

import ultra
from step9_mixed import FRAME_SAMPLES, encode_wave

MEL_HOP = 160


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    out = ultra.ROOT / "out" / "step9"
    manifest = [m for m in json.loads((out / "manifest.json").read_text()) if m["silence_seconds"] == 0.5]
    clips = {c["id"]: c for c in ultra.scorecard_inputs("fleurs")}
    text = lambda tokens: ultra.text_of(model, tokens)
    decode = lambda frames: ultra.greedy_tdt(model, frames, "global")
    rows = []
    started = time.perf_counter()
    with torch.no_grad():
        for entry in manifest:
            wave = ultra.load_wav(entry["path"])
            first = ultra.load_wav(clips[entry["first"]]["path"])
            middle = len(first) + int(round(0.5 * ultra.SAMPLE_RATE)) // 2
            feats, feat_len = ultra.features(model, [wave])
            cut = int(round(middle / MEL_HOP))
            halves = []
            for piece in (feats[:, :, :cut], feats[:, :, cut : int(feat_len[0])]):
                length = torch.tensor([piece.shape[2]])
                encoded, encoded_len = ultra.encode(model, piece, length, masking="kestrel")
                halves.append(text(decode(encoded[0, : int(encoded_len[0])])))
            whole = encode_wave(model, wave, "cpu")
            alone = encode_wave(model, first, "cpu")
            # Compare only frames well inside the first utterance: the last ones see the silence.
            frames = max(1, min(alone.shape[0], len(first) // FRAME_SAMPLES) - 2)
            similarity = F.cosine_similarity(whole[:frames], alone[:frames], dim=-1)
            rows.append({"id": entry["id"], "conditions": {"g": {"first": halves[0], "second": halves[1]}},
                         "first_utterance_similarity": {"mean": float(similarity.mean()), "min": float(similarity.min()),
                                                        "frames": frames}})
    (out / "mixed-extra.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print(f"{len(rows)} rows in {out / 'mixed-extra.jsonl'}, {time.perf_counter() - started:.0f} s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
