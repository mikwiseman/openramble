"""Selection and checking in fetch.py, on small files made here. No network except a local server."""
from __future__ import annotations

import hashlib
import http.server
import importlib.util
import io
import json
import shutil
import subprocess
import sys
import tarfile
import threading
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))
spec = importlib.util.spec_from_file_location("fetch_tool", HERE / "fetch.py")
F = importlib.util.module_from_spec(spec)
spec.loader.exec_module(F)


@pytest.fixture
def root(tmp_path, monkeypatch):
    """A fresh $DATA_ROOT and lock file."""
    monkeypatch.setattr(F, "DATA_ROOT", tmp_path / "data")
    monkeypatch.setattr(F, "STATE", tmp_path / "data" / ".fetch")
    monkeypatch.setattr(F, "LOCK", tmp_path / "lock.json")
    (tmp_path / "data").mkdir()
    return tmp_path / "data"


def entry(path, data: bytes, **extra):
    return {"path": path, "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), **extra}


# --- choosing files ---------------------------------------------------------------------------

def test_spread_order_is_a_permutation_whose_prefixes_spread():
    assert F.spread_order(8) == [0, 4, 2, 6, 1, 5, 3, 7]
    for n in (1, 2, 5, 13, 500):
        order = F.spread_order(n)
        assert sorted(order) == list(range(n))
    first_four = F.spread_order(100)[:4]
    assert first_four == [0, 50, 25, 75]          # never the first files of a shard


def test_spread_takes_from_groups_in_proportion_to_their_bytes():
    unit = lambda size: [{"size": size}]          # noqa: E731
    units = [("big", f"{i:03d}", unit(10)) for i in range(30)] + [("small", f"{i:03d}", unit(10)) for i in range(10)]
    order = F.spread(units)
    big = {id(x[2]) for x in units[:30]}
    groups = ["big" if id(u) in big else "small" for u in order[:8]]
    assert groups.count("big") == 6 and groups.count("small") == 2


def yodas_like(shards=("ru000", "ru001"), numbers=8):
    out = []
    for shard in shards:
        for number in range(numbers):
            for folder in ("asr_only", "ast"):
                name = f"data/{shard}/{folder}/{number:08d}.parquet"
                out.append({"path": f"yodas-granary/{name}", "size": 100, "hf": ["dataset", "r", "v", name], "hours": 1.0})
    return out


RULE = {"group": r"^data/(\w+)/", "unit": r"^data/(\w+)/\w+/(\d+)\.parquet$"}


def test_select_reaches_the_hours_keeps_units_whole_and_spreads_over_shards():
    chosen = F.select(yodas_like(), {**RULE, "hours": 6})
    names = [f["hf"][3] for f in chosen]
    assert sum(f["hours"] for f in chosen) == 6
    pairs = {n.replace("/asr_only/", "/X/").replace("/ast/", "/X/") for n in names}
    assert len(pairs) == 3 and len(names) == 6         # three file numbers, each in both folders
    assert {n.split("/")[1] for n in names} == {"ru000", "ru001"}
    assert "data/ru000/asr_only/00000001.parquet" not in names   # not the neighbour of file 0


def test_a_larger_target_only_adds_files():
    small = [f["path"] for f in F.select(yodas_like(), {**RULE, "hours": 4})]
    large = [f["path"] for f in F.select(yodas_like(), {**RULE, "hours": 20})]
    assert large[:len(small)] == small


def test_select_takes_everything_when_the_target_is_more_than_there_is():
    everything = yodas_like()
    assert len(F.select(everything, {**RULE, "hours": 10_000})) == len(everything)


def test_first_hours_takes_whole_units_and_the_files_without_hours():
    files = [{"path": "LICENSE", "size": 1}, {"path": "a/audio.m4a", "size": 1, "hours": 2.0},
             {"path": "a/text.json", "size": 1}, {"path": "b/audio.m4a", "size": 1, "hours": 2.0},
             {"path": "b/text.json", "size": 1}]
    assert [f["path"] for f in F.first_hours(files, 1, "x")] == ["LICENSE", "a/audio.m4a", "a/text.json"]
    assert [f["path"] for f in F.first_hours(files, 0, "x")] == ["LICENSE"]
    with pytest.raises(RuntimeError):
        F.first_hours([{"path": "model.bin", "size": 1}], 1, "x")


def test_glob_star_stays_in_one_folder():
    assert F.glob_match("config.json", "*.json")
    assert not F.glob_match("free/A100/x.json", "*.json")
    assert F.glob_match("free/A100/x.json", "**")
    assert F.glob_match("data/ru000/ast/00000001.parquet", "data/*/*/*.parquet")


# --- checking files ---------------------------------------------------------------------------

def test_hashes_catch_a_wrong_sha256_md5_and_git_blob():
    data = b"hello\n"
    good = entry("x", data, md5=hashlib.md5(data).hexdigest())
    hashes = F.Hashes(good)
    hashes.update(data)
    assert hashes.problem() is None
    bad = F.Hashes({**good, "sha256": "0" * 64})
    bad.update(data)
    assert "sha256" in bad.problem()
    # git's own blob id of "hello\n"
    blob = {"path": "x", "size": len(data), "git_sha1": "ce013625030ba8dba906f756967f9e9ca394464a"}
    hashes = F.Hashes(blob)
    hashes.update(data)
    assert hashes.problem() is None
    hashes = F.Hashes(blob)
    hashes.update(b"hellO\n")
    assert "git sha1" in hashes.problem()


def test_a_present_file_is_checked_once_and_then_trusted(root):
    data = b"a" * 1000
    f = entry("set/a.bin", data)
    (root / "set").mkdir()
    (root / "set/a.bin").write_bytes(data)
    assert F.ensure(f, F.Done(), can_download=False) == "checked"
    assert F.ensure(f, F.Done(), can_download=False) == "had"      # a fresh run reads done.jsonl
    (root / "set/a.bin").write_bytes(b"b" * 1000)                   # changed: the mtime no longer matches
    with pytest.raises(RuntimeError, match="sha256"):
        F.ensure(f, F.Done(), can_download=False)


def test_a_url_file_records_its_first_sha256(root):
    data = b"first time"
    f = {"path": "u.bin", "size": len(data), "sha256": None, "urls": ["http://unused"]}
    (root / "u.bin").write_bytes(data)
    F.ensure(f, F.Done(), can_download=True)
    assert f["sha256"] == hashlib.sha256(data).hexdigest()


# --- downloading from a local server with ranges -------------------------------------------------

class Ranged(http.server.BaseHTTPRequestHandler):
    body = b""
    seen: list = []

    def do_GET(self):
        start = 0
        if "Range" in self.headers:
            start = int(self.headers["Range"].split("=")[1].split("-")[0])
        Ranged.seen.append(start)
        self.send_response(206 if start else 200)
        self.send_header("Content-Length", str(len(self.body) - start))
        if start:
            self.send_header("Content-Range", f"bytes {start}-{len(self.body) - 1}/{len(self.body)}")
        self.end_headers()
        self.wfile.write(self.body[start:])

    def log_message(self, *args):
        pass


@pytest.fixture
def server():
    Ranged.body = bytes(range(256)) * 4000
    Ranged.seen = []
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Ranged)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}/file"
    httpd.shutdown()


