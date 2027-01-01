"""The TDT loss of one clip: minus the log of the chance that the model writes exactly these words, summed over every way to place them in time.

From cell (t, u), frame t with u pieces written, two arcs leave: blank with a duration of 1 or more goes to (t + d, u), the next piece with any duration to
(t + d, u + 1). The last arc is a blank that ends exactly behind the last frame. This is NeMo's loss (Xu et al. 2023, equation 7; SIGMA as in its v3 recipe)
and that of ../../voice-2026-11/train/tdt_loss.py; test_loss.py compares the two.

Three steps, so that the 8,198 scores of a cell are never kept for the way back:
1. tables(): the log chances of blank, of the right next piece and of the durations, for all cells, a few at a time, without gradient.
2. walk(): the sum over all ways and how often each arc is used, in numpy. This "use" is the gradient of the loss, with the sign turned.
3. tdt(): the scores once more, only for the few cells that are used at all, and use * log chance summed. That sum has the loss's gradient.
"""
import mlx.core as mx
import numpy as np

SIGMA = .02         # NeMo takes this off every token's log chance
FEW = 1024          # cells at a time
USED = 1e-6         # a cell that fewer ways than this pass through gives no gradient
NEVER = -1e30
SKIPPED = -50.      # the log chance in a cell that was not computed


def chances(model, heard, past, ids, t, u, off=SIGMA):
    """Log chances in the cells (t[i], u[i]): blank, next piece (nothing is next after the last), the durations."""
    piece, far = model.joint(heard[t], past[u], (t, u))
    piece = piece - mx.logsumexp(piece, axis=-1, keepdims=True) - off
    after = mx.array([*ids, 0])[u]
    return piece[:, model.blank], mx.take_along_axis(piece, after[:, None], axis=1)[:, 0], far - mx.logsumexp(far, axis=-1, keepdims=True)


def tables(model, heard, past, ids, near=None, off=SIGMA):
    """[frames, pieces + 1] for blank and the next piece, [frames, pieces + 1, durations]. near: the cells to compute, all if there is none."""
    shape = (len(heard), len(past))
    ts, us = np.nonzero(np.ones(shape, bool) if near is None else near)
    out = np.full(shape, SKIPPED), np.full(shape, SKIPPED), np.zeros((*shape, len(model.durations)))
    for i in range(0, len(ts), FEW):
        t, u = ts[i:i + FEW], us[i:i + FEW]
        for whole, part in zip(out, chances(model, heard, past, ids, mx.array(t), mx.array(u), off)):
            whole[t, u] = np.array(part)
    out[1][:, -1] = NEVER
    return out


def walk(blank, piece, far):
    """The log chance of the words, and how often each cell's blank, next piece and durations are used on the way (they sum over the ways to 1 a way)."""
    frames, rows, most = far.shape         # the durations are 0, 1, 2, ... most - 1
    end = np.arange(frames)[:, None, None] + np.arange(most)
    b = np.where((end > frames) | (np.arange(most) == 0), NEVER, blank[..., None] + far).swapaxes(1, 2)        # [frames, durations, rows]
    p = np.where(end >= frames, NEVER, piece[..., None] + far).swapaxes(1, 2)[:, :, :-1]
    # pieces of duration 0 stay on their frame. That chain has a closed form: with w = the sum of their log chances up to u, it is a running sum of x - w
    w = np.pad(np.cumsum(p[:, 0], 1), ((0, 0), (1, 0)))
    to = np.full((frames + most, rows), NEVER)
    at, left = to.copy(), to.copy()
    to[0, 0] = left[frames, -1] = 0
    for t in range(frames):
        at[t] = np.logaddexp.accumulate(to[t] - w[t]) + w[t]
        then = to[t + 1:t + most]
        np.logaddexp(then, at[t] + b[t, 1:], out=then)
        np.logaddexp(then[:, 1:], at[t, :-1] + p[t, 1:], out=then[:, 1:])
    for t in reversed(range(frames)):
        then = left[t + 1:t + most]
        out = np.logaddexp.reduce(then + b[t, 1:])
        out[:-1] = np.logaddexp(out[:-1], np.logaddexp.reduce(then[:, 1:] + p[t, 1:]))
        left[t] = np.logaddexp.accumulate((out + w[t])[::-1])[::-1] - w[t]
    total, then = to[frames, -1], left[end[:, 0]]       # then: [frames, durations, rows]
    use_b = np.exp(at[:frames, None] + b + then - total)
    use_p = np.pad(np.exp(at[:frames, None, :-1] + p + then[:, :, 1:] - total), ((0, 0), (0, 0), (0, 1)))
    return total, use_b.sum(1), use_p.sum(1), (use_b + use_p).swapaxes(1, 2)


def chance(model, enc, past, ids):
    """The log chance of exactly these words, without what the loss takes off."""
    return walk(*tables(model, model.heard(enc), past, ids, off=0))[0]


def tdt(model, enc, past, ids, near=None):
    """enc: [frames, 1024], past: Model.past(ids). Gives a number whose gradient is the loss's, the loss itself, and how often each cell is passed."""
    if model.durations != list(range(len(model.durations))):
        raise SystemExit("the durations are expected to be 0, 1, 2, ...")
    heard = model.heard(enc)
    total, *use = walk(*tables(model, mx.stop_gradient(heard), past, ids, near))
    passed = use[0] + use[1]
    t, u = np.nonzero(passed > USED)
    logs = chances(model, heard, past, ids, mx.array(t), mx.array(u))
    return -sum((mx.array(n[t, u].astype("f4")) * x).sum() for n, x in zip(use, logs)), -total, passed
