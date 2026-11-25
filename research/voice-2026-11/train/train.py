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
import copy
import gc
import json
import os
import random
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
    each = tdt_loss(logits, targets, encoded_len, target_len, blank=model.decoder.blank_idx,
                    durations=ultra.DURATIONS, sigma=SIGMA)
    return each.sum() / target_len.sum(), each


def add_noise(wave: np.ndarray, generator: np.random.Generator) -> np.ndarray:
    """White noise at a signal-to-noise ratio drawn from 5 to 20 dB."""
    snr = generator.uniform(5.0, 20.0)
    power = float(np.mean(wave.astype(np.float64) ** 2)) + 1e-12
    noise = generator.standard_normal(len(wave)).astype(np.float32) * np.sqrt(power / (10.0 ** (snr / 10.0)))
    return (wave + noise).astype(np.float32)


def train_mode(model, mode: str) -> None:
    model.train()
    for module in model.modules():
        if isinstance(module, torch.nn.modules.batchnorm._BatchNorm):
            module.eval()                      # running statistics stay Ultra's
    if mode != "full":
        (model.encoder if mode == "decoder_joint" else model.decoder).eval()
    if mode == "distill":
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
    args = parser.parse_args()

    ultra.setup_torch(args.seed)
    ultra.quiet_nemo()
    random.seed(args.seed)
    name = args.name or f"{args.mode}-{args.device}"
    out = ultra.ROOT / "out" / "train" / name
    out.mkdir(parents=True, exist_ok=True)
    device = torch.device(args.device)

    model, _ = ultra.load_ultra()
    assert all(p == 0.0 for p in model.encoder.layer_drop_probs), "layer dropping must be off"
    # With the encoder frozen and its outputs stored, the encoder never needs the training device.
    encoder_device = torch.device("cpu") if args.mode == "decoder_joint" else device
    model.encoder.to(encoder_device), model.vad_head.to(encoder_device), model.decoder.to(device), model.joint.to(device)
    gc.collect()
    data = Data(model)
    train_clips, check_clips = split_clips()
    if args.check_clips < len(check_clips):
        check_clips = check_clips[: args.check_clips // 2] + check_clips[25 : 25 + args.check_clips // 2]
    if args.max_clip_seconds:
        train_clips = [c for c in train_clips if c["duration_seconds"] <= args.max_clip_seconds]
    eval_train = [c for language in ("en", "ru") for c in [x for x in train_clips if x["language"] == language][: args.eval_train_clips // 2]]
    noise = np.random.default_rng(args.seed)

    def encode(batch, waves=None, grad=False, augment=False):
        waves = waves if waves is not None else [data.wave(c) for c in batch]
        feats, feat_len = ultra.features(model, waves, encoder_device)
        if augment:
            feats = model.spec_augmentation(input_spec=feats, length=feat_len)
        with torch.set_grad_enabled(grad):
            return ultra.encode(model, feats, feat_len, masking=args.masking)

    # ----- what trains -----
    for parameter in model.parameters():
        parameter.requires_grad_(False)
    trainable = {"full": ("encoder", "decoder", "joint"), "decoder_joint": ("decoder", "joint"), "distill": ("encoder",)}[args.mode]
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
    if args.optimizer == "adamw":
        optimizer = torch.optim.AdamW(parameters, lr=lr, betas=(0.9, 0.98), weight_decay=1e-3)
    elif args.optimizer == "adafactor":
        optimizer = torch.optim.Adafactor(parameters, lr=lr)
    else:
        optimizer = torch.optim.SGD(parameters, lr=lr)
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
        student, target = student[:, :frames], target[:, :frames]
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
        with torch.set_grad_enabled(grad):
            loss, _ = transducer_loss(model, encoded, encoded_len, targets, target_len)
        return loss, encoded, encoded_len

    def evaluate(clips, tag):
        """Loss with dropout off, and greedy transcripts, on a fixed set of clips."""
        model.eval()
        total, weight, rows = 0.0, 0, []
        with torch.no_grad():
            for index, batch in enumerate(make_batches(clips, args.batch_seconds)):
                loss, encoded, encoded_len = loss_of(batch, grad=False, noisy_seed=1000 + index)
                count = sum(len(data.tokens[c["id"]]) for c in batch) if args.mode != "distill" else int(encoded_len.sum())
                total += float(loss) * count
                weight += count
                frames = encoded.to("cpu")
                for row, clip in enumerate(batch):
                    tokens = ultra.greedy_tdt(model_on_cpu(), frames[row, : int(encoded_len[row])], "global")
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
        model.eval()
        result = []
        with torch.no_grad():
            for clip in clips:
                feats, feat_len = ultra.features(model, [data.wave(clip)], encoder_device)
                with ultra.kestrel_masking(model):
                    pre, pre_len = model.encoder.pre_encode(x=feats.transpose(1, 2), lengths=feat_len)
                result.append(model.vad_head(pre)[0, : int(pre_len[0])].to("cpu"))
        return torch.cat(result)

    summary = {"name": name, "mode": args.mode, "device": args.device, "steps": args.steps, "optimizer": args.optimizer, "lr": lr,
               "memory_estimate_bytes": needed, "memory_available_at_start_bytes": available,
               "batch_seconds": args.batch_seconds, "spec_augment": args.mode == "full" and not args.no_spec_augment,
               "masking": args.masking, "fake_quant": args.fake_quant, "freeze_subsampler": args.freeze_subsampler,
               "freeze_encoder_below": args.freeze_encoder_below,
               "threads": torch.get_num_threads(), "torch": torch.__version__,
               "trainable_values": sum(p.numel() for p in parameters), "encoder_cache": cache_stats,
               "train_clips": len(train_clips), "max_clip_seconds": args.max_clip_seconds,
               "note": "150 training clips and 50 check clips of the same frozen set: mechanics only, not accuracy"}
    vad_before = vad_probabilities(check_clips[:10])
    started = time.perf_counter()
    summary["loss_before"] = {"train_subset": evaluate(eval_train, "before-train"), "check": evaluate(check_clips, "before-check")}
    summary["evaluation_seconds"] = time.perf_counter() - started
    print(f"before: loss on {len(eval_train)} training clips {summary['loss_before']['train_subset']:.4f}, "
          f"on {len(check_clips)} check clips {summary['loss_before']['check']:.4f}", flush=True)

    # ----- training -----
    batches = make_batches(train_clips, args.batch_seconds)
    order, log, gradient_report = [], [], None
    gc.collect()
    if device.type == "mps":
        torch.mps.empty_cache()
    with MemoryWatch() as memory:
        for step in range(args.steps):
            if not order:
                order = list(range(len(batches)))
                random.shuffle(order)
            batch = batches[order.pop()]
            if psutil.virtual_memory().available < 1.0e9:
                print("stopping early: the Mac has under 1 GB of memory available", flush=True)
                summary["stopped_early_low_memory"] = step
                break
            train_mode(model, args.mode)
            sync(device)
            t0 = time.perf_counter()
            loss, encoded, encoded_len = loss_of(batch, grad=True)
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
            optimizer.step()
            if quantizer:
                quantizer["after_step"]()
            sync(device)
            t3 = time.perf_counter()
            audio = sum(c["duration_seconds"] for c in batch)
            row = {"step": step + 1, "loss": float(loss), "clips": len(batch), "audio_seconds": audio,
                   "padded_seconds": len(batch) * max(c["duration_seconds"] for c in batch),
                   "frames": int(encoded.shape[1]), "grad_norm": grad_norm,
                   "seconds": t3 - t0, "forward": t1 - t0, "backward": t2 - t1, "optimizer": t3 - t2}
            log.append(row)
            print(f"step {step + 1:3d}  loss {row['loss']:.4f}  clips {len(batch)}  audio {audio:5.1f} s  "
                  f"step {row['seconds']:5.2f} s (forward {row['forward']:.2f}, backward {row['backward']:.2f}, "
                  f"optimizer {row['optimizer']:.2f})  grad norm {grad_norm:.3f}", flush=True)
            del loss, encoded
            if device.type == "mps":
                # MPS keeps every freed buffer for reuse. With batches of changing shape that reached
                # 11 GB of wired memory on this Mac and steps went from 0.7 s to 16 s; give it back.
                torch.mps.empty_cache()
            if row["seconds"] > 60.0:
                print("stopping early: a step took over a minute, the Mac is swapping", flush=True)
                summary["stopped_early_swapping"] = step + 1
                break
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
    }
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
                              "decisions_flipped": int(((vad_after > 0.5) != (vad_before > 0.5)).sum())}
    print(f"after:  loss on training clips {summary['loss_after']['train_subset']:.4f}, on check clips {summary['loss_after']['check']:.4f}")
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