def test_download_resumes_a_part_file_and_checks_the_whole(root, server):
    f = {**entry("d/file.bin", Ranged.body), "urls": [server]}
    target = root / "d/file.bin"
    target.parent.mkdir()
    (root / "d/file.bin.part").write_bytes(Ranged.body[:300_000])
    assert F.ensure(f, F.Done(), can_download=True) == "downloaded"
    assert Ranged.seen == [300_000]
    assert target.read_bytes() == Ranged.body and not (root / "d/file.bin.part").exists()
    assert F.ensure(f, F.Done(), can_download=True) == "had"
    assert Ranged.seen == [300_000]                                  # the second run asked nothing


def test_a_download_with_the_wrong_checksum_is_refused(root, server, monkeypatch):
    monkeypatch.setattr(F, "ATTEMPTS", 2)
    monkeypatch.setattr(F.time, "sleep", lambda s: None)
    f = {"path": "d/file.bin", "size": len(Ranged.body), "sha256": "0" * 64, "urls": [server]}
    with pytest.raises(RuntimeError, match="gave up"):
        F.ensure(f, F.Done(), can_download=True)
    assert not (root / "d/file.bin").exists()


# --- unpacking and verify -----------------------------------------------------------------------

def test_a_tar_is_unpacked_recorded_deleted_and_verified(root):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
        for name, data in (("./set/a.wav", b"aaaa"), ("./set/sub/b.txt", b"bb")):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    data = buffer.getvalue()
    (root / "s").mkdir()
    (root / "s/x.tar.gz").write_bytes(data)
    f = entry("s/x.tar.gz", data, unpack_to="s/out")
    done = F.Done()
    F.ensure(f, done, can_download=False)
    F.unpack_all([f], done)
    assert (root / "s/out/set/sub/b.txt").read_bytes() == b"bb" and not (root / "s/x.tar.gz").exists()
    assert F.Done().has(f)
    lock = {"sources": {"s": {"spec": {}, "files": [f]}}}
    assert F.verify(lock, [], 2) is True
    (root / "s/out/set/a.wav").unlink()
    assert F.verify(lock, [], 2) is False


