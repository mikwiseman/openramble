"""Verify the frozen pilot, audit saved scores or stage an isolated offline Linux test."""
import argparse
import cmath
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import shutil
import struct
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
PIN = REPO / "Packages/LocalASR/Sources/LocalASR/Resources/diarization-model-manifest.json"
REVISION = "7eab74f3463c736418d0eb10296261ae581146c9"
BUNDLE = "wespeaker_v2.mlmodelc"
# These are metadata digests from the original 78-take pilot. No other board is accepted.
FROZEN = {
    "plan.json": "1211a4c727c5ebd837cbf73630596ef0545ece087916263f8557e2fab7b5c3ea",
    "hashes.json": "7ca0265af2d1af78822bc7b9c135aba9335aa579c20977936410a93240cb5d43",
    "observations.jsonl": "30a4d40093368321da89065969c0c06ef53c3f5e34aa3ade71ab02e0108d8030",
    "truth.json": "fa482e03e618672bb1f4e8bdd6f9e6845f0a3230cb797814cf9ea23df053d2e2",
}


def checked(path, digest, size=None):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 8_000_000:
        raise ValueError("invalid input")
    raw = path.read_bytes()
    if sha256(raw).hexdigest() != digest or (size is not None and len(raw) != size):
        raise ValueError("input digest or size mismatch")
    return raw


def blocks():
    """Expected (type, bytes) of every constant in the pinned fixed graph."""
    def matrix(n):
        yield (3, n)
        yield (2, 256 * 4)

    yield (2, 256 * 4)
    yield from matrix(256 * 5120)
    yield (2, 400 * 4)
    yield from matrix(512 * 512)
    yield from matrix(512 * 512)
    yield from matrix(80 * 257)
    yield (2, 80 * 4)

    def layer(inputs, outputs, kernel):
        n = outputs * inputs * kernel * kernel
        if n in (288, 2048):
            yield (2, n * 4)
        else:
            yield from matrix(n)
        yield (2, 4 * outputs)

    yield from layer(1, 32, 3)
    inputs = 32
    for outputs, count in zip((32, 64, 128, 256), (3, 4, 6, 3)):
        for _ in range(count):
            yield from layer(inputs, outputs, 3)
            yield from layer(outputs, outputs, 3)
            if inputs != outputs:
                yield from layer(inputs, outputs, 1)
            inputs = outputs


def model(bundle):
    manifest = json.loads(PIN.read_bytes())
    if manifest["revision"] != REVISION:
        raise ValueError("unknown graph revision")
    files = {f["path"]: f for f in manifest["files"]}

    def read(name):
        pin = files[BUNDLE + "/" + name]
        return checked(bundle / name, pin["sha256"], pin["byteCount"])

    graph, data = read("model.mil"), read("weights/weight.bin")
    offsets = [int(p.split(b")", 1)[0]) for p in graph.split(b"offset = tensor<uint64, []>(")[1:]]
    if len(offsets) != 117 or struct.unpack_from("<II", data) != (117, 2):
        raise ValueError("unexpected weight container")
    cursor = 64
    for offset, (kind, size) in zip(offsets, blocks(), strict=True):
        if offset != cursor or struct.unpack_from("<IIQQ", data, offset) != (
                0xDEADBEEF, kind, size, offset + 64):
            raise ValueError("unexpected weight block")
        cursor += 64 + (size + 63) // 64 * 64
    if cursor != len(data):
        raise ValueError("incomplete graph")
    return data


def label(turns, section):
    voices = {name for name, lo, hi in turns if lo < section[1] and hi > section[0]}
    return next(iter(voices)) if len(voices) == 1 else None


def reference(score):
    values = score.get("whole"), score.get("best")
    if not all(isinstance(v, (float, int)) and math.isfinite(v) and abs(v) <= 1 for v in values):
        raise ValueError("missing reference score")
    if score["keep"] != (values[1] >= 0.20) or values[1] < values[0]:
        raise ValueError("unexpected reference decision")
    return [*values, score["keep"]]


def pilot(root):
    saved = {name: checked(root / name, digest) for name, digest in FROZEN.items()}
    plan = json.loads(saved["plan.json"])
    hashes = json.loads(saved["hashes.json"])
    truth = json.loads(saved["truth.json"])
    rows = {r["id"]: r for r in map(json.loads, saved["observations.jsonl"].splitlines())}
    groups = []
    for case in plan["takes"]:
        key, names = case["id"], case["profiles"]
        if truth[key]["kind"] != "switch":
            continue
        row = rows[key]
        turns = [(part["voice"], round(part["start"] * 16000), round(part["end"] * 16000))
                 for part in truth[key]["turns"]]
        sections = []
        for i, bounds in enumerate(row["sections"]):
            who = label(turns, bounds)
            if who is None or any(row["phrase"][p][i]["reason"] == "tooShort" for p in names):
                continue
            sections.append(dict(bounds=bounds, role=names.index(who),
                                 scores=[reference(row["phrase"][p][i]) for p in names]))
        groups.append(dict(enroll=[plan["enroll"][p] for p in names],
                           seconds=[row["enrolled"][p] for p in names],
                           query=key, sections=sections,
                           whole=[reference(row["whole"][p]) for p in names]))
    if len(groups) != 6:
        raise ValueError("unexpected pilot")
    return groups, hashes


