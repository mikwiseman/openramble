"""Private cache for the engine's whole-recording dump protocol."""
from __future__ import annotations

import hashlib
import json
import os
import platform
import subprocess
import tempfile
import time
from pathlib import Path


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def key(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()


def save(file, content):
    file.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=file.parent, delete=False) as tmp:
        tmp.write(content)
    Path(tmp.name).replace(file)


def parse_dump(text, paths):
    lines = text.splitlines()
    if len(lines) != len(paths):
        raise ValueError(f"Expected {len(paths)} transcripts, got {len(lines)}")
    output = []
    for line, path in zip(lines, paths):
        fields = line.split("\t")
        if len(fields) != 4 or fields[0] != path.name or fields[1] in ("UNREADABLE", "FAILED"):
            raise ValueError(f"Missing, unreadable or out-of-order take at index {len(output)}")
        output.append(fields[1])
    return output


def decode(rows, engine, model, cache, beam=1, *, hebrew_model=None):
    """Retry only missing batches. Reject failures instead of scoring them as silence."""
    start = time.monotonic()
    if hebrew_model is not None:
        # Replay the Mac's optional model choice on the known Hebrew keyboard fixture.
        he = [r for r in rows if r.get("language") == "he"]
        if he:
            others = [r for r in rows if r.get("language") != "he"]
            primary, info = decode(others, engine, model, cache, beam)
            extra, details = decode(he, engine, hebrew_model, cache, beam)
            if details["engine"] != info["engine"]:
                raise ValueError("Decoder changed during replay")
            outputs = {r["id"]: r for r in primary + extra}
            info.update(hebrew_model=details["model"], hebrew_clips=len(he),
                        decoded=info["decoded"] + details["decoded"],
                        elapsed_s=round(time.monotonic() - start, 2))
            return [outputs[r["id"]] for r in rows], info
    env = {k: v for k, v in os.environ.items() if not k.startswith("ORE_")}
    flags = {"ORE_BEAM": str(beam), "ORE_WHOLE": "1"}
    config = dict(engine=sha(engine), model=sha(model), flags=flags, threads=1,
                  system=platform.system(), machine=platform.machine())
    folder = cache / key(config)
    paths = [Path(row["path"]) for row in rows]
    if any(any(c in str(p) for c in "\t\r\n") for p in paths):
        raise ValueError("Invalid path in list")
    hashes = [sha(p) for p in paths]
    missing = {h: p for h, p in zip(hashes, paths) if not (folder / h).exists()}
    todo = list(missing)
    for begin in range(0, len(todo), 32):
        chunk = todo[begin:begin + 32]
        batch = [missing[h] for h in chunk]
        with tempfile.NamedTemporaryFile("w") as wavs:
            wavs.writelines(f"{p}\n" for p in batch)
            wavs.flush()
            run = subprocess.run([str(engine.resolve()), "dump", str(model), wavs.name, "1"],
                                 capture_output=True, text=True, env={**env, **flags}, check=True)
        for h, transcript in zip(chunk, parse_dump(run.stdout, batch)):
            save(folder / h, json.dumps(transcript, ensure_ascii=False))
        print(f"Decoded {begin + len(chunk)} / {len(todo)}", flush=True)
    output = [dict(id=row["id"], audio_sha256=h, text=json.loads((folder / h).read_text()))
              for row, h in zip(rows, hashes)]
    return output, dict(**config, decoded=len(todo), elapsed_s=round(time.monotonic() - start, 2))
