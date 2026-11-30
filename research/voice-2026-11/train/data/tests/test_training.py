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


# ----- an empty label: an item without a speaker -----

import tdt_loss  # noqa: E402

DURATIONS = [0, 1, 2, 3, 4]


def written_nothing(logits, frames: int, blank: int, sigma: float) -> float:
    """The loss of an empty label written out: only blank arcs, one sum over the frames."""
    tokens = torch.log_softmax(logits[:, 0, : -len(DURATIONS)].double(), dim=-1)[:, blank] - sigma
    spans = torch.log_softmax(logits[:, 0, -len(DURATIONS) :].double(), dim=-1)
    alpha = [torch.tensor(0.0, dtype=torch.float64)]
    for t in range(1, frames + 1):
        alpha.append(torch.logsumexp(torch.stack([alpha[t - d] + tokens[t - d] + spans[t - d, i]
                                                  for i, d in enumerate(DURATIONS) if 1 <= d <= t]), dim=0))
    return float(-alpha[frames])


@pytest.mark.parametrize("columns", [0, 1, 3])
def test_an_empty_label_costs_what_writing_nothing_costs(columns):
    torch.manual_seed(columns)
    vocabulary, frames = 12, 9
    logits = torch.randn(3, frames, columns + 1, vocabulary + 1 + len(DURATIONS), requires_grad=True)
    targets = torch.randint(0, vocabulary, (3, columns))
    lengths, empty = torch.tensor([9, 6, 1]), torch.zeros(3, dtype=torch.long)
    loss = tdt_loss.tdt_loss(logits, targets, lengths, empty, blank=vocabulary, durations=DURATIONS, sigma=0.02)
    assert torch.isfinite(loss).all()
    for row in range(3):
        assert float(loss[row].detach()) == pytest.approx(written_nothing(logits[row].detach(), int(lengths[row]), vocabulary, 0.02), rel=1e-5)
    (gradient,) = torch.autograd.grad(loss.sum(), logits)
    assert torch.isfinite(gradient).all() and float(gradient.abs().sum()) > 0
    assert float(gradient[1, 6:].abs().sum()) == 0 and float(gradient[:, :, 1:].abs().sum()) == 0   # only the frames heard, only the first row
    plain = tdt_loss.tdt_loss(logits, targets, lengths, empty, blank=vocabulary, durations=DURATIONS, sigma=0.02, lean=False)
    (reference,) = torch.autograd.grad(plain.sum(), logits)
    assert torch.allclose(gradient, reference, atol=1e-6)


def test_an_empty_label_beside_a_spoken_one_changes_neither():
    torch.manual_seed(7)
    vocabulary, frames = 12, 8
    logits = torch.randn(3, frames, 4, vocabulary + 1 + len(DURATIONS))
    targets = torch.tensor([[0, 0, 0], [3, 5, 7], [0, 0, 0]])
    lengths, labels = torch.tensor([8, 8, 5]), torch.tensor([0, 3, 0])
    together = tdt_loss.tdt_loss(logits, targets, lengths, labels, blank=vocabulary, durations=DURATIONS)
    alone = tdt_loss.tdt_loss(logits[1:2], targets[1:2], lengths[1:2], labels[1:2], blank=vocabulary, durations=DURATIONS)
    assert float(together[1]) == pytest.approx(float(alone[0]), rel=1e-6)
    for row in (0, 2):
        assert float(together[row]) == pytest.approx(written_nothing(logits[row], int(lengths[row]), vocabulary, 0.0), rel=1e-5)


class TinyTransducer(torch.nn.Module):
    """The parts train.transducer_loss touches, with twelve pieces."""

    class Prediction(torch.nn.Module):
        blank_idx = 12

        def __init__(self):
            super().__init__()
            self.embed = torch.nn.Embedding(13, 6)

        def forward(self, targets, target_length):
            start = torch.full((targets.shape[0], 1), self.blank_idx, dtype=torch.long)
            return self.embed(torch.cat([start, targets], dim=1)).transpose(1, 2), target_length, None

    def __init__(self):
        super().__init__()
        self.decoder = self.Prediction()
        self.joint = torch.nn.Module()
        self.joint.enc, self.joint.pred = torch.nn.Linear(5, 8), torch.nn.Linear(6, 8)
        self.joint.joint_net = torch.nn.Sequential(torch.nn.ReLU(), torch.nn.Linear(8, 12 + 1 + 5))


@pytest.mark.parametrize("labels", [[0, 0], [0, 3]])
def test_a_batch_with_empty_labels_has_a_finite_loss_and_a_gradient(labels):
    torch.manual_seed(1)
    model = TinyTransducer()
    encoded = torch.randn(2, 7, 5, requires_grad=True)
    targets = torch.tensor([[0, 0, 0], [4, 2, 9]])                      # the loader pads an empty label with zeros
    loss, each = train.transducer_loss(model, encoded, torch.tensor([7, 5]), targets, torch.tensor(labels))
    assert torch.isfinite(loss) and torch.isfinite(each).all()
    assert float(loss) == pytest.approx(float(each.sum()) / max(1, sum(labels)))   # by the label tokens, or by 1 without any
    loss.backward()
    for values in (encoded.grad, model.joint.enc.weight.grad, model.joint.joint_net[1].weight.grad, model.decoder.embed.weight.grad):
        assert torch.isfinite(values).all() and float(values.abs().sum()) > 0
    assert float(encoded.grad[0].abs().sum()) > 0                       # the item without a speaker teaches the encoder too


def test_the_loss_of_writing_nothing_reaches_only_the_rows_without_a_speaker():
    """What distillation adds with --empty-loss-weight: the transducer loss on those rows alone."""
    torch.manual_seed(2)
    model = TinyTransducer()
    encoded = torch.randn(4, 7, 5, requires_grad=True)
    lengths = torch.tensor([7, 5, 6, 7])
    each = train.empty_label_loss(model, encoded, lengths, [1, 3])
    assert each.shape == (2,) and torch.isfinite(each).all()
    padded = torch.zeros(4, 1, dtype=torch.long)
    _, whole = train.transducer_loss(model, encoded, lengths, padded, torch.zeros(4, dtype=torch.long))
    assert torch.allclose(each, whole[[1, 3]])                           # the same numbers as an empty label in a batch
    each.sum().backward()
    assert float(encoded.grad[[0, 2]].abs().sum()) == 0 and float(encoded.grad[[1, 3]].abs().sum()) > 0
    assert float(encoded.grad[1, 5:].abs().sum()) == 0                    # and only the frames that row has
    assert float(model.joint.enc.weight.grad.abs().sum()) > 0             # a head that trains gets a gradient


def test_a_fixed_head_passes_the_loss_of_writing_nothing_on_to_the_encoder():
    torch.manual_seed(3)
    model = TinyTransducer().requires_grad_(False)                       # distillation's head: Ultra's, fixed
    encoded = torch.randn(2, 6, 5, requires_grad=True)
    train.empty_label_loss(model, encoded, torch.tensor([6, 6]), [0]).sum().backward()
    assert float(encoded.grad[0].abs().sum()) > 0 and all(p.grad is None for p in model.parameters())