@pytest.mark.skipif(not shutil.which("zip"), reason="needs zip")
def test_a_split_zip_is_joined_and_unpacked(root):
    work = root / "z"
    work.mkdir()
    (work / "FSD.dev_audio").mkdir()
    payload = bytes(range(256)) * 2000
    for i in range(3):
        (work / f"FSD.dev_audio/{i}.wav").write_bytes(payload[i:] + payload[:i])
    subprocess.run(["zip", "-q", "-0", "-r", "-s", "100k", "FSD.dev_audio.zip", "FSD.dev_audio"], cwd=work, check=True)
    shutil.rmtree(work / "FSD.dev_audio")
    parts = sorted(p for p in work.iterdir() if p.name.startswith("FSD.dev_audio.z"))
    assert len(parts) > 2
    files = [entry(f"z/{p.name}", p.read_bytes(), split="z/FSD.dev_audio.zip", unpack_to="z") for p in parts]
    done = F.Done()
    for f in files:
        F.ensure(f, done, can_download=False)
    F.unpack_all(files, done)
    assert (work / "FSD.dev_audio/2.wav").read_bytes() == payload[2:] + payload[:2]
    assert not any(p.exists() for p in parts)
    assert all(F.Done().has(f) for f in files)


def test_fsd50k_keeps_only_cc0_and_cc_by_clips(root):
    meta = root / "fsd50k/FSD50K.metadata"
    meta.mkdir(parents=True)
    licenses = {"1": "http://creativecommons.org/publicdomain/zero/1.0/", "2": "http://creativecommons.org/licenses/by/3.0/",
                "3": "http://creativecommons.org/licenses/by-nc/3.0/", "4": "http://creativecommons.org/licenses/sampling+/1.0/"}
    for part in ("dev", "eval"):
        (root / f"fsd50k/FSD50K.{part}_audio").mkdir()
        info = {clip: {"license": url, "uploader": "someone"} for clip, url in licenses.items()}
        (meta / f"{part}_clips_info_FSD50K.json").write_text(json.dumps(info))
        for clip in licenses:
            (root / f"fsd50k/FSD50K.{part}_audio/{clip}.wav").write_bytes(b"x")
    F.fsd50k_licenses([], F.Done())
    left = sorted(p.name for p in (root / "fsd50k/FSD50K.dev_audio").iterdir())
    assert left == ["1.wav", "2.wav"]
    kept = json.loads((root / "fsd50k/kept_clips.json").read_text())
    assert sorted(kept) == ["dev/1", "dev/2", "eval/1", "eval/2"]


# --- prune --------------------------------------------------------------------------------------

@pytest.fixture
def batch(root, tmp_path, monkeypatch):
    """A downloaded parquet of three clips, their exports, and a downloaded recording."""
    import numpy as np
    import pyarrow as pa
    import pyarrow.parquet as pq
    import soundfile as sf

    monkeypatch.setattr(F, "TRAIN_ROOT", tmp_path / "train")
    rng = np.random.default_rng(1)
    clips = {name: (rng.standard_normal(16000) * 3000).astype(np.int16) for name in ("a", "b", "c")}

    def wav(samples):
        buffer = io.BytesIO()
        sf.write(buffer, samples, 16000, format="WAV", subtype="PCM_16")
        return buffer.getvalue()

    (root / "y").mkdir()
    table = pa.table({"utt_id": list(clips), "audio": [{"bytes": wav(s), "path": f"{n}.wav"} for n, s in clips.items()]})
    pq.write_table(table, root / "y/0001.parquet")
    exports = tmp_path / "train/audio"
    exports.mkdir(parents=True)
    labelled = []
    for name, samples in clips.items():
        (exports / f"{name}.wav").write_bytes(wav(samples))
        labelled.append({"id": name, "audio": str(exports / f"{name}.wav"), "offset": 0.0, "duration": 1.0,
                         "text": name, "language": "ru", "source": "s", "license": "x", "use": "train"})
    recording = (rng.standard_normal(48000) * 3000).astype(np.int16)
    (root / "y/session.wav").write_bytes(wav(recording))
    for start, name in ((0.0, "r0"), (1.5, "r1")):
        labelled.append({"id": name, "audio": str(root / "y/session.wav"), "offset": start, "duration": 1.0,
                         "text": name, "language": "he", "source": "s", "license": "x", "use": "train"})
    files = [entry("y/0001.parquet", (root / "y/0001.parquet").read_bytes()),
             entry("y/session.wav", (root / "y/session.wav").read_bytes())]
    done = F.Done()
    for f in files:
        F.ensure(f, done, can_download=False)
    return {"files": files, "labelled": labelled, "clips": clips, "recording": recording, "exports": exports}


