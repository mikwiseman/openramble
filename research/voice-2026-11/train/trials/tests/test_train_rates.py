"""train.py --head-lr-mult with --extend-vocab: the higher rate is for the new Hebrew rows alone.

    uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest trials/tests/test_train_rates.py -q -p no:cacheprovider
"""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent.parent))

torch = pytest.importorskip("torch")
import train  # noqa: E402

NEW = (4, 7)            # rows 4, 5 and 6 are new, as the Hebrew pieces are; row 7 is the blank, moved from its old place


class Tiny(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder = torch.nn.Linear(3, 3)
        self.decoder = torch.nn.ModuleDict({"embed": torch.nn.Embedding(8, 3), "lstm": torch.nn.Linear(3, 3)})
        self.joint = torch.nn.Linear(3, 8)


def stepped(mult: float, rows: bool, optimizer_name: str = "adamw") -> dict:
    """One step from the same start with the same gradients; what every value moved by."""
    torch.manual_seed(7)
    model = Tiny()
    row_tensors = [model.decoder["embed"].weight, model.joint.weight, model.joint.bias] if rows else None
    groups = train.parameter_groups(model, 1e-3, mult, row_tensors)
    optimizer = torch.optim.AdamW(groups, lr=1e-3, betas=(0.9, 0.98), weight_decay=1e-3) if optimizer_name == "adamw" else torch.optim.SGD(groups, lr=1e-3)
    start = {name: value.detach().clone() for name, value in model.named_parameters()}
    torch.manual_seed(11)
    for value in model.parameters():
        value.grad = torch.randn_like(value)
    saved = train.before_step(row_tensors)
    optimizer.step()
    train.slow_old_rows(row_tensors, saved, NEW, mult)
    return {name: value.detach() - start[name] for name, value in model.named_parameters()}, [group["name"] for group in groups]


@pytest.mark.parametrize("optimizer_name", ["adamw", "sgd"])
def test_the_old_rows_move_at_the_base_rate_and_the_new_rows_at_ten_times_it(optimizer_name):
    base, _ = stepped(1.0, rows=False, optimizer_name=optimizer_name)
    moved, names = stepped(10.0, rows=True, optimizer_name=optimizer_name)
    assert names == ["encoder", "head", "new rows"]
    old = [0, 1, 2, 3, 7]
    for name in ("decoder.embed.weight", "joint.weight", "joint.bias"):
        assert torch.allclose(moved[name][old], base[name][old], rtol=1e-3, atol=1e-6), name            # the base rate
        assert torch.allclose(moved[name][NEW[0]:NEW[1]], 10 * base[name][NEW[0]:NEW[1]], rtol=1e-3, atol=1e-6), name
        assert float(base[name][old].abs().max()) > 1e-4                                                 # they did move
        assert not torch.allclose(moved[name][old], 10 * base[name][old], rtol=1e-1, atol=1e-6)         # and not at ten times the rate
    # the rest of the prediction network and the joint, and the encoder, move at the base rate too
    for name in ("decoder.lstm.weight", "encoder.weight"):
        assert torch.allclose(moved[name], base[name], rtol=1e-3, atol=1e-6), name


def test_without_new_rows_the_whole_head_keeps_its_rate():
    base, _ = stepped(1.0, rows=False)
    moved, names = stepped(10.0, rows=False)
    assert names == ["encoder", "head"]
    assert torch.allclose(moved["decoder.lstm.weight"], 10 * base["decoder.lstm.weight"], rtol=1e-3, atol=1e-6)
    assert torch.allclose(moved["encoder.weight"], base["encoder.weight"], rtol=1e-3, atol=1e-6)
