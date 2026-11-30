"""train.py's learning-rate schedule and parameter groups."""
import math

import pytest
import torch

import train


def test_warmup_rises_linearly_from_zero():
    factors = [train.lr_factor(step, 100, 10, "cosine", 0.1) for step in range(10)]
    assert factors == pytest.approx([(s + 1) / 10 for s in range(10)])


@pytest.mark.parametrize("schedule", ["cosine", "linear"])
def test_decay_ends_at_the_floor_and_never_rises(schedule):
    factors = [train.lr_factor(step, 1000, 50, schedule, 0.05) for step in range(1000)]
    assert factors[49] == 1.0 and factors[50] == pytest.approx(1.0)
    assert factors[-1] == pytest.approx(0.05)
    assert all(b <= a + 1e-12 for a, b in zip(factors[49:], factors[50:]))


def test_cosine_is_half_way_in_the_middle():
    assert train.lr_factor(500, 1001, 0, "cosine", 0.0) == pytest.approx(0.5)
    assert train.lr_factor(500, 1001, 0, "linear", 0.2) == pytest.approx(0.6)


def test_constant_after_warmup():
    assert [train.lr_factor(s, 10, 2, "constant", 0.0) for s in range(5)] == [0.5, 1.0, 1.0, 1.0, 1.0]


class Tiny(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder, self.decoder, self.joint = (torch.nn.Linear(4, 4) for _ in range(3))
        self.encoder.bias.requires_grad_(False)


def test_head_groups_train_at_a_multiple_and_keep_it_through_a_resume():
    model = Tiny()
    groups = train.parameter_groups(model, 1e-5, 10.0)
    assert [g["name"] for g in groups] == ["encoder", "head"]
    assert len(groups[0]["params"]) == 1 and len(groups[1]["params"]) == 4          # frozen values stay out
    optimizer = torch.optim.AdamW(groups, lr=1e-5)
    for group in optimizer.param_groups:
        group["lr"] = group["peak_lr"] * train.lr_factor(3, 100, 10, "cosine", 0.0)
    assert optimizer.param_groups[1]["lr"] / optimizer.param_groups[0]["lr"] == pytest.approx(10.0)
    loss = sum(p.sum() for p in model.parameters())
    loss.backward()
    optimizer.step()
    again = torch.optim.AdamW(train.parameter_groups(Tiny(), 1e-5, 10.0), lr=1e-5)
    again.load_state_dict(optimizer.state_dict())
    assert [g["peak_lr"] for g in again.param_groups] == pytest.approx([1e-5, 1e-4])
    assert math.isclose(again.param_groups[0]["lr"], optimizer.param_groups[0]["lr"])
