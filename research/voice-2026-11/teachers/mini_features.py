#!/usr/bin/env python3
"""Mel features for Fluid Speech Mini's ONNX files, made by NeMo's own Parakeet front end.

Mini's ONNX `frontend.onnx` starts after the mel spectrogram: it takes `input_features`
[1, T, 128]. Its config.json names the front end of parakeet-tdt-0.6b-v3 (128 mels,
n_fft 512, window 400, hop 160, pre-emphasis 0.97), so the features come from v3's
own preprocessor, built from the v3 config the pilot already holds, never from
FluidVoice code. Only the preprocessor is built, not the model.

    source ../train/env.sh
    $TRAIN_PY mini_features.py en_fleurs pink5_en voice5_en

Writes ~/.openramble/voice/teachers/out/fluid-speech-mini-onnx/features/<set>.npz,
one [T, 128] float32 array per clip id.
"""
from __future__ import annotations

import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "train"))
sys.path.append(str(HERE))

import numpy as np  # noqa: E402
import torch  # noqa: E402
from omegaconf import OmegaConf  # noqa: E402

import ultra  # noqa: E402
from common import OUT, clips  # noqa: E402


def preprocessor():
    from nemo.collections.asr.models import EncDecRNNTBPEModel

    cfg = OmegaConf.load(ultra.ROOT / "v3-skeleton" / "model_config.yaml")
    module = EncDecRNNTBPEModel.from_config_dict(cfg.preprocessor)
    module.eval()
    return module


@torch.no_grad()
def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    module = preprocessor()
    folder = OUT / "fluid-speech-mini-onnx" / "features"
    folder.mkdir(parents=True, exist_ok=True)
    for set_name in sys.argv[1:]:
        began = time.perf_counter()
        arrays = {}
        for row in clips(set_name):
            wave = torch.from_numpy(ultra.load_wav(row["path"]))[None]
            feats, length = module(input_signal=wave, length=torch.tensor([wave.shape[1]]))
            arrays[row["id"]] = feats[0, :, : int(length[0])].T.contiguous().numpy().astype(np.float32)
        np.savez(folder / f"{set_name}.npz", **arrays)
        print(f"{set_name}: {len(arrays)} clips, {time.perf_counter() - began:.1f} s", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