def audit(groups):
    # Choose by duration before reading scores, exactly one isolated section per role.
    ranked = separated = absent = complete = 0
    for case in groups:
        if {s["role"] for s in case["sections"]} != {0, 1}:
            continue
        complete += 1
        pair = [max((s for s in case["sections"] if s["role"] == role),
                    key=lambda s: s["bounds"][1] - s["bounds"][0]) for role in (0, 1)]
        ranked += all(s["scores"][i][0] > s["scores"][1-i][0] for i, s in enumerate(pair))
        separated += all(s["scores"][i][2] and not s["scores"][1-i][2]
                         for i, s in enumerate(pair))
        absent += any(s["scores"][2][2] for s in pair)
    print(f"Saved Swift, {complete}/{len(groups)} pairs isolated. Correct whole-score ranking {ranked}, "
          f"both decisions separated {separated}, absent accepted on either {absent}.")


def boundaries(root):
    """Test whether every false match could have included another owner turn."""
    truth = json.loads(checked(root / "truth.json", FROZEN["truth.json"]))
    data = checked(root / "observations.jsonl", FROZEN["observations.jsonl"])
    mixed = isolated = unscored = 0
    for row in map(json.loads, data.splitlines()):
        case = truth[row["id"]]
        if case["kind"] != "pause":
            continue
        turns = [(part["voice"], round(part["start"] * 16000), round(part["end"] * 16000))
                 for part in case["turns"]]
        _, start, end = turns[1]
        for bounds, verdict in zip(row["sections"], row["phrase"][case["owner"]], strict=True):
            if bounds[0] >= end or bounds[1] <= start or not verdict["keep"]:
                continue
            if "best" not in verdict:
                unscored += 1
            elif label(turns, bounds) is None:
                mixed += 1
            else:
                isolated += 1
    print(f"Pause sections touching B kept for A. Scored B-only {isolated}, "
          f"scored mixed {mixed}, unscored {unscored}.")


def tone_control():
    """Analytic check of the three enrollment conditions, without any inference.

    Two tones with a common period of 80 samples. Every 160-sample hop sees
    exactly the same 400 samples, so only one spectrum needs evaluating.
    """
    period = [0.1 * (math.sin(math.tau * i / 80) + math.sin(math.tau * i / 40))
              for i in range(80)]
    frame = period * 5
    rms = math.sqrt(sum(x * x for x in frame) / 400 + 1e-12)
    window = [x * (0.5 - 0.5 * math.cos(math.tau * i / 399)) for i, x in enumerate(frame)]

    def power(lo, hi):
        bins = [k for k in range(257) if lo <= k * 16000 / 512 <= hi]
        return sum(abs(sum(x * cmath.exp(-1j * math.tau * k * i / 512)
                           for i, x in enumerate(window))) ** 2 + 1e-12 for k in bins) / len(bins)

    frames = 1 + (192320 - 400) // 160
    seconds = frames / 100 if rms >= max(0.2 * rms, 1e-4) else 0
    return seconds, 20 * math.log10(rms), power(80, 450) / max(power(1500, 6000), 1e-12)


def stage(dest, root, weights, case, hashes):
    # All temporary Cargo files, audio and model bytes stay outside the checkout.
    dest = dest.resolve()
    if dest.is_relative_to(REPO) or not dest.is_relative_to(Path("/tmp").resolve()):
        raise ValueError("use a new private directory under /tmp")
    dest.mkdir(mode=0o700, exist_ok=False)
    (dest / "weight.bin").write_bytes(weights)
    (dest / "case.json").write_text(json.dumps(case, sort_keys=True))
    for key in [case["query"], *sum(case["enroll"], [])]:
        if not re.fullmatch(r"(take-\d+|g\d+[abc]-\d+)", key):
            raise ValueError("invalid input key")
        name = key + ".f32"
        (dest / name).write_bytes(checked(root / name, hashes[key]))
    # Keep the existing crate and dev dependencies intact, without the desktop workspace.
    core = dest / "core/ramble-core"
    shutil.copytree(REPO / "core/ramble-core/src", core / "src")
    shutil.copyfile(REPO / "core/ramble-core/Cargo.toml", core / "Cargo.toml")
    workspace = (REPO / "Cargo.toml").read_text()
    (dest / "Cargo.toml").write_text(
        '[workspace]\nresolver = "2"\nmembers = ["core/ramble-core"]\n\n'
        + workspace[workspace.index("[workspace.package]"):])
    shutil.copyfile(REPO / "Cargo.lock", dest / "Cargo.lock")
    (core / "examples/portable").mkdir(parents=True)
    for name in ("main.rs", "adapter.rs"):
        shutil.copyfile(HERE / name, core / "examples/portable" / name)
    for name in ("speaker.h", "speaker.c", "unit.c", "run.sh"):
        shutil.copyfile(HERE / name, dest / name)
    lines = [sha256(f.read_bytes()).hexdigest() + "  " + f.relative_to(dest).as_posix()
             for f in sorted(dest.rglob("*")) if f.is_file() and f.name != "Cargo.lock"]
    (dest / "SHA256SUMS").write_text("\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pilot", type=Path)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--stage", type=Path, help="new directory under /tmp, for the lead only")
    args = parser.parse_args()
    groups, hashes = pilot(args.pilot)
    audit(groups)
    boundaries(args.pilot)
    seconds, db, ratio = tone_control()
    print(f"Two tones, analytic control. {seconds:.2f} active seconds, {db:.1f} dBFS, "
          f"voicing ratio {ratio:.3g}.")
    weights = model(args.bundle)
    print("Both file hashes, 117 weight blocks and frozen pilot verified.")
    if args.stage:
        stage(args.stage, args.pilot, weights, groups[0], hashes)
        print("Staged first exposed group. Keep private.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"Input check failed ({type(error).__name__})")
