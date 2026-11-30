"""The TDT loss in plain PyTorch, on any device.

Why this exists: NeMo's own TDT loss does not run without CUDA. `loss_name: tdt`
(numba) raises "TDT is not yet implemented for non CUDA computation", and
`tdt_pytorch` (their slow reference) calls `.cuda()` inside its loops. This file
is the same loss (Xu et al. 2023, equation 7, as NeMo's TDTLossPytorch computes it)
written so that one time step is a handful of whole-batch operations.

    loss_per_utterance = tdt_loss(logits, targets, logit_lengths, target_lengths,
                                  blank=8192, durations=[0, 1, 2, 3, 4], sigma=0.02)

logits is the joint network's raw output [B, T, U+1, V+1+D]: V+1 token scores with
blank last, then D duration scores. check_tdt_loss.py compares the values and the
gradients with NeMo's reference.

An empty label (target length 0, with or without padded columns) is the loss of writing
nothing: only blank arcs, from the first frame to the last. data/tests/test_training.py
compares it with that sum written out.

How it is computed. Write alpha(t, u) for the log probability of having emitted the
first u labels and standing on frame t. Arcs leaving (t, u): blank with a duration
d >= 1 goes to (t+d, u); label u+1 with a duration d >= 0 goes to (t+d, u+1). The
only arcs that stay on the same frame are labels with duration 0, a chain along u:

    alpha(t, u) = logaddexp(c(t, u), alpha(t, u-1) + w(t, u-1))

where c(t, u) collects everything arriving from earlier frames and w is the
duration-0 label arc. That chain has the closed form

    alpha(t, .) = W + logcumsumexp(c - W),   W(u) = w(t, 0) + ... + w(t, u-1)

so nothing loops over u or over the batch, only over t. The utterance's log
probability is what arrives at (T, U) on blank arcs, exactly as in NeMo.

Memory. The big tensor is `logits`. Only two token scores per cell are needed (blank
and the next label), so they are gathered after one logsumexp over the vocabulary,
and the way back through that step is written by hand (_JointLogProbs) so it costs
one gradient tensor the size of the logits and nothing more. The dynamic programme
itself runs on [B, T, U+1] tensors, in float64 on the CPU by default, which costs
nothing and keeps long utterances exact. Autograd carries the gradient back to the
device.
"""
from __future__ import annotations

import torch
import torch.nn.functional as F

NEG = -1.0e30


class _JointLogProbs(torch.autograd.Function):
    """The three small tables the loss needs, taken from the joint's big output without
    letting autograd keep copies of it.

    Plain autograd through logsumexp, gather, two slices and a select builds six to
    eight temporaries the size of the logits on the way back (17 GB for one 30 s
    batch on this Mac). Here the backward pass writes one gradient tensor directly:
    softmax times what flowed into the row, plus the two picked entries.
    """

    @staticmethod
    def forward(ctx, logits, targets, blank: int, n_durations: int, sigma: float):
        tokens = logits[..., :-n_durations]
        norm = torch.logsumexp(tokens, dim=-1)
        batch, frames, rows, _ = tokens.shape
        index = targets.to(torch.long)[:, None, :, None].expand(batch, frames, rows - 1, 1)
        blank_lp = tokens[..., blank] - norm - sigma
        label_lp = torch.gather(tokens[:, :, :-1], -1, index).squeeze(-1) - norm[:, :, :-1] - sigma
        duration_lp = F.log_softmax(logits[..., -n_durations:], dim=-1)
        ctx.save_for_backward(logits, norm, duration_lp, targets)
        ctx.blank, ctx.n_durations = blank, n_durations
        return blank_lp, label_lp, duration_lp

    @staticmethod
    def backward(ctx, grad_blank, grad_label, grad_duration):
        logits, norm, duration_lp, targets = ctx.saved_tensors
        blank, n_durations = ctx.blank, ctx.n_durations
        batch, frames, rows, _ = logits.shape
        grad = torch.empty_like(logits)
        into_row = grad_blank.clone()
        into_row[:, :, :-1] += grad_label
        tokens = grad[..., :-n_durations]
        torch.sub(logits[..., :-n_durations], norm.unsqueeze(-1), out=tokens)
        tokens.exp_().mul_(-into_row.unsqueeze(-1))
        tokens[..., blank] += grad_blank
        index = targets.to(torch.long)[:, None, :, None].expand(batch, frames, rows - 1, 1)
        tokens[:, :, :-1].scatter_add_(-1, index, grad_label.unsqueeze(-1))
        grad[..., -n_durations:] = grad_duration - duration_lp.exp() * grad_duration.sum(dim=-1, keepdim=True)
        return grad, None, None, None, None


