#!/usr/bin/env python3
"""Check tdt_loss.py against NeMo, and record how NeMo's own TDT losses fail here.

    $TRAIN_PY check_tdt_loss.py

1. Calls NeMo's `tdt` (numba) and `tdt_pytorch` losses as shipped and prints the error
   each one raises on a machine without CUDA.
2. Runs NeMo's TDTLossPytorch reference with its `.cuda()` calls neutralised, and
   compares values and gradients with tdt_loss on random problems of unequal lengths.
3. Finite-difference gradient check of tdt_loss in float64.
4. Times one loss + backward at a realistic size on the CPU, and on MPS if present.

On the rented server, run it once more: with CUDA present step 1 succeeds and the
numba loss becomes a second reference (printed as `numba_cuda_max_abs_diff`).
"""
from __future__ import annotations

import json
import time
from pathlib import Path

import torch

import ultra
from tdt_loss import tdt_loss

DURATIONS = [0, 1, 2, 3, 4]


def random_problem(batch, frames, labels, vocab, seed, dtype=torch.float32):
    generator = torch.Generator().manual_seed(seed)
    logits = torch.randn(batch, frames, labels + 1, vocab + 1 + len(DURATIONS), generator=generator, dtype=dtype) * 2.0
    targets = torch.randint(0, vocab, (batch, labels), generator=generator)
    logit_lengths = torch.randint(max(2, frames // 2), frames + 1, (batch,), generator=generator)
    target_lengths = torch.randint(1, labels + 1, (batch,), generator=generator)
    logit_lengths[0], target_lengths[0] = frames, labels
    return logits, targets, logit_lengths, target_lengths


class cuda_is_identity:
    """NeMo's reference moves its tables to CUDA by name; on this machine, leave them where they are."""

    def __enter__(self):
        self.original = torch.Tensor.cuda
        torch.Tensor.cuda = lambda tensor, *args, **kwargs: tensor

    def __exit__(self, *exc):
        torch.Tensor.cuda = self.original


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    from nemo.collections.asr.losses.rnnt import RNNTLoss
    from nemo.collections.asr.losses.rnnt_pytorch import TDTLossPytorch

    result = {"torch": torch.__version__, "cuda": torch.cuda.is_available()}
    vocab, sigma = 11, 0.02
    logits, targets, logit_lengths, target_lengths = random_problem(3, 9, 5, vocab, seed=1)

    # 1. NeMo's losses exactly as the v3 config builds them.
    for name in ("tdt", "tdt_pytorch"):
        try:
            loss = RNNTLoss(num_classes=vocab, reduction=None, loss_name=name,
                            loss_kwargs={"durations": DURATIONS, "sigma": sigma} | ({"omega": 0.0, "fastemit_lambda": 0.0, "clamp": -1.0} if name == "tdt" else {}))
            value = loss(log_probs=logits, targets=targets, input_lengths=logit_lengths, target_lengths=target_lengths)
            result[f"nemo_{name}"] = "ran: " + str(value.tolist())
        except Exception as error:  # the point of the exercise
            result[f"nemo_{name}"] = f"{type(error).__name__}: {str(error).splitlines()[0][:200]}"
        print(f"NeMo loss_name={name}: {result[f'nemo_{name}']}")

    # 2. Values and gradients against NeMo's reference implementation.
    worst_value = worst_gradient = worst_lean = 0.0
    for seed, (batch, frames, labels) in enumerate([(3, 9, 5), (2, 14, 7), (4, 6, 6), (1, 20, 3), (2, 5, 9)]):
        logits, targets, logit_lengths, target_lengths = random_problem(batch, frames, labels, vocab, seed=10 + seed)
        ours_in = logits.clone().requires_grad_(True)
        ours = tdt_loss(ours_in, targets, logit_lengths, target_lengths, blank=vocab, durations=DURATIONS, sigma=sigma)
        ours.sum().backward()
        theirs_in = logits.clone().requires_grad_(True)
        with cuda_is_identity():
            theirs = TDTLossPytorch(blank=vocab, durations=DURATIONS, reduction="none", sigma=sigma)(
                theirs_in, targets, logit_lengths, target_lengths)
            theirs.sum().backward()
        worst_value = max(worst_value, float((ours - theirs).abs().max()))
        worst_gradient = max(worst_gradient, float((ours_in.grad - theirs_in.grad).abs().max()))
        plain_in = logits.clone().requires_grad_(True)
        tdt_loss(plain_in, targets, logit_lengths, target_lengths, blank=vocab, durations=DURATIONS, sigma=sigma,
                 lean=False).sum().backward()
        worst_lean = max(worst_lean, float((ours_in.grad - plain_in.grad).abs().max()))
        print(f"  B={batch} T={frames} U={labels}: ours {[round(x, 4) for x in ours.tolist()]}  NeMo {[round(x, 4) for x in theirs.tolist()]}")
    result["reference_max_abs_value_diff"] = worst_value
    result["reference_max_abs_gradient_diff"] = worst_gradient
    result["hand_written_backward_against_autograd_max_abs_diff"] = worst_lean
    print(f"hand-written backward against plain autograd: largest gradient difference {worst_lean:.2e}")
    print(f"against NeMo's TDTLossPytorch: largest value difference {worst_value:.2e}, largest gradient difference {worst_gradient:.2e}")

    if torch.cuda.is_available():
        logits, targets, logit_lengths, target_lengths = random_problem(3, 9, 5, vocab, seed=1)
        numba = RNNTLoss(num_classes=vocab, reduction=None, loss_name="tdt",
                         loss_kwargs={"durations": DURATIONS, "sigma": sigma, "omega": 0.0, "fastemit_lambda": 0.0, "clamp": -1.0})
        theirs = numba(log_probs=logits.cuda(), targets=targets.cuda(), input_lengths=logit_lengths.cuda(),
                       target_lengths=target_lengths.cuda())
        ours = tdt_loss(logits.cuda(), targets.cuda(), logit_lengths, target_lengths, blank=vocab, durations=DURATIONS, sigma=sigma)
        result["numba_cuda_max_abs_diff"] = float((ours - theirs).abs().max())
        print(f"against NeMo's numba CUDA loss: {result['numba_cuda_max_abs_diff']:.2e}")

    # 3. Finite differences.
    logits, targets, logit_lengths, target_lengths = random_problem(2, 5, 3, 4, seed=3, dtype=torch.float64)
    logits.requires_grad_(True)
    result["gradcheck"] = bool(torch.autograd.gradcheck(
        lambda x: tdt_loss(x, targets, logit_lengths, target_lengths, blank=4, durations=DURATIONS, sigma=sigma), (logits,),
        eps=1e-6, atol=1e-5))
    print(f"finite-difference gradient check: {result['gradcheck']}")

    # 4. Speed at the model's real size: 8193 token scores and 5 durations.
    devices = ["cpu"] + (["mps"] if torch.backends.mps.is_available() else []) + (["cuda"] if torch.cuda.is_available() else [])
    for device in devices:
        logits, targets, logit_lengths, target_lengths = random_problem(4, 150, 50, 8192, seed=5)
        logits = logits.to(device).requires_grad_(True)
        for lean in (True, False):
            timings = []
            for _ in range(3):
                logits.grad = None
                started = time.perf_counter()
                loss = tdt_loss(logits, targets.to(device), logit_lengths, target_lengths, blank=8192, durations=DURATIONS,
                                sigma=sigma, lean=lean)
                (loss.sum() / target_lengths.sum()).backward()
                if device == "mps":
                    torch.mps.synchronize()
                timings.append(time.perf_counter() - started)
            name = "hand-written backward" if lean else "plain autograd"
            result[f"seconds_loss_and_backward_{device}_{'lean' if lean else 'autograd'}"] = min(timings)
            print(f"loss + backward, B=4 T=150 U=50 V=8193 on {device}, {name}: {min(timings):.3f} s "
                  f"(logits {logits.numel() * 4 / 1e9:.2f} GB)")

    path = Path(__file__).resolve().parent / "results" / "check_tdt_loss.json"
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(result, indent=1) + "\n")
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
