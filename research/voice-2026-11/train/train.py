#!/usr/bin/env python3
"""Steps 5 and 6: real training steps on Ultra, three ways.

    --mode full           the whole model, TDT loss (step 5)
    --mode decoder_joint  encoder frozen and its outputs cached once; only the prediction
                          network and the joint are trained, TDT loss (step 6a)
    --mode distill        encoder-output matching: a frozen teacher copy of the encoder
                          sees clean audio, the trainable encoder sees the same audio with
                          noise added, the loss is the distance between their outputs;
                          prediction network and joint untouched (step 6b)

    $TRAIN_PY train.py --mode full --device cpu --optimizer adafactor --max-clip-seconds 12 --batch-seconds 12 --name full-cpu
    $TRAIN_PY train.py --mode decoder_joint --device mps --name decoder-joint-mps

At scale (data/, see README.md "Data"):
    --data-manifest M     train from manifests through data/loader.py: corruptions, joined and cut clips,
                          dynamic bucketing bounded by padded seconds (--batch-seconds) and by the joint's
                          output (loader.json "joint_gb"). Modes full and distill (with --teacher live; the
                          clean clip goes to the teacher, the corrupted one to the student).
    --autocast bf16       bfloat16 for the encoder, prediction network and joint; the joint's output is
                          cast to float32 before the loss. CUDA only.
    --checkpoint-every N  save the trainable weights, the optimizer, the random states and the data position
                          every N steps (the two newest are kept, in <out>/checkpoints/step-NNNNNN)
    --resume FOLDER       continue from such a folder (or a run's folder: its newest), with the same flags:
                          the steps after it are the same
    --max-minutes M       stop the training loop after M minutes, save a checkpoint, finish as usual
    --keep-checkpoints K  keep the K newest checkpoints (average.py averages the last K)
    --warmup-steps N, --schedule constant|cosine|linear, --lr-floor F
                          linear warm-up from 0, then constant or a decay to F x the peak at --steps
    --head-lr-mult X      the prediction network and the joint at X times the encoder's rate; with --extend-vocab
                          only the new Hebrew rows of the embedding and of the joint's last layer
    --extend-vocab        Ultra with the Hebrew Parakeet's 1,014 pieces appended (extend_vocab.py)
    --empty-loss-weight W distill from manifests: add W times the transducer loss of writing nothing on the batch's
                          items without a speaker, in nats per frame of the batch. The prediction network and the
                          joint stay fixed, so the loss reaches only the encoder, unless --empty-loss-trains-head

Before it starts, the script estimates the memory it needs beyond the loaded weights
and refuses if the machine does not have it; while it runs it stops itself if the
machine runs out or a step takes over a minute.

The data is 150 of the 200 frozen FLEURS clips for training and the other 50 as a
check. THESE NUMBERS TEST MECHANICS ONLY. A model trained on 150 clips it is then
judged near says nothing about accuracy.

What is kept as in NVIDIA's own v3 config: AdamW, lr 1e-5, betas (0.9, 0.98), weight
decay 1e-3 (the default optimizer), SpecAugment, the dropouts, mean_volume reduction,
TDT sigma 0.02. --optimizer adafactor is for a Mac that cannot hold AdamW's two
moments for 627 million weights (5 GB).
What differs, and why:
  * the TDT loss is tdt_loss.py, because NeMo's does not run without CUDA;
  * omega (NeMo swaps in the plain RNN-T loss for 10% of batches) is 0;
  * BatchNorm keeps its running statistics frozen: Ultra's are bit-identical to v3's,
    so Moondream trained that way too;
  * layer dropping is off (it is 0.0 in the v3 NeMo config, 0.1 in Ultra's HF config);
  * the subsampler masks are kestrel's, the ones the shipped file runs with.
"""
from __future__ import annotations

import argparse
import contextlib
import copy
import gc
import json
import math
import os
import random
import shutil
import threading
import time
from pathlib import Path

import numpy as np
import psutil
import torch

import ultra
from tdt_loss import tdt_loss

SIGMA = 0.02
GROUPS = [("encoder.pre_encode", "encoder subsampler"), ("encoder.layers", "encoder blocks"),
          ("decoder", "prediction network"), ("joint", "joint")]


def group_of(name: str) -> str | None:
    for prefix, label in GROUPS:
        if name.startswith(prefix):
            return label
    return None


def footprint_bytes() -> int:
    """What Activity Monitor calls Memory on macOS (includes memory the GPU holds for us)."""
    try:
        import ctypes

        class Info(ctypes.Structure):
            _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
                "ri_user_time", "ri_system_time", "ri_pkg_idle_wkups", "ri_interrupt_wkups", "ri_pageins",
                "ri_wired_size", "ri_resident_size", "ri_phys_footprint", "ri_proc_start_abstime", "ri_proc_exit_abstime")]

        info = Info()
        if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(psutil.Process().pid, 0, ctypes.byref(info)) == 0:
            return int(info.ri_phys_footprint)
    except Exception:
        pass
    return int(psutil.Process().memory_info().rss)


class MemoryWatch:
    """Samples this process's memory ten times a second while training runs."""

    def __init__(self):
        self.peak = {"footprint": 0, "rss": 0, "mps_driver": 0, "cuda": 0}
        self.lowest_available = psutil.virtual_memory().available
        self.starved = 0
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)

    def _run(self):
        process = psutil.Process()
        mps = torch.backends.mps.is_available()
        while not self._stop.wait(0.1):
            self.peak["footprint"] = max(self.peak["footprint"], footprint_bytes())
            self.peak["rss"] = max(self.peak["rss"], process.memory_info().rss)
            if mps:
                self.peak["mps_driver"] = max(self.peak["mps_driver"], torch.mps.driver_allocated_memory())
            if torch.cuda.is_available():
                self.peak["cuda"] = max(self.peak["cuda"], torch.cuda.max_memory_allocated())
            available = psutil.virtual_memory().available
            self.lowest_available = min(self.lowest_available, available)
            self.starved = self.starved + 1 if available < 0.7e9 else 0
            if self.starved > 50:  # five seconds with under 0.7 GB available: leave before the Mac freezes
                print("stopped hard: the Mac had under 0.7 GB of memory available for five seconds", flush=True)
                os._exit(3)

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, *exc):
        self._stop.set()
        self._thread.join()


