"""Parakeet Ultra as a trainable NeMo model, and the way back to a GGUF file.

Shared by every script in this folder. Nothing here invents a name mapping: the
Hugging Face names of Ultra's tensors are turned into NeMo names by the fork's
own converter (scripts/convert-parakeet.py, `_hf_to_nemo_key`), and export uses
the exact inverse of that mapping, recorded tensor by tensor at load time.
"""
from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tarfile
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

import fetch

HERE = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
FORK = Path(os.environ.get("TCPP_FORK", Path.home() / "Documents/Code/transcribe.cpp"))
TCPP_BUILD = Path(os.environ.get("TCPP_BUILD", ROOT / "tcpp-build"))
THREADS = int(os.environ.get("TRAIN_THREADS", "6"))
SAMPLE_RATE = 16000
DURATIONS = [0, 1, 2, 3, 4]
MAX_SYMBOLS = 10


def setup_torch(seed: int = 0) -> None:
    """Six threads at most: the owner is working on this Mac."""
    torch.set_num_threads(THREADS)
    try:
        torch.set_num_interop_threads(1)
    except RuntimeError:
        pass
    torch.manual_seed(seed)
    np.random.seed(seed)


def quiet_nemo() -> None:
    import logging

    from nemo.utils import logging as nemo_logging

    nemo_logging.setLevel(logging.ERROR)


# ---------------------------------------------------------------------------
# The fork's converter, imported as a module (never edited, never copied).

_CONVERTER = None


