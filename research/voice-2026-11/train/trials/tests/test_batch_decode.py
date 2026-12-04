"""Tests for vectorized batched greedy TDT decoding (ultra.greedy_tdt_batch)."""
from __future__ import annotations

import sys
from pathlib import Path

import torch

TRAIN = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TRAIN))

import ultra  # noqa: E402


class _FakeDecoder(torch.nn.Module):
    def __init__(self, vocab: int, hidden: int):
        super().__init__()
        self.blank_idx = vocab
        self.hidden = hidden
        self.embed = torch.nn.Embedding(vocab + 1, hidden)
        self.rnn = torch.nn.LSTM(hidden, hidden, num_layers=2)

    def predict(self, y=None, state=None, add_sos: bool = False, batch_size: int | None = None):
        dev = self.embed.weight.device
        if y is None:
            b = 1 if batch_size is None else batch_size
            inp = torch.zeros(b, 1, self.hidden, device=dev)
        else:
            inp = self.embed(y)
        out, hid = self.rnn(inp.transpose(0, 1), state)
        return out.transpose(0, 1), hid


class _FakeJoint(torch.nn.Module):
    def __init__(self, d_model: int, hidden: int, vocab: int, n_dur: int):
        super().__init__()
        self.enc = torch.nn.Linear(d_model, hidden)
        self.pred = torch.nn.Linear(hidden, hidden)
        self.joint_net = torch.nn.Sequential(
            torch.nn.ReLU(),
            torch.nn.Linear(hidden, vocab + 1 + n_dur),
        )


class _FakeModel(torch.nn.Module):
    def __init__(self, d_model: int = 16, hidden: int = 12, vocab: int = 20):
        super().__init__()
        self.decoder = _FakeDecoder(vocab, hidden)
        self.joint = _FakeJoint(d_model, hidden, vocab, len(ultra.DURATIONS))


def test_greedy_tdt_batch_matches_single_clip_exact():
    torch.manual_seed(42)
    model = _FakeModel(d_model=16, hidden=12, vocab=20).eval()
    # Encourage a mix of blanks, non-blanks, and zero-skip durations
    with torch.no_grad():
        model.joint.joint_net[1].bias.zero_()
        model.joint.joint_net[1].bias[model.decoder.blank_idx] = 0.6

    lengths = torch.tensor([1, 7, 15, 4, 19, 11], dtype=torch.long)
    encoded = torch.randn(len(lengths), int(lengths.max()), 16)

    expected = [
        ultra.greedy_tdt(model, encoded[i, : int(lengths[i])], "global")
        for i in range(len(lengths))
    ]
    actual = ultra.greedy_tdt_batch(model, encoded, lengths, "global")
    assert actual == expected


def test_greedy_tdt_batch_handles_empty_and_zero_length():
    model = _FakeModel().eval()
    assert ultra.greedy_tdt_batch(model, torch.zeros(0, 5, 16), torch.zeros(0, dtype=torch.long)) == []
    enc = torch.randn(2, 5, 16)
    out = ultra.greedy_tdt_batch(model, enc, torch.tensor([0, 3], dtype=torch.long))
    assert out[0] == []
    assert out[1] == ultra.greedy_tdt(model, enc[1, :3], "global")
