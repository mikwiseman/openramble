#!/usr/bin/env python3
"""Step 9, the control: is it the second LANGUAGE, or just a second RECORDING?

The mixed clips join two different recordings, so the whole clip shares one feature
normalization across two speakers and two microphones. To tell that apart from the
language itself, the same construction is repeated with both utterances in ONE
language: 20 English + English clips and 20 Russian + Russian clips, 0.5 s of digital
silence between, from the same 80 utterances as the mixed clips (utterance i joined
with utterance i + 20 of its language).

    a  whole clip, one encoder pass, one decode
    d  each utterance alone
    g  the whole clip's features, cut at the silence, each half through the encoder alone

    $TRAIN_PY step9_control.py
    uv run --quiet --with jiwer==4.0.0 python step9_score.py --rows $TRAIN_ROOT/out/step9/control.jsonl \
        --out results/step9_control.json
"""
from __future__ import annotations

import json
import time

import numpy as np
import soundfile as sf
import torch

import ultra
from step9_mixed import FRAME_SAMPLES, LONGEST_SOURCE, encode_wave, join

MEL_HOP = 160


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    clips = ultra.scorecard_inputs("fleurs")
    text = lambda tokens: ultra.text_of(model, tokens)
    decode = lambda frames, **kw: ultra.greedy_tdt(model, frames, "global", **kw)
    out = ultra.ROOT / "out" / "step9"
    rows = []
    started = time.perf_counter()
    with torch.no_grad():
        for language in ("en", "ru"):
            pool = sorted((c for c in clips if c["language"] == language and c["duration_seconds"] <= LONGEST_SOURCE),
                          key=lambda c: c["rank"])[:40]
            for i in range(20):
                first, second = pool[i], pool[i + 20]
                pcm = [sf.read(c["path"], dtype="int16")[0] for c in (first, second)]
                wave = join(pcm[0], pcm[1], 0.5).astype(np.float32) / 32768.0
                assert len(wave) / ultra.SAMPLE_RATE < 30.0
                frames = encode_wave(model, wave, "cpu")
                middle = len(pcm[0]) + int(round(0.5 * ultra.SAMPLE_RATE)) // 2
                split = int(round(middle / FRAME_SAMPLES))
                tokens, times, _ = decode(frames, with_times=True)
                conditions = {"a": {"first": text([k for k, t in zip(tokens, times) if t < split]),
                                    "second": text([k for k, t in zip(tokens, times) if t >= split])}}
                alone = [encode_wave(model, p.astype(np.float32) / 32768.0, "cpu") for p in pcm]
                conditions["d"] = {"first": text(decode(alone[0])), "second": text(decode(alone[1]))}
                feats, feat_len = ultra.features(model, [wave])
                cut = int(round(middle / MEL_HOP))
                halves = []
                for piece in (feats[:, :, :cut], feats[:, :, cut : int(feat_len[0])]):
                    encoded, encoded_len = ultra.encode(model, piece, torch.tensor([piece.shape[2]]), masking="kestrel")
                    halves.append(text(decode(encoded[0, : int(encoded_len[0])])))
                conditions["g"] = {"first": halves[0], "second": halves[1]}
                # The scorer keys its two columns by language; here both halves share one, so the
                # first utterance is filed under "ru" and the second under "en" just to keep them apart.
                rows.append({"id": f"{language}_{language}-{i:02d}", "order": f"{language}+{language}", "silence_seconds": 0.5,
                             "first": first["id"], "second": second["id"], "first_language": "ru", "second_language": "en",
                             "conditions": conditions})
    (out / "control.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print(f"{len(rows)} rows in {out / 'control.jsonl'}, {time.perf_counter() - started:.0f} s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
