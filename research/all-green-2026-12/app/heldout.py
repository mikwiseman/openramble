"""Deferred headless test. Requires a local clean SVQ mirror and an existing OtherVoices binary."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

for variable in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ[variable] = "1"

HERE = Path(__file__).resolve().parent
PILOT_TRUTH = "fa482e03e618672bb1f4e8bdd6f9e6845f0a3230cb797814cf9ea23df053d2e2"


def check_host(load, releasing, priority):
    if max(load) > 15 or releasing or priority != 19:
        raise SystemExit("Deferred. Require load <=15, no release window and nice 19.")


def guard():
    check_host(os.getloadavg(), (Path.home() / ".openramble/release-window").exists(),
               os.getpriority(os.PRIO_PROCESS, 0))


def guarded_run(command, *, check):
    guard()
    with subprocess.Popen(command) as process:
        try:
            while process.poll() is None:
                guard()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    continue
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
        if check and process.returncode:
            raise SystemExit("Replay interrupted or failed. Do not score partial outputs.")


def add_crowd(pcm, bed):
    """Fixed 12 dB below global RMS, including the gaps. Never consult a turn boundary."""
    import numpy as np
    noise = np.resize(bed, pcm.size)
    rms = lambda x: np.sqrt(np.mean(np.square(x, dtype=np.float64)))
    mixed = pcm + noise * (rms(pcm) / rms(noise) * 10 ** (-12 / 20))
    return (mixed / max(1, np.max(np.abs(mixed)) / 0.95)).astype("<f4")


def variant(source, dest, beds, *, enrollment):
    """Change either whole takes or enrollment inputs, never both in a single contrast."""
    import numpy as np
    from recordings import digest, read_wav
    dest.mkdir(mode=0o700)
    for name in ("plan.json", "truth.json"):
        (dest / name).write_bytes((source / name).read_bytes())
    plan = json.loads((source / "plan.json").read_bytes())
    hashes = json.loads((source / "hashes.json").read_bytes())
    takes = {r["id"] for r in plan["takes"]}
    ids = sorted(set(hashes) - takes if enrollment else takes)
    for idx, key in enumerate(ids):
        guard()
        raw = (source / (key + ".f32")).read_bytes()
        if digest(raw) != hashes[key]:
            raise ValueError("input drift")
        pcm = add_crowd(np.frombuffer(raw, dtype="<f4"), read_wav(beds[idx % len(beds)]))
        (dest / (key + ".f32")).write_bytes(pcm.tobytes())
        hashes[key] = digest(pcm.tobytes())
    for key in set(hashes) - set(ids):
        name = key + ".f32"
        os.link(source / name, dest / name)
    (dest / "hashes.json").write_text(json.dumps(hashes, sort_keys=True))


def score(folder, script, dest):
    guard()
    result = subprocess.run(["node", HERE / script, folder, "--enrollment-aware"],
                            check=True, stdout=subprocess.PIPE)
    # A rejected receipt must not leave an empty audit or truncate an existing one.
    with dest.open("xb") as fh:
        fh.write(result.stdout)


def collect_and_score(root, binary, replay):
    arms = [root / name for name in ("quiet", "clean", "noisy")]
    for folder in arms:
        replay(folder, binary, run=guarded_run)
    for folder in arms:
        score(folder, "margin.cjs", folder / "audit.json")
    score(root, "paired.cjs", root / "paired.json")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--board", type=Path, required=True, help="SVQ with clean test audio")
    parser.add_argument("--crowd", type=Path, required=True, help="local only_babble4 directory")
    parser.add_argument("--pilot", type=Path, required=True)
    parser.add_argument("--binary", type=Path, required=True, help="prebuilt, no build or download")
    args = parser.parse_args()
    guard()
    from recordings import digest, groups, prepare
    from other_voices import replay
    pilot = (args.pilot / "truth.json").read_bytes()
    if digest(pilot) != PILOT_TRUTH:
        raise SystemExit("Need the original frozen pilot for exclusion.")
    exclude = {s for t in json.loads(pilot).values() for s in t["speakers"].values()}
    pool = list(groups(args.board, condition="clean", exclude=exclude))
    selected = {clips[0]["speaker"] for triple in pool for clips in triple}
    if len(selected) != 18 or exclude & selected:
        raise SystemExit("Need 18 independent new speakers.")
    beds = sorted(args.crowd.glob("*.wav"))
    if len(beds) < 2 or not args.binary.is_file() or not os.access(args.binary, os.X_OK):
        raise SystemExit("Missing crowd data or prebuilt replay.")
    for triple in pool:
        for clips in triple:
            for x in clips:
                if not (args.board / "audio" / x["locale"] / "clean" / (x["id"] + ".wav")).is_file():
                    raise SystemExit("Incomplete clean SVQ mirror. No substitute speaker or condition.")
    root = Path(tempfile.mkdtemp(prefix="app-heldout-", dir="/tmp"))
    print(f"Private evidence in {root}", flush=True)
    quiet, clean, noisy = [root / name for name in ("quiet", "clean", "noisy")]
    guard()
    if prepare(args.board, quiet, "full", clean_excluding=exclude) != 174:
        raise ValueError("incomplete test matrix")
    variant(quiet, clean, beds[::2], enrollment=False)
    variant(clean, noisy, beds[1::2], enrollment=True)
    collect_and_score(root, args.binary.resolve(), replay)
    print(f"Completed all three arms. See {root / 'paired.json'}")


if __name__ == "__main__":
    main()