def test_prune_keeps_the_agreed_clips_as_flac_and_deletes_the_rest(root, batch, tmp_path):
    import soundfile as sf

    kept = [{"id": "a", "text": "teacher a"}, {"id": "r1", "text": "teacher r1"}]
    out = tmp_path / "kept.flac.jsonl"
    summary = F.prune_batch("s", batch["files"], batch["labelled"], kept, out, F.Done(), 2, dry=False)
    rows = F.rows_of(out)
    assert [r["id"] for r in rows] == ["a", "r1"] and all(r["audio"].endswith(".flac") for r in rows)
    assert rows[0]["text"] == "teacher a" and rows[0]["offset"] == 0.0
    a, _ = sf.read(rows[0]["audio"], dtype="int16")
    assert (a == batch["clips"]["a"]).all()                                    # sample for sample
    r1, _ = sf.read(rows[1]["audio"], dtype="int16")
    assert (r1 == batch["recording"][24000:40000]).all()
    assert not (root / "y/0001.parquet").exists() and not (root / "y/session.wav").exists()
    assert not any(batch["exports"].iterdir())
    assert summary["downloaded_pruned"] == 2
    assert all(F.Done().has(f) for f in batch["files"])                        # get will not fetch them again
    lock = {"sources": {"s": {"spec": {}, "files": batch["files"]}}}
    assert F.verify(lock, [], 2) is True


def test_prune_leaves_a_parquet_that_was_not_wholly_labelled(root, batch, tmp_path):
    partial = [r for r in batch["labelled"] if r["id"] != "c"]
    F.prune_batch("s", batch["files"], partial, [{"id": "a"}], tmp_path / "o.jsonl", F.Done(), 2, dry=False)
    assert (root / "y/0001.parquet").exists() and not (root / "y/session.wav").exists()


def test_prune_refuses_test_rows_and_test_folders_and_changes_nothing(root, batch, tmp_path):
    marked = [{**r, "use": "test"} if r["id"] == "b" else r for r in batch["labelled"]]
    with pytest.raises(RuntimeError, match="test"):
        F.prune_batch("s", batch["files"], marked, [{"id": "a"}], tmp_path / "o.jsonl", F.Done(), 2, dry=False)
    (root / "fleurs/data").mkdir(parents=True)
    shutil.copy(batch["exports"] / "b.wav", root / "fleurs/data/b.wav")
    inside = [{**r, "audio": str(root / "fleurs/data/b.wav")} if r["id"] == "b" else r for r in batch["labelled"]]
    with pytest.raises(RuntimeError, match="refused"):
        F.prune_batch("s", batch["files"], inside, [{"id": "a"}], tmp_path / "o.jsonl", F.Done(), 2, dry=False)
    assert (root / "y/0001.parquet").exists() and (root / "fleurs/data/b.wav").exists()
    assert len(list(batch["exports"].iterdir())) == 3 and not (tmp_path / "o.jsonl").exists()


def test_prune_counts_a_converted_copy_beside_a_download_as_the_download(root, tmp_path, monkeypatch):
    import numpy as np
    import soundfile as sf

    monkeypatch.setattr(F, "TRAIN_ROOT", tmp_path / "train")
    (root / "k/100").mkdir(parents=True)
    (root / "k/100/audio.m4a").write_bytes(b"not decoded here")
    sf.write(root / "k/100/audio.wav", np.zeros(32000, dtype=np.int16), 16000, subtype="PCM_16")
    f = entry("k/100/audio.m4a", b"not decoded here")
    F.ensure(f, F.Done(), can_download=False)
    labelled = [{"id": "p", "audio": str(root / "k/100/audio.wav"), "offset": 0.5, "duration": 1.0}]
    F.prune_batch("s", [f], labelled, labelled, tmp_path / "o.jsonl", F.Done(), 1, dry=False)
    assert not (root / "k/100/audio.m4a").exists() and not (root / "k/100/audio.wav").exists()
    assert F.Done().has(f)