def converter():
    global _CONVERTER
    if _CONVERTER is None:
        scripts = FORK / "scripts"
        spec = importlib.util.spec_from_file_location("tcpp_convert_parakeet", scripts / "convert-parakeet.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        # The converter puts its own folder first on sys.path to find lib/. Take
        # it off again so the fork's script names cannot shadow anything later.
        while str(scripts) in sys.path:
            sys.path.remove(str(scripts))
        _CONVERTER = module
    return _CONVERTER


# ---------------------------------------------------------------------------
# The parakeet-tdt-0.6b-v3 architecture: NVIDIA's own config and tokenizer.

def skeleton() -> Path:
    """model_config.yaml and the tokenizer files of the v3 archive, without its weights."""
    folder = ROOT / "v3-skeleton"
    wanted = {"model_config.yaml": "model_config.yaml", "_tokenizer.model": "tokenizer.model",
              "_tokenizer.vocab": "tokenizer.vocab", "_vocab.txt": "vocab.txt"}
    if not all((folder / name).exists() for name in wanted.values()):
        folder.mkdir(parents=True, exist_ok=True)
        with tarfile.open(fetch.v3_nemo()) as archive:
            for member in archive.getmembers():
                for suffix, name in wanted.items():
                    if member.name.endswith(suffix):
                        (folder / name).write_bytes(archive.extractfile(member).read())
    return folder


def build_model():
    """An EncDecRNNTBPEModel with the v3 architecture and freshly initialised weights."""
    from nemo.collections.asr.models import EncDecRNNTBPEModel
    from omegaconf import OmegaConf, open_dict

    folder = skeleton()
    cfg = OmegaConf.load(folder / "model_config.yaml")
    with open_dict(cfg):
        cfg.tokenizer.dir = str(folder)
        cfg.tokenizer.model_path = str(folder / "tokenizer.model")
        cfg.tokenizer.vocab_path = str(folder / "vocab.txt")
        cfg.tokenizer.spe_tokenizer_vocab = str(folder / "tokenizer.vocab")
        for section in ("train_ds", "validation_ds", "test_ds"):
            cfg.pop(section, None)
    return EncDecRNNTBPEModel(cfg=cfg)


def v3_state_dict() -> dict:
    """NVIDIA's own weights, straight from the .nemo archive (NeMo names)."""
    import io

    with tarfile.open(fetch.v3_nemo()) as archive:
        member = next(m for m in archive.getmembers() if m.name.endswith("model_weights.ckpt"))
        return torch.load(io.BytesIO(archive.extractfile(member).read()), map_location="cpu", weights_only=True)


# ---------------------------------------------------------------------------
# Ultra's weights.

def ultra_state_dict():
    """Ultra's tensors under NeMo names in float32, with what is needed to go back.

    Returns (state_dict, hf_name_of, source_dtype_of). Half-precision tensors are
    widened to float32, which is exact.
    """
    from safetensors.torch import load_file

    to_nemo = converter()._hf_to_nemo_key
    raw = load_file(str(fetch.ultra_dir() / "model.safetensors"), device="cpu")
    state, hf_name_of, source_dtype_of = {}, {}, {}
    for hf_name, tensor in raw.items():
        name = to_nemo(hf_name)
        if name in state:
            raise ValueError(f"two tensors map to {name}")
        hf_name_of[name] = hf_name
        source_dtype_of[name] = tensor.dtype
        state[name] = tensor.to(torch.float32) if tensor.is_floating_point() else tensor
    return state, hf_name_of, source_dtype_of


class VadHead(torch.nn.Module):
    """Ultra's speech head: three 1-D convolutions on the subsampler's output.

    proj Conv1d(d_model -> H, k=1) + SiLU, ctx Conv1d(H -> H, k, pad k//2) + SiLU,
    out Conv1d(H -> 1, k=1), sigmoid: one speech probability per 80 ms frame
    (fork: VAD_HEAD_TABLE in convert-parakeet.py, dump_reference_parakeet_kestrel.py).
    The engine reads it only to cut audio longer than 30 seconds at pauses.
    """

    def __init__(self, d_model: int, hidden: int, kernel: int):
        super().__init__()
        self.proj = torch.nn.Conv1d(d_model, hidden, 1)
        self.ctx = torch.nn.Conv1d(hidden, hidden, kernel, padding=kernel // 2)
        self.out = torch.nn.Conv1d(hidden, 1, 1)

    def forward(self, pre_encoded: torch.Tensor) -> torch.Tensor:  # [B, T, d_model] -> [B, T]
        x = F.silu(self.proj(pre_encoded.transpose(1, 2)))
        x = F.silu(self.ctx(x))
        return torch.sigmoid(self.out(x).squeeze(1))


def load_ultra(model=None, attach_vad_head: bool = True):
    """Build the v3 architecture and put Ultra's weights in it.

    Returns (model, report). report['missing'] and report['unexpected'] are what
    PyTorch says about the plain NeMo model, before the speech head is attached.
    With the head attached as `model.vad_head` (frozen), the model's state_dict
    holds every tensor of Ultra's file and export needs nothing else.
    """
    model = model or build_model()
    state, hf_name_of, source_dtype_of = ultra_state_dict()
    expected = set(model.state_dict())
    result = model.load_state_dict(state, strict=False)
    shape_of = {k: tuple(v.shape) for k, v in model.state_dict().items()}
    report = {
        "nemo_tensors": len(expected),
        "ultra_tensors": len(state),
        "loaded": len(expected & set(state)),
        "missing": sorted(result.missing_keys),
        "unexpected": sorted(result.unexpected_keys),
        "source_dtypes": {str(d): int(n) for d, n in zip(*np.unique([str(d) for d in source_dtype_of.values()],
                                                                    return_counts=True))},
        "shape_mismatches": sorted(k for k in expected & set(state) if shape_of[k] != tuple(state[k].shape)),
    }
    if attach_vad_head:
        proj, ctx = state["vad_head.proj.weight"], state["vad_head.ctx.weight"]
        head = VadHead(d_model=proj.shape[1], hidden=proj.shape[0], kernel=ctx.shape[2])
        head.load_state_dict({k.removeprefix("vad_head."): v for k, v in state.items() if k.startswith("vad_head.")},
                             strict=True)
        head.requires_grad_(False)
        model.vad_head = head
    model.ultra_hf_name_of = hf_name_of
    model.ultra_source_dtype_of = source_dtype_of
    model.eval()
    return model, report


# ---------------------------------------------------------------------------
# The way back: NeMo names -> Hugging Face file -> GGUF -> Q4_K_M.

def export_hf(model, folder: Path, dtype="float32", state=None) -> Path:
    """Write the model as the Hugging Face folder the fork's converter reads.

    dtype 'float32' keeps every trained value; 'source' writes each tensor in the
    precision Ultra's file had, which reproduces that file exactly when nothing
    was trained.
    """
    from safetensors.torch import save_file

    state = state if state is not None else model.state_dict()
    tensors = {}
    for name, hf_name in model.ultra_hf_name_of.items():
        tensor = state[name].detach().to("cpu")
        if tensor.is_floating_point():
            tensor = tensor.to(model.ultra_source_dtype_of[name] if dtype == "source" else torch.float32)
        tensors[hf_name] = tensor.contiguous()
    folder.mkdir(parents=True, exist_ok=True)
    save_file(tensors, str(folder / "model.safetensors"))
    for name in ("config.json", "tokenizer.json"):
        shutil.copyfile(fetch.ultra_dir() / name, folder / name)
    return folder


def run(command, **kwargs) -> subprocess.CompletedProcess:
    print("$ " + " ".join(str(c) for c in command), flush=True)
    return subprocess.run([str(c) for c in command], check=True, **kwargs)


def to_gguf(hf_folder: Path, out_folder: Path) -> Path:
    """The fork's converter, unchanged. It picks the parakeet-ultra profile (speech
    head, kestrel runtime settings) from the name of the output file's folder."""
    gguf = out_folder / "parakeet-ultra" / "parakeet-ultra-F32.gguf"
    gguf.parent.mkdir(parents=True, exist_ok=True)
    run([sys.executable, FORK / "scripts" / "convert-parakeet.py", hf_folder, gguf])
    return gguf


def quantize(source: Path, target: Path, preset: str = "Q4_K_M", pw_type: str | None = "q8_0") -> Path:
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        target.unlink()
    run([TCPP_BUILD / "bin" / "transcribe-quantize", source, target, "--quant", preset])
    # transcribe-quantize skips 1x1 pointwise convs (dims[0] == 1), leaving 151 MB in F16.
    # Quantizing pw1/pw2 to Q8_0 saves 70.8 MB disk and 52-68 MB RAM with 14/14 pass on the
    # 6,767-clip gate; ORE CPU and Metal execute Q8_0 pointwise convs natively.
    if pw_type and preset.upper() in ("Q4_K_M", "Q8_0"):
        pw_script = Path(__file__).resolve().parents[3] / "engine/tools/quantize_pw.py"
        if pw_script.exists():
            tmp = target.with_suffix(".pw_tmp.gguf")
            run([sys.executable, pw_script, target, tmp, "--type", pw_type])
            tmp.replace(target)
    return target


def export_all(model, out_folder: Path, dtype="float32", state=None) -> dict:
    """Model -> HF folder -> F32 GGUF -> Q4_K_M GGUF in a folder of its own (asr-bench wants one file per folder)."""
    started = time.perf_counter()
    hf = export_hf(model, out_folder / "hf", dtype=dtype, state=state)
    f32 = to_gguf(hf, out_folder)
    q4 = quantize(f32, out_folder / "q4km" / "parakeet-ultra-Q4_K_M.gguf")
    return {"hf": str(hf), "f32": str(f32), "q4km": str(q4), "seconds": time.perf_counter() - started}


# ---------------------------------------------------------------------------
# Audio and recognition.

def load_wav(path) -> np.ndarray:
    import soundfile as sf

    pcm, rate = sf.read(str(path), dtype="float32", always_2d=False)
    if rate != SAMPLE_RATE:
        raise ValueError(f"{path}: {rate} Hz, expected {SAMPLE_RATE}")
    if pcm.ndim > 1:
        pcm = pcm.mean(axis=1)
    return np.ascontiguousarray(pcm, dtype=np.float32)


def scorecard_inputs(key: str = "fleurs") -> list[dict]:
    path = Path(os.environ.get("SCORECARD_INPUTS",
                               Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
    return json.loads(path.read_text())[key]


@torch.no_grad()
def features(model, waves: list[np.ndarray], device="cpu"):
    """NeMo's own mel front end, on the CPU. Returns ([B, 128, T], [B]) on `device`."""
    lengths = torch.tensor([len(w) for w in waves], dtype=torch.long)
    batch = torch.zeros(len(waves), int(lengths.max()), dtype=torch.float32)
    for row, wave in enumerate(waves):
        batch[row, : len(wave)] = torch.from_numpy(wave)
    feats, feat_len = model.preprocessor(input_signal=batch, length=lengths)
    return feats.to(device), feat_len.to(device)


def _kestrel_subsampler(sequence, x, lengths):
    """The subsampler's masks where kestrel puts them (fork: ConvPolicy::pre_encode_mask_after_stride).

    NeMo zeroes the padded tail before every layer. kestrel zeroes it once, right
    after each strided convolution, so the pointwise bias and ReLU that follow put
    ReLU(bias) back into the tail and the next strided convolution reads it. The
    two differ only in the last valid frame, and only for some lengths.

    In a padded batch a short utterance must not see more tail than it would alone,
    so after each ReLU everything past the utterance's own extent (what a single run
    of it would allocate: one mel frame more than its valid length) is zeroed too.
    The fork does the same (mask_s2_extent, mask_s3_extent); alone it changes nothing.
    """
    def keep(x, upto):
        mask = torch.arange(x.shape[2], device=x.device)[None, :] < upto[:, None]
        return x * mask[:, None, :, None].to(x.dtype)

    x = x.unsqueeze(1)
    current = lengths.clone()
    extent = lengths + 1
    for layer in sequence:
        x = layer(x)
        if isinstance(layer, torch.nn.Conv2d) and layer.stride != (1, 1):
            shrink = lambda n: (n + 2 * layer.padding[0] - layer.kernel_size[0]) // layer.stride[0] + 1
            current, extent = shrink(current), shrink(extent)
            x = keep(x, current)
        elif isinstance(layer, torch.nn.ReLU):
            x = keep(x, extent)
    return x, current


class kestrel_masking:
    """Context manager: run the encoder with kestrel's subsampler masks instead of NeMo's."""

    def __init__(self, model):
        self.conv = model.encoder.pre_encode.conv

    def __enter__(self):
        conv = self.conv
        conv.forward = lambda x, lengths: _kestrel_subsampler(conv, x, lengths)
        return self

    def __exit__(self, *exc):
        del self.conv.forward


def encode(model, feats, feat_len, masking: str = "nemo"):
    """Encoder output [B, T, D] and valid lengths [B]."""
    if masking == "kestrel":
        with kestrel_masking(model):
            encoded, encoded_len = model.encoder(audio_signal=feats, length=feat_len)
    else:
        encoded, encoded_len = model.encoder(audio_signal=feats, length=feat_len)
    return encoded.transpose(1, 2), encoded_len


@torch.no_grad()
def greedy_tdt(model, frames: torch.Tensor, budget: str = "per_frame", reset_at: int | None = None,
               with_times: bool = False):
    """Greedy TDT decoding of one utterance. `frames` is [T, D], valid frames only.

    budget 'per_frame' is NeMo's loop (GreedyTDTInfer): at most MAX_SYMBOLS steps on
    one frame, then a forced advance. 'global' is kestrel's, the one the fork runs
    for Ultra (stt.parakeet.tdt.symbol_budget = "global"): no cap per frame, one
    budget of MAX_SYMBOLS * T steps, and a blank with duration 0 advances a frame.

    reset_at: the first time decoding stands on this frame or a later one, the
    predictor goes back to the state a new clip starts with (step 9's condition c).

    Returns the token ids, or (tokens, frame of each token, number of tokens before
    the reset) with with_times.
    """
    decoder, joint = model.decoder, model.joint
    blank = decoder.blank_idx
    n_durations = len(DURATIONS)
    projected = joint.enc(frames.unsqueeze(0))  # [1, T, H]
    total = frames.shape[0]
    tokens: list[int] = []
    times: list[int] = []
    state, last = None, None
    pending = None  # (projected predictor output, next state) for the current (last, state)
    before_reset = None

    def maybe_reset(t: int):
        nonlocal pending, state, last, before_reset
        if reset_at is not None and before_reset is None and t >= reset_at:
            state, last, pending = None, None, None
            before_reset = len(tokens)

    def step(t: int):
        nonlocal pending, state, last
        if pending is None:
            label = None if last is None else torch.tensor([[last]], dtype=torch.long, device=frames.device)
            g, next_state = decoder.predict(label, state, add_sos=False, batch_size=1)
            pending = (joint.pred(g), next_state)
        logits = joint.joint_net(projected[:, t : t + 1].unsqueeze(2) + pending[0].unsqueeze(1))[0, 0, 0]
        token = int(logits[:-n_durations].argmax())
        skip = DURATIONS[int(logits[-n_durations:].argmax())]
        if token != blank:
            tokens.append(token)
            times.append(t)
            state, last = pending[1], token
            pending = None
        return token, skip

    t = 0
    if budget == "global":
        remaining = MAX_SYMBOLS * total
        while t < total and remaining > 0:
            maybe_reset(t)
            token, skip = step(t)
            t += 1 if (token == blank and skip == 0) else skip
            remaining -= 1
    else:
        while t < total:
            maybe_reset(t)
            symbols, frame, again = 0, t, True
            while again and symbols < MAX_SYMBOLS:
                _, skip = step(frame)
                symbols += 1
                t += skip
                again = skip == 0
            if symbols == MAX_SYMBOLS:
                t += 1
    if with_times:
        return tokens, times, (len(tokens) if before_reset is None else before_reset)
    return tokens


@torch.no_grad()
def greedy_tdt_batch(model, encoded: torch.Tensor, encoded_len: torch.Tensor, budget: str = "global") -> list[list[int]]:
    """Batched greedy TDT decoding on `encoded`'s device, exact match to `greedy_tdt(..., 'global')`.

    `encoded` is [B, T, D] float32, `encoded_len` is [B] integer frame counts.
    Runs the joint projection once for the batch and steps only active clips in lockstep.
    """
    if budget != "global":
        return [greedy_tdt(model, encoded[i, : int(encoded_len[i])], budget) for i in range(encoded.shape[0])]
    bsz = encoded.shape[0]
    if bsz == 0:
        return []
    device = encoded.device
    decoder, joint = model.decoder, model.joint
    blank = decoder.blank_idx
    n_durations = len(DURATIONS)
    durations_t = torch.tensor(DURATIONS, dtype=torch.long, device=device)

    projected = joint.enc(encoded)  # [B, T, H]
    lengths = encoded_len.to(device=device, dtype=torch.long)
    t = torch.zeros(bsz, dtype=torch.long, device=device)
    remaining = MAX_SYMBOLS * lengths
    active = (lengths > 0) & (remaining > 0)
    out_tokens: list[list[int]] = [[] for _ in range(bsz)]

    if not bool(active.any()):
        return out_tokens

    g0, st0 = decoder.predict(None, None, add_sos=False, batch_size=1)
    p0 = joint.pred(g0)[:, 0, :]  # [1, H]
    pred_proj = p0.expand(bsz, -1).clone()
    pending_h = st0[0].expand(-1, bsz, -1).clone()
    pending_c = st0[1].expand(-1, bsz, -1).clone()

    while bool(active.any()):
        act_idx = active.nonzero(as_tuple=False).squeeze(1)
        cur_enc = projected[act_idx, t[act_idx]]  # [A, H]
        cur_pred = pred_proj[act_idx]             # [A, H]
        logits = joint.joint_net((cur_enc + cur_pred).unsqueeze(1).unsqueeze(2))[:, 0, 0, :]
        tokens = logits[:, :-n_durations].argmax(dim=-1)
        skips = durations_t[logits[:, -n_durations:].argmax(dim=-1)]
        is_blank = tokens == blank
        step_t = torch.where(is_blank & (skips == 0), torch.ones_like(skips), skips)

        t[act_idx] = t[act_idx] + step_t
        remaining[act_idx] = remaining[act_idx] - 1
        still_active = (t[act_idx] < lengths[act_idx]) & (remaining[act_idx] > 0)
        active[act_idx] = still_active

        emitted_mask = ~is_blank
        if bool(emitted_mask.any()):
            emit_pos = emitted_mask.nonzero(as_tuple=False).squeeze(1)
            emit_batch = act_idx[emit_pos]
            emit_toks = tokens[emit_pos]
            for b_id, tok_id in zip(emit_batch.tolist(), emit_toks.tolist()):
                out_tokens[b_id].append(tok_id)
            keep_mask = still_active[emit_pos]
            if bool(keep_mask.any()):
                upd_batch = emit_batch[keep_mask]
                upd_toks = emit_toks[keep_mask].unsqueeze(1)
                cur_state = (pending_h[:, upd_batch, :].contiguous(), pending_c[:, upd_batch, :].contiguous())
                g, next_st = decoder.predict(upd_toks, cur_state, add_sos=False, batch_size=upd_batch.shape[0])
                pred_proj[upd_batch] = joint.pred(g)[:, 0, :]
                pending_h[:, upd_batch, :] = next_st[0]
                pending_c[:, upd_batch, :] = next_st[1]

    return out_tokens


def text_of(model, tokens: list[int], drop_unknown: bool = True) -> str:
    """Token ids to text. The engine leaves the unknown token out of its text, where
    NeMo's tokenizer prints it as " \u2047 "; dropping it here makes the two texts equal."""
    if drop_unknown:
        unknown = model.tokenizer.tokenizer.unk_id()
        tokens = [t for t in tokens if t != unknown]
    # Dropping a token can leave two spaces; the engine collapses them and trims the ends.
    return " ".join(model.tokenizer.ids_to_text(tokens).split()) if tokens else ""


@torch.no_grad()
def nemo_decode(model, encoded: torch.Tensor, encoded_len: torch.Tensor) -> list[str]:
    """NeMo's own decoder, exactly as the v3 config sets it (greedy_batch, TDT)."""
    hypotheses = model.decoding.rnnt_decoder_predictions_tensor(
        encoder_output=encoded.transpose(1, 2), encoded_lengths=encoded_len, return_hypotheses=False)
    return [h.text for h in hypotheses]


def peak_rss_bytes() -> int:
    import resource

    return int(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)  # bytes on macOS, kilobytes on Linux


def mps_bytes() -> dict:
    if not torch.backends.mps.is_available():
        return {}
    return {"mps_current_allocated": int(torch.mps.current_allocated_memory()),
            "mps_driver_allocated": int(torch.mps.driver_allocated_memory())}