def sync(device) -> None:
    if device.type == "mps":
        torch.mps.synchronize()
    elif device.type == "cuda":
        torch.cuda.synchronize()


def split_clips() -> tuple[list[dict], list[dict]]:
    """Per language: the first 75 clips of the frozen order train, the last 25 check."""
    train, check = [], []
    for language in ("en", "ru"):
        rows = sorted((c for c in ultra.scorecard_inputs("fleurs") if c["language"] == language), key=lambda c: c["rank"])
        train += rows[:75]
        check += rows[75:]
    return train, check


def make_batches(clips: list[dict], budget_seconds: float) -> list[list[dict]]:
    """Clips of similar length together; a batch's padded audio stays within the budget."""
    batches, current = [], []
    for clip in sorted(clips, key=lambda c: c["duration_seconds"]):
        if current and (len(current) + 1) * clip["duration_seconds"] > budget_seconds:
            batches.append(current)
            current = []
        current.append(clip)
    if current:
        batches.append(current)
    return batches


class Data:
    def __init__(self, model):
        self.model = model
        self.waves: dict[str, np.ndarray] = {}
        self.tokens: dict[str, list[int]] = {}

    def wave(self, clip) -> np.ndarray:
        if clip["id"] not in self.waves:
            self.waves[clip["id"]] = ultra.load_wav(clip["path"])
        return self.waves[clip["id"]]

    def labels(self, batch, device):
        for clip in batch:
            if clip["id"] not in self.tokens:
                self.tokens[clip["id"]] = self.model.tokenizer.text_to_ids(clip["reference"])
        lengths = torch.tensor([len(self.tokens[c["id"]]) for c in batch], dtype=torch.long)
        targets = torch.zeros(len(batch), int(lengths.max()), dtype=torch.long)
        for row, clip in enumerate(batch):
            targets[row, : lengths[row]] = torch.tensor(self.tokens[clip["id"]], dtype=torch.long)
        return targets.to(device), lengths.to(device)


def transducer_loss(model, encoded, encoded_len, targets, target_len):
    """Prediction network, joint and TDT loss on encoder output [B, T, D]. Returns (loss, per-utterance losses)."""
    predicted, _, _ = model.decoder(targets=targets, target_length=target_len)   # [B, H, U+1]
    logits = model.joint.joint_net(model.joint.enc(encoded).unsqueeze(2)
                                   + model.joint.pred(predicted.transpose(1, 2)).unsqueeze(1))  # [B, T, U+1, V+1+5]
    # Under autocast the joint writes bfloat16; the loss reads float32 (a no-op otherwise).
    each = tdt_loss(logits.float(), targets, encoded_len, target_len, blank=model.decoder.blank_idx,
                    durations=ultra.DURATIONS, sigma=SIGMA)
    # mean_volume, as in NVIDIA's config: the sum over the batch divided by its label tokens. A batch whose
    # labels are all empty (items without a speaker) has none, and is divided by 1.
    return each.sum() / target_len.sum().clamp(min=1), each


def empty_label_loss(model, encoded, encoded_len, rows: list[int]):
    """The transducer loss of writing nothing, for the rows of a batch that have no speaker: each row's
    negative log likelihood, [len(rows)]. The label is one padded column of zeros with length 0, as the
    loader gives it."""
    index = torch.tensor(rows, dtype=torch.long, device=encoded.device)
    padded = torch.zeros(len(rows), 1, dtype=torch.long, device=encoded.device)
    _, each = transducer_loss(model, encoded[index], encoded_len[index], padded, padded.new_zeros(len(rows)))
    return each


def add_noise(wave: np.ndarray, generator: np.random.Generator) -> np.ndarray:
    """White noise at a signal-to-noise ratio drawn from 5 to 20 dB."""
    snr = generator.uniform(5.0, 20.0)
    power = float(np.mean(wave.astype(np.float64) ** 2)) + 1e-12
    noise = generator.standard_normal(len(wave)).astype(np.float32) * np.sqrt(power / (10.0 ** (snr / 10.0)))
    return (wave + noise).astype(np.float32)


def lr_factor(step: int, steps: int, warmup: int, schedule: str, floor: float) -> float:
    """The share of the peak learning rate at 0-based `step` of a run of `steps` steps: a linear
    warm-up from 0 over `warmup` steps (the first step gets 1/warmup), then constant, or a linear or
    cosine decay to `floor` x the peak at the last step. A function of the step alone, so a resumed
    run continues the same curve."""
    if warmup and step < warmup:
        return (step + 1) / warmup
    if schedule == "constant":
        return 1.0
    progress = min(1.0, (step - warmup) / max(1, steps - 1 - warmup))
    if schedule == "linear":
        return 1.0 - (1.0 - floor) * progress
    return floor + (1.0 - floor) * 0.5 * (1.0 + math.cos(math.pi * progress))


def parameter_groups(model, lr: float, head_lr_mult: float, row_tensors: list | None = None) -> list[dict]:
    """The trainable values in optimizer groups: the encoder at lr, the prediction network and the
    joint at lr x head_lr_mult. With `row_tensors` (--extend-vocab: the embedding and the joint's
    last layer, which hold the new Hebrew rows) the higher rate is for those tensors alone, the
    rest of the prediction network and the joint trains at lr, and slow_old_rows() brings the old
    rows of those tensors back to lr after every step. So the tenfold rate of the Hebrew
    Parakeet's recipe reaches only the rows that start from another model, and the rows of the
    other 25 languages move as the encoder does. `peak_lr` is what the schedule scales; it is
    saved with the optimizer, so a resumed run keeps it."""
    rows = {id(tensor) for tensor in row_tensors or []}
    groups = {"encoder": [], "head": [], "new rows": []}
    for name, parameter in model.named_parameters():
        if parameter.requires_grad:
            groups["new rows" if id(parameter) in rows else "head" if name.startswith(("decoder.", "joint.")) else "encoder"].append(parameter)
    rates = {"encoder": lr, "head": lr if row_tensors else lr * head_lr_mult, "new rows": lr * head_lr_mult}
    return [{"params": params, "lr": rates[name], "peak_lr": rates[name], "name": name}
            for name, params in groups.items() if params]


def before_step(row_tensors: list | None) -> list | None:
    """The tensors that hold new rows, as they are before the optimizer moves them."""
    return [tensor.detach().clone() for tensor in row_tensors] if row_tensors else None