def tdt_log_probs(logits: torch.Tensor, targets: torch.Tensor, blank: int, n_durations: int, sigma: float = 0.0,
                  lean: bool = True):
    """(blank [B,T,U+1], label [B,T,U+1], duration [B,T,U+1,D]) log probabilities.

    label[b, t, u] is the score of emitting targets[b, u] from cell (t, u); its last
    column (u = U, nothing left to emit) is NEG. sigma is NeMo's logit
    under-normalization, subtracted from every token log probability. lean=False
    takes the same numbers through plain autograd, for checking.
    """
    if lean:
        blank_lp, label_lp, duration_lp = _JointLogProbs.apply(logits, targets, blank, n_durations, sigma)
        return blank_lp, F.pad(label_lp, (0, 1), value=NEG), duration_lp
    tokens = logits[..., :-n_durations]
    norm = torch.logsumexp(tokens, dim=-1)
    blank_lp = tokens[..., blank] - norm - sigma
    batch, frames, rows, _ = tokens.shape
    index = targets.to(torch.long)[:, None, :, None].expand(batch, frames, rows - 1, 1)
    label_lp = torch.gather(tokens[:, :, :-1], -1, index).squeeze(-1) - norm[:, :, :-1] - sigma
    label_lp = F.pad(label_lp, (0, 1), value=NEG)
    duration_lp = F.log_softmax(logits[..., -n_durations:], dim=-1)
    return blank_lp, label_lp, duration_lp


def tdt_forward(blank_lp, label_lp, duration_lp, logit_lengths, target_lengths, durations):
    """Log probability of each utterance, from [B, T, U+1] log probabilities."""
    batch, frames, rows = blank_lp.shape
    zero = durations.index(0) if 0 in durations else None
    alphas: list[torch.Tensor] = []
    arrivals = []  # what reaches (t, .) on blank arcs; the answer is read from it at (T_b, U_b)
    first = torch.full((batch, rows), NEG, dtype=blank_lp.dtype, device=blank_lp.device)
    first[:, 0] = 0.0
    for t in range(frames + 1):
        if t == 0:
            by_blank = torch.full_like(first, NEG)
            arriving = first
        else:
            blanks, labels = [], []
            for index, duration in enumerate(durations):
                if duration >= 1 and t - duration >= 0:
                    source = alphas[t - duration] + duration_lp[:, t - duration, :, index]
                    blanks.append(source + blank_lp[:, t - duration])
                    labels.append(source + label_lp[:, t - duration])
            by_blank = torch.logsumexp(torch.stack(blanks), dim=0)
            by_label = torch.logsumexp(torch.stack(labels), dim=0)  # indexed by the row it leaves
            by_label = torch.cat([torch.full_like(by_label[:, :1], NEG), by_label[:, :-1]], dim=1)
            arriving = torch.logaddexp(by_blank, by_label)
        arrivals.append(by_blank)
        if t == frames:
            break
        if zero is None:
            alphas.append(arriving)
            continue
        stay = label_lp[:, t, :-1] + duration_lp[:, t, :-1, zero]            # duration-0 label arcs, [B, U]
        # new_zeros, not a slice of `stay`: with no label at all `stay` has no column to copy the shape from
        offset = torch.cat([stay.new_zeros(batch, 1), torch.cumsum(stay, dim=1)], dim=1)
        alphas.append(offset + torch.logcumsumexp(arriving - offset, dim=1))
    arrivals = torch.stack(arrivals)  # [T+1, B, U+1]
    rows_index = torch.arange(batch, device=arrivals.device)
    return arrivals[logit_lengths.to(arrivals.device).long(), rows_index, target_lengths.to(arrivals.device).long()]


def tdt_loss(logits, targets, logit_lengths, target_lengths, blank: int, durations, sigma: float = 0.0,
             dp_device: str | torch.device | None = "cpu", dp_dtype=torch.float64, lean: bool = True) -> torch.Tensor:
    """Negative log likelihood of each utterance, [B]. Reduce it yourself; NeMo's
    v3 config uses mean_volume: loss.sum() / target_lengths.sum()."""
    blank_lp, label_lp, duration_lp = tdt_log_probs(logits, targets, blank, len(durations), sigma, lean)
    if dp_device is not None:
        # Move first, widen second: MPS has no float64, so the order matters.
        blank_lp, label_lp, duration_lp = (x.to(dp_device).to(dp_dtype) for x in (blank_lp, label_lp, duration_lp))
    log_likelihood = tdt_forward(blank_lp, label_lp, duration_lp, logit_lengths, target_lengths, list(durations))
    return -log_likelihood.to(logits.dtype).to(logits.device)
