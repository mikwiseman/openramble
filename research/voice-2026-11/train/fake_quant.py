"""Step 8: the engine's 8-bit format, as arithmetic PyTorch can train through.

What the engine does (engine/src/ore_r8.c and ore_model_prepare_r8 at commit
ea1dfdf5, branch claude/engine-notes-m4; ledger E1, K9, E3):

WEIGHTS. Ten matrices in each of the 24 encoder blocks are copied, when the model
opens, into 8-bit numbers with ONE scale per output row:

    scale[i] = max_k |W[i, k]| / 127                      (single precision)
    q[i, k]  = clip(round_half_even(W[i, k] / scale[i]), -127, 127)
    W8[i, k] = scale[i] * q[i, k]

The ten are the matrices the shipped file stores as Q4_K or F16 with a multiple of
256 inputs and of 16 outputs: feed_forward1.linear1/2, feed_forward2.linear1/2,
self_attn.linear_q/k/v/pos, conv.pointwise_conv1/2. That is 240 tensors and 579
million of the model's 627 million values. NOT converted: self_attn.linear_out
(the file stores it as Q8_0, 32 values per scale), the subsampler, the depthwise
convolutions, every norm and bias, the prediction network and the joint.

ACTIVATIONS. The input of each of those products is 8-bit too, with a scale per
frame: max |x| / 127 over a block of columns of that frame, round, clip to 127.
The accurate variant uses blocks of 256 columns (E2: no words lost); the fast one,
the only one that beats NEON, uses one scale for the whole frame (E3: 17 more
errors in 29,586 words).

Training through it is the same arithmetic with a straight-through estimator: the
forward pass uses the 8-bit value, the backward pass treats the rounding as the
identity, so the full-precision weight keeps learning.

    handle = attach(model, activations="frame")   # or "256", or None for weights only
    ...train or evaluate...
    handle["bake"]()      # write the 8-bit weights into the parameters, before export
    handle["detach"]()

One more condition for the file. The engine builds its 8-bit rows from what the
FILE holds, and the shipped file holds 4-bit weights. A model trained here must be
written so the rows come back exactly: E1's converter does it by storing Q8_0
blocks that all carry the row's scale in half precision. `half_scale=True` rounds
the scale to half precision here as well, so training sees the very numbers such a
file reproduces.
"""
from __future__ import annotations

import torch
import torch.nn.functional as F

ENGINE_MATRICES = ("feed_forward1.linear1", "feed_forward1.linear2", "feed_forward2.linear1", "feed_forward2.linear2",
                   "self_attn.linear_q", "self_attn.linear_k", "self_attn.linear_v", "self_attn.linear_pos",
                   "conv.pointwise_conv1", "conv.pointwise_conv2")


def row_quant(weight: torch.Tensor, half_scale: bool = True) -> torch.Tensor:
    """8-bit weights with one scale per output row (dimension 0). Straight-through gradient."""
    flat = weight.detach().flatten(1)
    scale = flat.abs().amax(dim=1, keepdim=True) / 127.0
    if half_scale:
        scale = scale.to(torch.float16).to(weight.dtype)
    inverse = torch.where(scale > 0, 1.0 / scale, torch.zeros_like(scale))
    quantized = (torch.round(flat * inverse).clamp_(-127, 127) * scale).view_as(weight)
    return weight + (quantized - weight).detach()


def act_quant(x: torch.Tensor, frame_dim: int, block: int | None) -> torch.Tensor:
    """8-bit activations with one scale per frame, per `block` columns (None: the whole frame).

    frame_dim is the dimension that holds the columns (the product's inputs).
    """
    moved = x.detach().movedim(frame_dim, -1)
    shape = moved.shape
    if block and shape[-1] % block == 0 and shape[-1] > block:
        moved = moved.reshape(*shape[:-1], shape[-1] // block, block)
    scale = moved.abs().amax(dim=-1, keepdim=True) / 127.0
    inverse = torch.where(scale > 0, 1.0 / scale, torch.zeros_like(scale))
    quantized = (torch.round(moved * inverse).clamp_(-127, 127) * scale).reshape(shape).movedim(-1, frame_dim)
    return x + (quantized - x).detach()


def engine_modules(model):
    for index, layer in enumerate(model.encoder.layers):
        for path in ENGINE_MATRICES:
            module = layer
            for part in path.split("."):
                module = getattr(module, part)
            yield f"encoder.layers.{index}.{path}", module


def attach(model, activations: str | None = None, half_scale: bool = True) -> dict:
    """Route the engine's ten matrices per block through the 8-bit arithmetic."""
    block = {"frame": None, "256": 256}.get(activations) if activations else None
    patched = []
    values = 0
    for name, module in engine_modules(model):
        weight = module.weight
        assert weight.shape[1] % 256 == 0 and weight.shape[0] % 16 == 0, name
        values += weight.numel()
        if isinstance(module, torch.nn.Conv1d):
            assert module.kernel_size == (1,) and module.bias is None, name

            def forward(x, module=module):
                if activations:
                    x = act_quant(x, 1, block)
                return F.conv1d(x, row_quant(module.weight, half_scale), None, module.stride, module.padding)
        else:
            def forward(x, module=module):
                if activations:
                    x = act_quant(x, -1, block)
                return F.linear(x, row_quant(module.weight, half_scale), module.bias)
        module.forward = forward
        patched.append(module)

    def bake():
        with torch.no_grad():
            for module in patched:
                module.weight.copy_(row_quant(module.weight, half_scale))

    def detach():
        for module in patched:
            if "forward" in module.__dict__:
                del module.forward

    return {"layers": len(patched), "values": values, "bake": bake, "detach": detach, "after_step": lambda: None}


def describe(model, half_scale: bool = True) -> dict:
    """How far the 8-bit rows are from the full-precision weights."""
    relative = []
    with torch.no_grad():
        for _, module in engine_modules(model):
            weight = module.weight
            relative.append(float((row_quant(weight, half_scale) - weight).norm() / weight.norm()))
    relative.sort()
    return {"tensors": len(relative), "relative_change_min": relative[0], "relative_change_median": relative[len(relative) // 2],
            "relative_change_max": relative[-1]}