def slow_old_rows(row_tensors: list | None, saved: list | None, new_rows: tuple[int, int], mult: float) -> None:
    """After a step at lr x mult: every row outside `new_rows` keeps 1/mult of its move. An optimizer's step
    is its rate times a direction (AdamW's weight decay too), so this is the step the row would have taken
    at lr."""
    if not row_tensors or mult == 1.0:
        return
    with torch.no_grad():
        for tensor, old in zip(row_tensors, saved):
            scale = torch.full((tensor.shape[0],), 1.0 / mult, dtype=tensor.dtype, device=tensor.device)
            scale[new_rows[0]:new_rows[1]] = 1.0
            tensor.copy_(old + (tensor - old) * scale.view(-1, *[1] * (tensor.dim() - 1)))


def train_mode(model, mode: str, head_trains: bool = False) -> None:
    """`head_trains`: distillation that also trains the prediction network and the joint (--empty-loss-trains-head).
    They are then in training mode, which cuDNN needs to send a gradient back through the LSTM."""
    model.train()
    for module in model.modules():
        if isinstance(module, torch.nn.modules.batchnorm._BatchNorm):
            module.eval()                      # running statistics stay Ultra's
    if mode != "full" and not head_trains:
        (model.encoder if mode == "decoder_joint" else model.decoder).eval()
    if mode == "distill" and not head_trains:
        model.joint.eval()
    if hasattr(model, "vad_head"):
        model.vad_head.eval()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", default="full", choices=["full", "decoder_joint", "distill"])
    parser.add_argument("--device", default="cpu", choices=["cpu", "mps", "cuda"])
    parser.add_argument("--steps", type=int, default=40)
    parser.add_argument("--batch-seconds", type=float, default=30.0, help="padded audio per batch")
    parser.add_argument("--optimizer", default="adamw", choices=["adamw", "adafactor", "sgd"],
                        help="adamw is the recipe; adafactor and sgd keep no per-weight state, for a Mac that cannot hold it")
    parser.add_argument("--lr", type=float, default=None, help="default 1e-5 for adamw, 2e-4 (relative step) for adafactor, 1e-2 for sgd")
    parser.add_argument("--force", action="store_true", help="run even if the memory estimate says it will not fit")
    parser.add_argument("--no-spec-augment", action="store_true")
    parser.add_argument("--masking", default="kestrel", choices=["kestrel", "nemo"])
    parser.add_argument("--freeze-subsampler", action="store_true",
                        help="keep encoder.pre_encode fixed, which keeps the speech head's output exactly as it is")
    parser.add_argument("--freeze-encoder-below", type=int, default=0,
                        help="keep the subsampler and encoder blocks below this index fixed (0 trains them all)")
    parser.add_argument("--fake-quant", action="store_true", help="step 8: train through the engine's 8-bit weights")
    parser.add_argument("--teacher", default="live", choices=["live", "cached"], help="distill: a second encoder copy, or its stored outputs")
    parser.add_argument("--cache-from", type=Path, default=None, help="reuse encoder outputs another run stored (encoder-cache.pt)")
    parser.add_argument("--eval-train-clips", type=int, default=30)
    parser.add_argument("--check-clips", type=int, default=50, help="fewer only for a quick test of the script itself")
    parser.add_argument("--max-clip-seconds", type=float, default=None,
                        help="train only on clips up to this length (the joint's output grows with length times tokens)")
    parser.add_argument("--name", default=None)
    parser.add_argument("--save-weights", action="store_true")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--data-manifest", type=Path, default=None,
                        help="train from manifests (a .jsonl file, or a folder of them with an optional loader.json) "
                             "through data/loader.py instead of the 150 frozen clips")
    parser.add_argument("--autocast", default=None, choices=["bf16"], help="bfloat16 mixed precision, CUDA only")
    parser.add_argument("--checkpoint-every", type=int, default=0, help="save a checkpoint every N steps (0: only at --max-minutes)")
    parser.add_argument("--resume", type=Path, default=None, help="a checkpoint folder (<out>/checkpoints/step-NNNNNN) to continue from")
    parser.add_argument("--init-weights", type=Path, default=None,
                        help="start the student from these saved weights.pt (fresh optimizer & schedule; distill teacher stays original Ultra)")
    parser.add_argument("--max-minutes", type=float, default=None,
                        help="stop the training loop cleanly after this many minutes and save a checkpoint")
    parser.add_argument("--keep-checkpoints", type=int, default=2,
                        help="how many of the newest checkpoints to keep (average.py averages the last K)")
    parser.add_argument("--warmup-steps", type=int, default=0, help="linear warm-up of the learning rate from 0")
    parser.add_argument("--schedule", default="constant", choices=["constant", "cosine", "linear"],
                        help="after the warm-up: constant, or a decay to --lr-floor x the peak at --steps")
    parser.add_argument("--lr-floor", type=float, default=0.0, help="the end of the decay, as a share of the peak")
    parser.add_argument("--head-lr-mult", type=float, default=1.0,
                        help="the prediction network and the joint train at this many times the encoder's rate")
    parser.add_argument("--extend-vocab", action="store_true",
                        help="start from Ultra with the Hebrew Parakeet's 1,014 pieces appended (extend_vocab.py)")
    parser.add_argument("--empty-loss-weight", type=float, default=0.0,
                        help="distill from manifests: add this many times the transducer loss of writing nothing on the "
                             "batch's items without a speaker, in nats per frame of the batch")
    parser.add_argument("--empty-loss-trains-head", action="store_true",
                        help="with --empty-loss-weight: that loss also trains the prediction network and the joint, which "
                             "nothing else in distillation trains")
    args = parser.parse_args()

    if args.autocast and args.device != "cuda" and not (args.device == "cpu" and os.environ.get("OPENRAMBLE_AUTOCAST_ON_CPU")):
        print(f"--autocast {args.autocast} needs an NVIDIA card (--device cuda); this run asked for --device {args.device}. "
              "Mixed precision is for the rented server; on this Mac train in float32 (leave --autocast out).")
        return 2
    if args.data_manifest and args.mode == "decoder_joint":
        print("--data-manifest cannot train --mode decoder_joint: that mode stores the encoder's outputs once, and the "
              "loader's clips change on every pass (corruptions, joins, cuts). Use --mode full or --mode distill.")
        return 2
    if args.data_manifest and args.mode == "distill" and args.teacher != "live":
        print("--data-manifest with --mode distill needs --teacher live: the stored outputs belong to the 200 frozen clips.")
        return 2
    if (args.empty_loss_weight or args.empty_loss_trains_head) and not (args.mode == "distill" and args.data_manifest
                                                                        and args.empty_loss_weight > 0):
        print("--empty-loss-weight is for --mode distill with --data-manifest, whose loader makes the items without a "
              "speaker (loader.json \"empty\"), and --empty-loss-trains-head needs it. The other modes already train "
              "an empty label with the transducer loss.")
        return 2
    if args.resume and not (args.resume / "state.pt").exists():
        # A run's folder is accepted too: its newest checkpoint.
        found = sorted((args.resume / "checkpoints").glob("step-*/state.pt"))
        if not found:
            print(f"not resumed: no state.pt in {args.resume} or in {args.resume}/checkpoints/step-*")
            return 2
        args.resume = found[-1].parent

    ultra.setup_torch(args.seed)
    ultra.quiet_nemo()
    random.seed(args.seed)
    name = args.name or f"{args.mode}-{args.device}"
    out = ultra.ROOT / "out" / "train" / name
    out.mkdir(parents=True, exist_ok=True)
    device = torch.device(args.device)

    model, _ = ultra.load_ultra()
    assert all(p == 0.0 for p in model.encoder.layer_drop_probs), "layer dropping must be off"
    init_weights_loaded = None
    if args.init_weights:
        if args.resume:
            print("pass either --init-weights or --resume, not both")
            return 2
        init_w = torch.load(args.init_weights, map_location="cpu", weights_only=True)
        embed_rows = init_w["decoder.prediction.embed.weight"].shape[0] if "decoder.prediction.embed.weight" in init_w else 0
        already_extended = args.extend_vocab and embed_rows > 8193
        if args.extend_vocab and already_extended:
            import extend_vocab

            print(f"vocabulary extended: {json.dumps(extend_vocab.extend(model))}", flush=True)
            res = model.load_state_dict(init_w, strict=False)
        else:
            res = model.load_state_dict(init_w, strict=False)
            if args.extend_vocab:
                import extend_vocab

                print(f"vocabulary extended: {json.dumps(extend_vocab.extend(model))}", flush=True)
        init_weights_loaded = str(args.init_weights)
        print(f"initialized from {args.init_weights} ({len(init_w)} tensors, extended={already_extended}, missing={len(res.missing_keys)}, unexpected={len(res.unexpected_keys)})", flush=True)
        del init_w
    elif args.extend_vocab:
        import extend_vocab

        print(f"vocabulary extended: {json.dumps(extend_vocab.extend(model))}", flush=True)
    # With the encoder frozen and its outputs stored, the encoder never needs the training device.
    encoder_device = torch.device("cpu") if args.mode == "decoder_joint" else device
    model.encoder.to(encoder_device), model.vad_head.to(encoder_device), model.decoder.to(device), model.joint.to(device)
    gc.collect()
    data = Data(model)
    try:
        train_clips, check_clips = split_clips()
    except FileNotFoundError:
        if not args.data_manifest:
            raise
        train_clips, check_clips = [], []
        print("no frozen FLEURS clips here (SCORECARD_INPUTS): no loss before and after training", flush=True)
    if args.check_clips < len(check_clips):
        check_clips = check_clips[: args.check_clips // 2] + check_clips[25 : 25 + args.check_clips // 2]
    if args.max_clip_seconds:
        train_clips = [c for c in train_clips if c["duration_seconds"] <= args.max_clip_seconds]
    eval_train = [c for language in ("en", "ru") for c in [x for x in train_clips if x["language"] == language][: args.eval_train_clips // 2]]
    noise = np.random.default_rng(args.seed)
    amp = (lambda: torch.autocast(device.type, dtype=torch.bfloat16)) if args.autocast else contextlib.nullcontext

    def encode(batch, waves=None, grad=False, augment=False):
        waves = waves if waves is not None else [data.wave(c) for c in batch]
        feats, feat_len = ultra.features(model, waves, encoder_device)
        if augment:
            feats = model.spec_augmentation(input_spec=feats, length=feat_len)
        with torch.set_grad_enabled(grad), amp():
            return ultra.encode(model, feats, feat_len, masking=args.masking)

    def encode_padded(audio, lengths, grad=False, augment=False):
        """encode() for a loader batch, which arrives padded: [B, S] samples and [B] lengths."""
        with torch.no_grad():
            feats, feat_len = model.preprocessor(input_signal=audio, length=lengths)
        feats, feat_len = feats.to(encoder_device), feat_len.to(encoder_device)
        if augment:
            feats = model.spec_augmentation(input_spec=feats, length=feat_len)
        with torch.set_grad_enabled(grad), amp():
            return ultra.encode(model, feats, feat_len, masking=args.masking)

    # ----- what trains -----
    for parameter in model.parameters():
        parameter.requires_grad_(False)
    trainable = {"full": ("encoder", "decoder", "joint"), "decoder_joint": ("decoder", "joint"), "distill": ("encoder",)}[args.mode]
    if args.empty_loss_trains_head:
        trainable += ("decoder", "joint")
    for prefix in trainable:
        getattr(model, prefix).requires_grad_(True)
    if args.freeze_subsampler or args.freeze_encoder_below:
        model.encoder.pre_encode.requires_grad_(False)
    for index, layer in enumerate(model.encoder.layers):
        if index < args.freeze_encoder_below:
            layer.requires_grad_(False)
    parameters = [p for p in model.parameters() if p.requires_grad]
    trainable_bytes = 4 * sum(p.numel() for p in parameters)
    lr = args.lr if args.lr is not None else {"adamw": 1e-5, "adafactor": 2e-4, "sgd": 1e-2}[args.optimizer]
    row_tensors, new_rows = None, None
    if args.extend_vocab and args.head_lr_mult != 1.0:
        import extend_vocab

        row_tensors = [model.decoder.prediction["embed"].weight, model.joint.joint_net[-1].weight, model.joint.joint_net[-1].bias]
        row_tensors = [tensor for tensor in row_tensors if tensor.requires_grad]
        new_rows = (extend_vocab.OLD_PIECES, extend_vocab.NEW_PIECES)
    groups = parameter_groups(model, lr, args.head_lr_mult, row_tensors)
    if args.optimizer == "adamw":
        optimizer = torch.optim.AdamW(groups, lr=lr, betas=(0.9, 0.98), weight_decay=1e-3)
    elif args.optimizer == "adafactor":
        optimizer = torch.optim.Adafactor(groups, lr=lr)
    else:
        optimizer = torch.optim.SGD(groups, lr=lr)

    def set_learning_rate(step: int) -> list[float]:
        factor = lr_factor(step, args.steps, args.warmup_steps, args.schedule, args.lr_floor)
        for group in optimizer.param_groups:
            group["lr"] = group["peak_lr"] * factor
        return [group["lr"] for group in optimizer.param_groups]
    # On top of the weights already loaded: gradients, the optimizer's moments (two more copies for
    # AdamW), activations and the joint's output (about 0.08 GB per second of padded audio), a live teacher.
    needed = (trainable_bytes * (3 if args.optimizer == "adamw" else 1) + 0.08e9 * args.batch_seconds
              + (2.5e9 if args.mode == "distill" and args.teacher == "live" else 0))
    available = psutil.virtual_memory().available
    print(f"memory: beyond the loaded weights this run needs about {needed / 1e9:.1f} GB, "
          f"the Mac has {available / 1e9:.1f} GB available", flush=True)
    if needed > available - 0.5e9 and not args.force:
        print("not started: it would push the Mac into swap. Free memory, pick --optimizer adafactor, or pass --force.")
        return 2
    quantizer = None
    if args.fake_quant:
        from fake_quant import attach

        quantizer = attach(model)
        print(f"fake quantization on {quantizer['layers']} weight tensors ({quantizer['values']:,d} values)")

    # ----- cached encoder outputs (6a, and the stored teacher of 6b) -----
    cache, cache_stats = {}, {}
    wants_cache = args.mode == "decoder_joint" or (args.mode == "distill" and args.teacher == "cached")
    if wants_cache and args.cache_from:
        cache = torch.load(args.cache_from, map_location="cpu", weights_only=True)
        cache_stats = {"clips": len(cache), "reused": str(args.cache_from)}
        print(f"reused the encoder outputs of {len(cache)} clips from {args.cache_from}")
    elif wants_cache:
        model.eval()
        started = time.perf_counter()
        for clip in train_clips + check_clips:
            encoded, encoded_len = encode([clip])
            cache[clip["id"]] = encoded[0, : int(encoded_len[0])].to("cpu")
        sync(encoder_device)
        seconds = time.perf_counter() - started
        audio = sum(c["duration_seconds"] for c in train_clips + check_clips)
        torch.save(cache, out / "encoder-cache.pt")
        cache_stats = {"clips": len(cache), "device": str(encoder_device), "audio_seconds": audio, "seconds": seconds,
                       "audio_hours_per_hour": audio / seconds,
                       "file_bytes": (out / "encoder-cache.pt").stat().st_size}
        print(f"cached encoder outputs of {len(cache)} clips in {seconds:.0f} s ({audio / seconds:.0f}x real time), "
              f"{cache_stats['file_bytes'] / 1e6:.0f} MB")
    teacher = None
    if args.mode == "distill" and args.teacher == "live":
        teacher = copy.deepcopy(model.encoder).eval().requires_grad_(False)

    def cached(batch):
        lengths = torch.tensor([cache[c["id"]].shape[0] for c in batch])
        stacked = torch.zeros(len(batch), int(lengths.max()), cache[batch[0]["id"]].shape[1])
        for row, clip in enumerate(batch):
            stacked[row, : lengths[row]] = cache[clip["id"]]
        return stacked.to(device), lengths.to(device)

    def teacher_output(batch):
        if teacher is None:
            return cached(batch)
        student, model.encoder = model.encoder, teacher
        try:
            return encode(batch)
        finally:
            model.encoder = student

    def distance(student, target, lengths):
        frames = min(student.shape[1], target.shape[1])   # stored outputs hold valid frames only
        student, target = student[:, :frames].float(), target[:, :frames].float()
        keep = (torch.arange(frames, device=device)[None, :] < lengths[:, None]).unsqueeze(-1)
        return (((student - target) ** 2) * keep).sum() / (keep.sum() * student.shape[-1])

    def loss_of(batch, grad, noisy_seed=None):
        """One batch's loss in the current mode. Returns (loss, encoder output, valid lengths)."""
        if args.mode == "decoder_joint":
            encoded, encoded_len = cached(batch)
        elif args.mode == "distill":
            generator = noise if noisy_seed is None else np.random.default_rng(noisy_seed)
            encoded, encoded_len = encode(batch, [add_noise(data.wave(c), generator) for c in batch], grad=grad)
            target, _ = teacher_output(batch)
            return distance(encoded, target, encoded_len), encoded, encoded_len
        else:
            encoded, encoded_len = encode(batch, grad=grad, augment=grad and not args.no_spec_augment)
        targets, target_len = data.labels(batch, device)
        with torch.set_grad_enabled(grad), amp():
            loss, _ = transducer_loss(model, encoded, encoded_len, targets, target_len)
        return loss, encoded, encoded_len

    parts: dict = {}        # the two terms of the last distillation batch that held an item without a speaker

    def loader_loss(batch, grad):
        """loss_of() for a batch from data/loader.py: the student hears batch["audio"] (corrupted);
        in distill the live teacher hears batch["clean"], the same clip before corruption."""
        if args.mode == "distill":
            encoded, encoded_len = encode_padded(batch["audio"], batch["audio_lens"], grad=grad)
            student, model.encoder = model.encoder, teacher
            try:
                target, _ = encode_padded(batch["clean"], batch["audio_lens"])
            finally:
                model.encoder = student
            loss = distance(encoded, target, encoded_len)
            parts.clear()
            rows = [row for row, kind in enumerate(batch["kinds"]) if kind == "empty"] if args.empty_loss_weight else []
            if rows:
                # Squared error per frame of the batch, and nats per frame of the batch: both are means over the
                # same frames, so one weight sets how hard an item without a speaker pulls beside the rest.
                with torch.set_grad_enabled(grad), amp():
                    nothing = empty_label_loss(model, encoded, encoded_len, rows).sum() / encoded_len.sum()
                parts.update(distance=float(loss), empty_loss=float(nothing), empty_items=len(rows))
                loss = loss + args.empty_loss_weight * nothing
            return loss, encoded, encoded_len
        encoded, encoded_len = encode_padded(batch["audio"], batch["audio_lens"], grad=grad,
                                             augment=grad and not args.no_spec_augment)
        targets, target_len = batch["tokens"].to(device), batch["token_lens"].to(device)
        with torch.set_grad_enabled(grad), amp():
            loss, _ = transducer_loss(model, encoded, encoded_len, targets, target_len)
        return loss, encoded, encoded_len

    def evaluate(clips, tag):
        """Loss with dropout off, and greedy transcripts, on a fixed set of clips."""
        if not clips:
            return None
        model.eval()
        total, weight, rows = 0.0, 0, []
        with torch.no_grad():
            for index, batch in enumerate(make_batches(clips, args.batch_seconds)):
                loss, encoded, encoded_len = loss_of(batch, grad=False, noisy_seed=1000 + index)
                count = sum(len(data.tokens[c["id"]]) for c in batch) if args.mode != "distill" else int(encoded_len.sum())
                total += float(loss) * count
                weight += count
                frames = encoded.to("cpu").float()       # bfloat16 under --autocast; greedy decoding runs in float32
                token_lists = ultra.greedy_tdt_batch(model_on_cpu(), frames, encoded_len.to("cpu"), "global")
                for clip, tokens in zip(batch, token_lists):
                    rows.append({"id": clip["id"], "language": clip["language"], "text": ultra.text_of(model, tokens)})
                del loss, encoded
                if device.type == "mps":
                    torch.mps.empty_cache()
        (out / f"{tag}.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        return total / weight

    decoding_copy = {}

    def model_on_cpu():
        """Greedy decoding runs on the CPU: a copy of the small prediction network and joint, refreshed when asked."""
        if device.type == "cpu":
            return model
        if "model" not in decoding_copy:
            holder = type("Decoding", (), {})()
            holder.decoder = copy.deepcopy(model.decoder).to("cpu").eval()
            holder.joint = copy.deepcopy(model.joint).to("cpu").eval()
            decoding_copy["model"] = holder
        return decoding_copy["model"]

    def vad_probabilities(clips):
        if not clips:
            return torch.zeros(0)
        model.eval()
        result = []
        with torch.no_grad():
            for clip in clips:
                feats, feat_len = ultra.features(model, [data.wave(clip)], encoder_device)
                with ultra.kestrel_masking(model):
                    pre, pre_len = model.encoder.pre_encode(x=feats.transpose(1, 2), lengths=feat_len)
                result.append(model.vad_head(pre)[0, : int(pre_len[0])].to("cpu"))
        return torch.cat(result)

    loader = None
    if args.data_manifest:
        from data.compose import encoder_frames
        from data.loader import Loader

        loader = Loader(args.data_manifest, seed=args.seed, batch_seconds=args.batch_seconds, pairs=args.mode == "distill",
                        tokenizer=getattr(model, "extended_vocab", {}).get("tokenizer"))
        print(f"data: {json.dumps(loader.describe())}", flush=True)
    summary = {"name": name, "mode": args.mode, "device": args.device, "steps": args.steps, "optimizer": args.optimizer, "lr": lr,
               "memory_estimate_bytes": needed, "memory_available_at_start_bytes": available,
               "batch_seconds": args.batch_seconds, "spec_augment": args.mode == "full" and not args.no_spec_augment,
               "masking": args.masking, "fake_quant": args.fake_quant, "freeze_subsampler": args.freeze_subsampler,
               "freeze_encoder_below": args.freeze_encoder_below, "autocast": args.autocast,
               "schedule": {"warmup_steps": args.warmup_steps, "schedule": args.schedule, "lr_floor": args.lr_floor,
                            "head_lr_mult": args.head_lr_mult, "groups": {g["name"]: g["peak_lr"] for g in optimizer.param_groups}},
               "extended_vocab": getattr(model, "extended_vocab", None),
               "empty_loss": {"weight": args.empty_loss_weight, "trains_head": args.empty_loss_trains_head},
               "threads": torch.get_num_threads(), "torch": torch.__version__,
               "trainable_values": sum(p.numel() for p in parameters), "encoder_cache": cache_stats,
               "train_clips": len(train_clips) if loader is None else None, "max_clip_seconds": args.max_clip_seconds,
               "data": loader.describe() if loader else None,
               "note": ("training batches come from --data-manifest; 'train_subset' and 'check' are frozen FLEURS clips "
                        "outside it: mechanics only, not accuracy") if loader else
                       "150 training clips and 50 check clips of the same frozen set: mechanics only, not accuracy"}

    # ----- resuming: the trainable weights, the optimizer and the position; random states just before the loop -----
    order, log, gradient_report, start_step, resumed = [], [], None, 0, None
    checkpoints = out / "checkpoints"
    must_match = ("mode", "optimizer", "lr", "masking", "freeze_subsampler", "freeze_encoder_below", "fake_quant", "teacher",
                  "no_spec_augment", "batch_seconds", "max_clip_seconds", "seed", "data_manifest", "autocast", "extend_vocab",
                  "warmup_steps", "schedule", "lr_floor", "head_lr_mult", "empty_loss_weight", "empty_loss_trains_head"
                  ) + (() if args.schedule == "constant" else ("steps",))
    if init_weights_loaded:
        summary["init_weights"] = init_weights_loaded
    if args.resume:
        state = torch.load(args.resume / "state.pt", map_location="cpu", weights_only=False)
        weights = torch.load(args.resume / "weights.pt", map_location="cpu", weights_only=True)
        # a checkpoint made before a flag existed was made with that flag's default
        differ = [k for k in must_match if str(state["args"].get(k, parser.get_default(k))) != str(getattr(args, k))]
        names = {k for k, p in model.named_parameters() if p.requires_grad}
        if differ or names != set(weights):
            print(f"not resumed: {args.resume} was made with other {differ or 'trainable tensors'}; resume with the same flags.")
            return 2
        with torch.no_grad():
            for key, value in weights.items():
                model.get_parameter(key).copy_(value)
        del weights
        optimizer.load_state_dict(state["optimizer"])
        start_step, order, log, gradient_report, resumed = (state["step"], state["order"], state["log"],
                                                            state["gradient_report"], state["random"])
        summary["resumed_from"] = {"folder": str(args.resume), "step": start_step}
        print(f"resumed from {args.resume} after step {start_step}", flush=True)
        del state

    def random_states() -> dict:
        states = {"torch": torch.get_rng_state(), "numpy": np.random.get_state(), "python": random.getstate(),
                  "noise": noise.bit_generator.state}
        if torch.cuda.is_available():
            states["cuda"] = torch.cuda.get_rng_state_all()
        if device.type == "mps":
            states["mps"] = torch.mps.get_rng_state()
        return states

    def save_checkpoint(step: int, reason: str) -> None:
        """weights.pt holds the trainable values (all average.py reads); state.pt the rest a resume needs.
        state.pt is written last, so a folder with it is complete."""
        folder = checkpoints / f"step-{step:06d}"
        folder.mkdir(parents=True, exist_ok=True)
        torch.save({k: p.detach().to("cpu") for k, p in model.named_parameters() if p.requires_grad}, folder / "weights.pt.tmp")
        os.replace(folder / "weights.pt.tmp", folder / "weights.pt")
        torch.save({"step": step, "reason": reason, "args": {k: str(v) if isinstance(v, Path) else v for k, v in vars(args).items()},
                    "optimizer": optimizer.state_dict(), "random": random_states(), "order": list(order), "log": log,
                    "gradient_report": gradient_report, "extended_vocab": getattr(model, "extended_vocab", None)},
                   folder / "state.pt.tmp")
        os.replace(folder / "state.pt.tmp", folder / "state.pt")
        for old in sorted(checkpoints.glob("step-*"))[: -max(1, args.keep_checkpoints)]:
            shutil.rmtree(old)
        print(f"checkpoint after step {step} ({reason}): {folder}", flush=True)

    def shown(value) -> str:
        return "-" if value is None else f"{value:.4f}"

    vad_before = vad_probabilities(check_clips[:10])
    started = time.perf_counter()
    summary["loss_before"] = {"train_subset": evaluate(eval_train, "before-train"), "check": evaluate(check_clips, "before-check")}
    summary["evaluation_seconds"] = time.perf_counter() - started
    print(f"before: loss on {len(eval_train)} training clips {shown(summary['loss_before']['train_subset'])}, "
          f"on {len(check_clips)} check clips {shown(summary['loss_before']['check'])}", flush=True)

    # ----- training -----
    batches = make_batches(train_clips, args.batch_seconds) if loader is None else None
    stream = loader.batches(skip=start_step) if loader else None
    gc.collect()
    if device.type == "mps":
        torch.mps.empty_cache()
    if resumed:
        torch.set_rng_state(resumed["torch"])
        np.random.set_state(resumed["numpy"])
        random.setstate(resumed["python"])
        noise.bit_generator.state = resumed["noise"]
        if "cuda" in resumed and torch.cuda.is_available():
            torch.cuda.set_rng_state_all(resumed["cuda"])
        if "mps" in resumed and device.type == "mps":
            torch.mps.set_rng_state(resumed["mps"])
    deadline = None if args.max_minutes is None else time.monotonic() + 60.0 * args.max_minutes
    with MemoryWatch() as memory:
        for step in range(start_step, args.steps):
            if loader:
                batch = next(stream)
                assert batch["index"] == step, f"the loader gave batch {batch['index']} for step {step + 1}"
            else:
                if not order:
                    order = list(range(len(batches)))
                    random.shuffle(order)
                batch = batches[order.pop()]
            if psutil.virtual_memory().available < 1.0e9:
                print("stopping early: the Mac has under 1 GB of memory available", flush=True)
                summary["stopped_early_low_memory"] = step
                break
            train_mode(model, args.mode, args.empty_loss_trains_head)
            sync(device)
            t0 = time.perf_counter()
            loss, encoded, encoded_len = loader_loss(batch, grad=True) if loader else loss_of(batch, grad=True)
            if loader:
                # The loader's own arithmetic (frames for the batch bound, label ids) against the model's, every batch.
                predicted = [encoder_frames(int(n)) for n in batch["audio_lens"]]
                if predicted != [int(n) for n in encoded_len]:
                    raise SystemExit(f"loader frames {predicted} differ from the encoder's {encoded_len.tolist()}")
                checked = summary.setdefault("loader_checked_against_model", {"clips_frames_equal": 0, "labels_ids_equal": 0,
                                                                              "labels_with_yo_skipped": 0})
                checked["clips_frames_equal"] += len(predicted)
                for text, tokens, count in zip(batch["texts"], batch["tokens"], batch["token_lens"]):
                    if "ё" in text.lower():
                        checked["labels_with_yo_skipped"] += 1          # written "е" on purpose, see data/loader.py
                    elif model.tokenizer.text_to_ids(text) != tokens[: int(count)].tolist():
                        raise SystemExit(f"loader label ids differ from the model tokenizer's for: {text[:80]}")
                    else:
                        checked["labels_ids_equal"] += 1
            sync(device)
            t1 = time.perf_counter()
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            sync(device)
            t2 = time.perf_counter()
            if gradient_report is None:
                gradient_report = {}
                for key, parameter in model.named_parameters():
                    label = group_of(key)
                    if label is None:
                        continue
                    entry = gradient_report.setdefault(label, {"tensors": 0, "with_gradient": 0, "norm_sq": 0.0, "max_abs": 0.0})
                    entry["tensors"] += 1
                    if parameter.grad is not None and float(parameter.grad.abs().max()) > 0:
                        entry["with_gradient"] += 1
                        entry["norm_sq"] += float(parameter.grad.float().pow(2).sum())
                        entry["max_abs"] = max(entry["max_abs"], float(parameter.grad.abs().max()))
                for entry in gradient_report.values():
                    entry["norm"] = entry.pop("norm_sq") ** 0.5
            grad_norm = float(torch.sqrt(sum(p.grad.float().pow(2).sum() for p in parameters if p.grad is not None)))
            rates = set_learning_rate(step)
            saved_rows = before_step(row_tensors)
            optimizer.step()
            slow_old_rows(row_tensors, saved_rows, new_rows, args.head_lr_mult)
            if quantizer:
                quantizer["after_step"]()
            sync(device)
            t3 = time.perf_counter()
            if loader:
                audio = float(batch["audio_lens"].sum()) / ultra.SAMPLE_RATE
                row = {"step": step + 1, "loss": float(loss), "clips": len(batch["ids"]), "audio_seconds": audio,
                       "padded_seconds": batch["audio"].shape[0] * batch["audio"].shape[1] / ultra.SAMPLE_RATE,
                       "kinds": batch["kinds"], "languages": batch["languages"], "batch": batch["index"]}
            else:
                audio = sum(c["duration_seconds"] for c in batch)
                row = {"step": step + 1, "loss": float(loss), "clips": len(batch), "audio_seconds": audio,
                       "padded_seconds": len(batch) * max(c["duration_seconds"] for c in batch)}
            row.update(parts)
            row.update({"frames": int(encoded.shape[1]), "grad_norm": grad_norm, "lr": rates,
                        "seconds": t3 - t0, "forward": t1 - t0, "backward": t2 - t1, "optimizer": t3 - t2})
            log.append(row)
            print(f"step {step + 1:3d}  loss {row['loss']:.4f}  clips {row['clips']}  audio {audio:5.1f} s  "
                  f"step {row['seconds']:5.2f} s (forward {row['forward']:.2f}, backward {row['backward']:.2f}, "
                  f"optimizer {row['optimizer']:.2f})  grad norm {grad_norm:.3f}  lr {' '.join(f'{r:.3g}' for r in rates)}"
                  + (f"  {' '.join(f'{k}:{l}' for k, l in zip(row['kinds'], row['languages']))}" if loader else ""), flush=True)
            del loss, encoded
            if device.type == "mps":
                # MPS keeps every freed buffer for reuse. With batches of changing shape that reached
                # 11 GB of wired memory on this Mac and steps went from 0.7 s to 16 s; give it back.
                torch.mps.empty_cache()
            if args.checkpoint_every and (step + 1) % args.checkpoint_every == 0:
                save_checkpoint(step + 1, "every")
            if deadline is not None and time.monotonic() > deadline:
                print(f"stopping cleanly: --max-minutes {args.max_minutes} reached after step {step + 1}", flush=True)
                summary["stopped_max_minutes"] = step + 1
                if not (args.checkpoint_every and (step + 1) % args.checkpoint_every == 0):
                    save_checkpoint(step + 1, "max-minutes")
                break
            if row["seconds"] > 60.0:
                print("stopping early: a step took over a minute, the Mac is swapping", flush=True)
                summary["stopped_early_swapping"] = step + 1
                break
    if loader:
        del stream                                              # stops the loader's workers
        summary["data_stream"] = dict(loader.stream.stats)     # items made, the sampler's buffer included
    decoding_copy.clear()
    (out / "log.jsonl").write_text("".join(json.dumps(r) + "\n" for r in log))

    timed = log[1:] if len(log) > 2 else log   # the first step pays for warm-up
    seconds = sum(r["seconds"] for r in timed)
    audio = sum(r["audio_seconds"] for r in timed)
    summary["speed"] = {
        "steps_timed": len(timed), "seconds_per_step_mean": seconds / len(timed),
        "seconds_per_step_median": float(np.median([r["seconds"] for r in timed])),
        "clips_per_step_mean": sum(r["clips"] for r in timed) / len(timed),
        "audio_seconds_per_step_mean": audio / len(timed),
        "audio_hours_per_wall_hour": audio / seconds,
        "share_forward": sum(r["forward"] for r in timed) / seconds,
        "share_backward": sum(r["backward"] for r in timed) / seconds,
        "share_optimizer": sum(r["optimizer"] for r in timed) / seconds,
        "first_step_seconds": log[0]["seconds"],
    } if log else None
    summary["peak_memory_bytes"] = memory.peak
    summary["lowest_system_available_bytes"] = memory.lowest_available
    summary["gradients_at_step_1"] = gradient_report
    summary["train_loss_first_5"] = [r["loss"] for r in log[:5]]
    summary["train_loss_last_5"] = [r["loss"] for r in log[-5:]]

    # ----- how far the weights moved from Ultra's file, per part (read back one tensor at a time) -----
    from safetensors import safe_open

    moved, statistics_same = {}, True
    state = model.state_dict()
    with safe_open(str(ultra.fetch.ultra_dir() / "model.safetensors"), framework="pt") as source:
        for key, hf_name in model.ultra_hf_name_of.items():
            label = group_of(key)
            if label is None or not state[key].is_floating_point():
                continue
            original = source.get_tensor(hf_name).double()
            current = state[key].detach().to("cpu").double()
            if current.shape != original.shape:          # --extend-vocab: compare the rows of the shared pieces
                current, original = current[:8192], original[:8192]
            entry = moved.setdefault(label, [0.0, 0.0, 0])
            entry[0] += float(((current - original) ** 2).sum())
            entry[1] += float((original ** 2).sum())
            changed = not torch.equal(current, original)
            entry[2] += int(changed)
            if "running_mean" in key or "running_var" in key:
                statistics_same &= not changed
    summary["weights_moved"] = {label: {"relative_change": (a / b) ** 0.5, "tensors_changed": n} for label, (a, b, n) in moved.items()}
    summary["batchnorm_statistics_unchanged"] = statistics_same

    summary["loss_after"] = {"train_subset": evaluate(eval_train, "after-train"), "check": evaluate(check_clips, "after-check")}
    vad_after = vad_probabilities(check_clips[:10])
    summary["speech_head"] = {"frames": int(vad_before.numel()), "max_abs_change": float((vad_after - vad_before).abs().max()),
                              "mean_abs_change": float((vad_after - vad_before).abs().mean()),
                              "decisions_flipped": int(((vad_after > 0.5) != (vad_before > 0.5)).sum())} if vad_before.numel() else None
    print(f"after:  loss on training clips {shown(summary['loss_after']['train_subset'])}, "
          f"on check clips {shown(summary['loss_after']['check'])}")
    print(json.dumps({k: summary[k] for k in ("speed", "peak_memory_bytes", "gradients_at_step_1", "weights_moved", "speech_head")}, indent=1))

    if args.save_weights:
        torch.save({k: v.detach().cpu() for k, v in model.state_dict().items() if not k.startswith("preprocessor.")
                    and "weight_fake_quant" not in k}, out / "weights.pt")
        summary["weights"] = str(out / "weights.pt")
    (out / "summary.json").write_text(json.dumps(summary, indent=1) + "\n")
    results = Path(__file__).resolve().parent / "results"
    results.mkdir(exist_ok=True)
    (results / f"train_{name}.json").write_text(json.dumps(summary, indent=1) + "\n")
    print(f"wrote {out / 'summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
