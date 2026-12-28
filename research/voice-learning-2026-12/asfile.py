"""asfile.py NUMBERS.pt OUT: what across.py kept of a way with scale and shift (32 blocks) as OUT/s1.f16, s2.f16, ..., one a training, as ../daily-teach/fold.py puts them into the app's file:

    fold.py MODEL.gguf OUT.gguf 1 OUT/s1.f16 OUT/s2.f16 OUT/s3.f16
"""
import sys
from pathlib import Path

import torch

AT = ["encoder.pre_encode.out"] + [f"encoder.layers.{i}.norm_out" for i in range(31)]


def main(numbers, out):
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    for s, one in enumerate(torch.load(numbers, weights_only=True), 1):
        assert not one["low"] and not one["head"] and list(one["fold"]) == AT, "only scale and shift of all 32 blocks fit into this file"
        x = torch.stack([one["fold"][n] for n in AT])
        assert x.shape == (32, 2, 1024) and x.dtype == torch.half and bool(torch.isfinite(x).all())
        (out / f"s{s}.f16").write_bytes(x.numpy().astype("<f2").tobytes())
    print(s, "trainings")


if __name__ == "__main__":
    main(*sys.argv[1:])
