#!/usr/bin/env python3
"""Download every dataset, test set and model the training needs, pinned and checked.

    $TRAIN_PY fetch/fetch.py plan                      pin what lock.json lacks; hours, files, GB, licenses, disk
    $TRAIN_PY fetch/fetch.py get <source>... [--hours H] [--only REGEX] [--workers N] [--dry-run]
    $TRAIN_PY fetch/fetch.py get all
    $TRAIN_PY fetch/fetch.py verify [<source>...]      hash everything on disk again
    $TRAIN_PY fetch/fetch.py manual                    what Mik must do by hand
    $TRAIN_PY fetch/fetch.py prune <source> --labelled M --keep K [--dry-run]
                                                       after labelling: keep the agreed clips as FLAC, delete the rest

Everything lands under $DATA_ROOT (default $TRAIN_ROOT/data), except what the program's own
scripts already place: Ultra in $HF_HOME (train/fetch.py), the teachers (label/teachers.py)
and the Russian board (boards/fetch_ru.py). sources.py says what each source is.

lock.json holds every chosen file with its size and checksum. A Hugging Face file is pinned by
the repository's revision and checked against the sha256 the tree API reports. A URL file is
pinned by URL and size; its sha256 is written to the lock the first time and checked after.
`get` reads only the lock, so a server downloads exactly the files chosen on the Mac.

Downloads resume from a .part file, run in parallel, and retry with growing waits. A file that
passed its check is noted in $DATA_ROOT/.fetch/done.jsonl, so a second run does nothing.
Archives are unpacked where the builders in data/build.py look, and then deleted; the size of
every unpacked file is kept so `verify` can still check them. A source with `keep` unpacks only
the members that match it (one microphone of an array recording). HF_TOKEN is read from the
environment and sent only to huggingface.co.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import heapq
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import threading
import time
import urllib.parse
import zipfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from math import gcd
from pathlib import Path

import requests

import sources as S

HERE = Path(__file__).resolve().parent
TRAIN = HERE.parent
VOICE = TRAIN.parent
LOCK = HERE / "lock.json"
TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
DATA_ROOT = Path(os.environ.get("DATA_ROOT", TRAIN_ROOT / "data"))
HF_HOME = Path(os.environ.get("HF_HOME", TRAIN_ROOT / "hf"))
STATE = DATA_ROOT / ".fetch"
TOKEN = os.environ.get("HF_TOKEN") or None
AUDIO = r"\.(parquet|wav|flac|m4a|mp3|opus|ogg|tar|tgz|tar\.gz)$"
ATTEMPTS = 8
CHUNK = 1 << 23

_local = threading.local()
_print = threading.Lock()


def say(*parts) -> None:
    with _print:
        print(*parts, flush=True)


def session() -> requests.Session:
    if not hasattr(_local, "session"):
        _local.session = requests.Session()
        _local.session.headers["User-Agent"] = "openramble-fetch"
    return _local.session


def http(method: str, url: str, **kwargs) -> requests.Response:
    """One request, with HF_TOKEN for huggingface.co only (requests drops it on a redirect to
    another host), and patience when a server says it is busy."""
    headers = dict(kwargs.pop("headers", {}))
    timeout = kwargs.pop("timeout", (30, 120))
    if TOKEN and urllib.parse.urlparse(url).hostname == "huggingface.co":
        headers["Authorization"] = f"Bearer {TOKEN}"
    for wait in (30, 60, 120, 240, 300, 300, 300):
        response = session().request(method, url, headers=headers, timeout=timeout, **kwargs)
        if response.status_code not in (429, 503):
            return response
        pause = int(response.headers.get("Retry-After") or wait)
        say(f"  {urllib.parse.urlparse(url).hostname} says {response.status_code}; waiting {pause} s")
        response.close()
        time.sleep(pause)
    return response


# ---------------------------------------------------------------------------------------------
# Paths. A path in the lock is under $DATA_ROOT unless it starts with ~/ or $HF_HOME/.

def local(path: str) -> Path:
    if path.startswith("~/"):
        return Path.home() / path[2:]
    if path.startswith("$HF_HOME/"):
        return HF_HOME / path[len("$HF_HOME/"):]
    return DATA_ROOT / path


def home_relative(path: Path) -> str:
    path = Path(path)
    return "~/" + str(path.relative_to(Path.home())) if path.is_relative_to(Path.home()) else str(path)


# ---------------------------------------------------------------------------------------------
# Listing what a source holds.

def glob_match(path: str, pattern: str) -> bool:
    """A glob in which * stays inside one folder and ** crosses folders."""
    regex = re.escape(pattern).replace(r"\*\*", ".*").replace(r"\*", "[^/]*").replace(r"\?", "[^/]")
    return re.fullmatch(regex, path) is not None


def hf_url(kind: str, repo: str, revision: str, path: str) -> str:
    prefix = "datasets/" if kind == "dataset" else ""
    return f"https://huggingface.co/{prefix}{repo}/resolve/{revision}/{urllib.parse.quote(path)}"


def hf_tree(kind: str, repo: str, revision: str, path: str = "") -> list[dict]:
    """Every file under `path` at `revision`, from the tree API, following its pages."""
    url = f"https://huggingface.co/api/{kind}s/{repo}/tree/{revision}/{urllib.parse.quote(path)}".rstrip("/")
    url += "?recursive=true&expand=false"
    files = []
    while url:
        response = http("GET", url)
        if response.status_code != 200:
            raise RuntimeError(f"{repo}@{revision[:8]} {path or '/'}: the tree API answered {response.status_code}")
        files += [e for e in response.json() if e["type"] == "file"]
        url = response.links.get("next", {}).get("url")
    return files


def hf_entries(part: dict) -> list[dict]:
    """The files of one repository part, as lock entries. A gated repository shows its sha256
    only to a token that accepted its terms; without one the sha256 is left empty for now."""
    seen, out = set(), []
    for path in part["paths"]:
        for e in hf_tree(part["type"], part["repo"], part["revision"], path):
            name = e["path"]
            if name in seen or not any(glob_match(name, g) for g in part["include"] or ["**"]) \
                    or any(glob_match(name, g) for g in part["exclude"]):
                continue
            seen.add(name)
            entry = {"path": f"{part['folder']}/{name}", "size": e["size"],
                     "hf": [part["type"], part["repo"], part["revision"], name]}
            oid = (e.get("lfs") or {}).get("oid")
            if e.get("lfs"):
                entry["sha256"] = oid if oid and "*" not in oid else None
            else:
                entry["git_sha1"] = e["oid"]
            out.append(entry)
    return sorted(out, key=lambda e: e["path"])


PLAIN = {"Accept-Encoding": "identity"}       # the file's own bytes: a server may otherwise send, and count, gzip


def remote_size(url: str) -> int:
    """The size a server states for a file: HEAD, or a one-byte range where HEAD says nothing."""
    response = http("HEAD", url, headers=PLAIN, allow_redirects=True)
    if response.status_code == 200 and response.headers.get("Content-Length"):
        return int(response.headers["Content-Length"])
    response = http("GET", url, headers={**PLAIN, "Range": "bytes=0-0"}, allow_redirects=True, stream=True)
    response.close()
    match = re.search(r"/(\d+)$", response.headers.get("Content-Range", ""))
    if response.status_code == 206 and match:
        return int(match.group(1))
    raise RuntimeError(f"HTTP {response.status_code} from {urllib.parse.urlparse(response.url).hostname}")


def yandex_href(public_key: str, path: str) -> str:
    """A fresh direct link to a file in a public Yandex Disk folder (the link expires)."""
    response = http("GET", "https://cloud-api.yandex.net/v1/disk/public/resources/download",
                    params={"public_key": public_key, "path": path})
    response.raise_for_status()
    return response.json()["href"]


def url_entries(source: dict) -> list[dict]:
    out = []
    for f in source.get("files", []):
        entry = {"path": f"{source['folder']}/{f['name']}"}
        if "yandex" in f:
            response = http("GET", "https://cloud-api.yandex.net/v1/disk/public/resources",
                            params={"public_key": f["yandex"][0], "path": f["yandex"][1]})
            response.raise_for_status()
            meta = response.json()
            entry.update(size=meta["size"], sha256=meta["sha256"], yandex=f["yandex"])
        else:
            size, errors = None, []
            for url in f["urls"]:
                try:
                    size = remote_size(url)
                    break
                except (RuntimeError, requests.RequestException) as error:
                    errors.append(f"{url}: {error}")
            if not size:
                raise RuntimeError(f"{f['name']}: no mirror answered with a size: {errors}")
            entry.update(size=size, sha256=f.get("sha256"), urls=f["urls"])
        for key in ("hours", "unpack_to"):
            if key in f:
                entry[key] = f[key] if key == "hours" else f"{source['folder']}/{f[key]}"
        out.append(entry)
    if "index" in source:
        index = source["index"]
        page = http("GET", index["url"])
        page.raise_for_status()
        names = sorted(set(re.findall(index["pattern"], page.text)))
        with ThreadPoolExecutor(8) as pool:
            sizes = list(pool.map(lambda n: remote_size(index["url"] + n), names))
        for name, size in zip(names, sizes):
            out.append({"path": f"{source['folder']}/{index['folder']}/{name}", "size": size, "sha256": None,
                        "urls": [index["url"] + name]})
    return out


def zenodo_entries(source: dict) -> list[dict]:
    """A Zenodo record's files with their md5, or only the files `only` names. A split zip (.z01,
    .z02, ..., .zip) is one archive."""
    response = http("GET", f"https://zenodo.org/api/records/{source['record']}")
    response.raise_for_status()
    listed = response.json()["files"]
    if "only" in source:
        missing = set(source["only"]) - {f["key"] for f in listed}
        if missing:
            raise RuntimeError(f"Zenodo record {source['record']} has no file {sorted(missing)}")
        listed = [f for f in listed if f["key"] in source["only"]]
    base = lambda key: re.sub(r"\.(z\d\d|zip)$", "", key)  # noqa: E731
    split = {base(f["key"]) for f in listed if re.search(r"\.z\d\d$", f["key"])}
    out = []
    for f in listed:
        algorithm, _, digest = f["checksum"].partition(":")
        entry = {"path": f"{source['folder']}/{f['key']}", "size": f["size"], "sha256": None,
                 "urls": [f["links"]["self"]]}
        if algorithm == "md5":
            entry["md5"] = digest
        if base(f["key"]) in split:
            entry["split"] = f"{source['folder']}/{base(f['key'])}.zip"
        out.append(entry)
    audio = re.compile(r"\.(z\d\d|zip)$")
    return sorted(out, key=lambda e: (any(e["path"].startswith(p) for p in source.get("hours_by_prefix", {}))
                                      and bool(audio.search(e["path"])), e["path"]))


def script_entries(source: dict) -> list[dict]:
    """Files that the program's own scripts download, at the places those scripts use."""
    if source["kind"] == "ultra":
        pilot = load("pilot_fetch", TRAIN / "fetch.py")
        part = S.hf(pilot.ULTRA_REPO, pilot.ULTRA_REVISION, "", include=pilot.ULTRA_FILES, kind="model")
        return [{**e, "path": snapshot_path(pilot.ULTRA_REPO, pilot.ULTRA_REVISION, e["hf"][3])} for e in hf_entries(part)]
    if source["kind"] == "teachers":
        teachers = load("teachers", TRAIN / "label" / "teachers.py")
        out = []
        for name, (repo, revision, filename, sha256, folder) in teachers.GGUF.items():
            [entry] = hf_entries(S.hf(repo, revision, "", include=[filename], kind="model"))
            if entry["sha256"] != sha256:
                raise RuntimeError(f"{name}: teachers.py pins sha256 {sha256}, the tree API says {entry['sha256']}")
            out.append({**entry, "path": home_relative(Path(folder) / filename)})
        repo, revision = teachers.WHISPER
        out += [{**e, "path": snapshot_path(repo, revision, e["hf"][3])}
                for e in hf_entries(S.hf(repo, revision, "", kind="model"))]
        return out
    if source["kind"] == "ru-board":       # boards/fetch_ru.py names the i-th test file test-<i>.parquet
        out = []
        for part in source["parts"]:
            for index, e in enumerate(hf_entries({**part, "folder": ""})):
                out.append({**e, "path": f"~/.openramble/voice/boards/ru/{part['folder']}/parquet/test-{index}.parquet"})
        return out
    raise ValueError(source["kind"])


def snapshot_path(repo: str, revision: str, name: str) -> str:
    return f"$HF_HOME/hub/models--{repo.replace('/', '--')}/snapshots/{revision}/{name}"


def load(name: str, path: Path):
    """Import one of the program's scripts by its path (fetch.py would otherwise be this file)."""
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# ---------------------------------------------------------------------------------------------
# Choosing files by hours, spread over shards and file numbers.

def spread_order(n: int) -> list[int]:
    """0..n-1 in an order whose every prefix is spread evenly over the range: 0, n/2, n/4,
    3n/4, ... (the bit-reversed fractions of 2^bits >= n, scaled to n; each index once)."""
    bits = max(1, (n - 1).bit_length())
    order = ((int(format(k, f"0{bits}b")[::-1], 2) * n) >> bits for k in range(1 << bits))
    return list(dict.fromkeys(order))


def spread(units: list[tuple[str, str, list[dict]]]) -> list[list[dict]]:
    """Units (group, key, files) in an order whose every prefix takes from each group in
    proportion to the group's bytes, and inside a group from positions spread over the range.
    A unit is the files that must come together (one session, or one file number)."""
    groups: dict[str, list] = {}
    for group, key, files in sorted(units, key=lambda u: (u[0], u[1])):
        groups.setdefault(group, []).append(files)
    queues = {g: [members[i] for i in spread_order(len(members))] for g, members in groups.items()}
    totals = {g: sum(f["size"] for unit in members for f in unit) or 1 for g, members in groups.items()}
    taken, position = dict.fromkeys(groups, 0), dict.fromkeys(groups, 0)
    heap = [(0.0, g) for g in sorted(groups)]
    out = []
    while heap:
        _, g = heapq.heappop(heap)
        unit = queues[g][position[g]]
        position[g] += 1
        taken[g] += sum(f["size"] for f in unit)
        out.append(unit)
        if position[g] < len(queues[g]):
            heapq.heappush(heap, (taken[g] / totals[g], g))
    return out


def select(entries: list[dict], rule: dict) -> list[dict]:
    """The shortest spread prefix with at least rule['hours'] hours, as a flat file list."""
    always = [e for e in entries if rule.get("always") and re.search(rule["always"], e["hf"][3])]
    units: dict[tuple[str, str], list[dict]] = {}
    for e in entries:
        if e in always:
            continue
        name = e["hf"][3]
        group = re.search(rule["group"], name).group(1)
        key = "|".join(re.search(rule["unit"], name).groups()) if rule.get("unit") else name
        units.setdefault((group, key), []).append(e)
    first = rule.get("first")
    ordered = spread([(g, k, sorted(fs, key=lambda f: (not first or not f["path"].endswith(first), f["path"])))
                      for (g, k), fs in units.items()])
    chosen, hours = list(always), 0.0
    for unit in ordered:
        if hours >= rule["hours"]:
            break
        chosen += unit
        hours += sum(f.get("hours", 0) for f in unit)
    return chosen


def with_hours(source: dict, entries: list[dict]) -> list[dict]:
    """Hours of each audio file: a total per path prefix shared by size, or the source's rate,
    or the source's total shared by size."""
    for prefix, hours in source.get("hours_by_prefix", {}).items():
        under = [e for e in entries if e["path"].startswith(prefix)]
        total = sum(e["size"] for e in under)
        for e in under:
            e["hours"] = round(hours * e["size"] / total, 4)
    audio = re.compile(source.get("audio", AUDIO))
    is_audio = [e for e in entries if "hours" not in e and audio.search(e["path"])]
    rate = source.get("mb_per_hour")
    if rate is None and source.get("hours"):
        rate = sum(e["size"] for e in is_audio) / 1e6 / source["hours"]
    if rate:
        for e in is_audio:
            e["hours"] = round(e["size"] / 1e6 / rate, 4)
    return entries


def pin(source: dict) -> list[dict]:
    kind = source["kind"]
    if kind == "hf":
        entries = [e for part in source["parts"] for e in hf_entries(part)]
    elif kind == "url":
        entries = url_entries(source)
    elif kind == "zenodo":
        entries = zenodo_entries(source)
    elif kind == "manual":
        entries = [{"path": f"{source['folder']}/{f['name']}", "size": f["size"], "sha256": f["sha256"],
                    "hours": f["hours"]} for f in source["files"]]
    else:
        entries = script_entries(source)
    entries = with_hours(source, entries)
    if source.get("select"):
        entries = select(entries, source["select"])
    if source.get("unpack"):
        for e in entries:
            if re.search(r"\.(tar|tgz|tar\.gz|zip|rar)$", e["path"]) and "split" not in e:
                e.setdefault("unpack_to", str(Path(e["path"]).parent))
            elif "split" in e:
                e["unpack_to"] = str(Path(e["split"]).parent)
    return entries


# ---------------------------------------------------------------------------------------------
# The lock: one line per file, so a change reads as a change of lines.

def spec(source: dict) -> dict:
    """What decides the files. For the program's own scripts, their pins are part of it."""
    out = {k: v for k, v in source.items() if k not in ("about", "license", "use", "kept_gb")}
    if source["kind"] == "ultra":
        pilot = load("pilot_fetch", TRAIN / "fetch.py")
        out["pins"] = [pilot.ULTRA_REPO, pilot.ULTRA_REVISION, pilot.ULTRA_FILES]
    elif source["kind"] == "teachers":
        teachers = load("teachers", TRAIN / "label" / "teachers.py")
        out["pins"] = [[repo, revision, filename, sha] for repo, revision, filename, sha, _ in teachers.GGUF.values()]
        out["pins"].append(list(teachers.WHISPER))
    return out


def read_lock() -> dict:
    return json.loads(LOCK.read_text()) if LOCK.exists() else {"sources": {}}


def save(lock: dict, *names: str) -> None:
    """Write these sources into lock.json as it is on disk now, so two runs never undo each other."""
    current = read_lock()
    for name in names:
        current["sources"][name] = lock["sources"][name]
    write_lock(current)


def write_lock(lock: dict) -> None:
    lines = ["{", ' "about": "Written by fetch.py plan. Every file get downloads, with its size and checksum.",',
             ' "sources": {']
    names = sorted(lock["sources"])
    for i, name in enumerate(names):
        entry = lock["sources"][name]
        lines.append(f"  {json.dumps(name)}: {{")
        lines.append(f'   "spec": {json.dumps(entry["spec"], ensure_ascii=False)},')
        lines.append('   "files": [')
        files = entry["files"]
        lines += [f"    {json.dumps(f, ensure_ascii=False)}{',' if j < len(files) - 1 else ''}" for j, f in enumerate(files)]
        lines.append("   ]")
        lines.append("  }" + ("," if i < len(names) - 1 else ""))
    lines += [" }", "}"]
    temporary = LOCK.with_suffix(".json.tmp")
    temporary.write_text("\n".join(lines) + "\n")
    temporary.replace(LOCK)


def pinned(lock: dict, source: dict) -> list[dict]:
    """The source's files from the lock, pinned now if the lock lacks them or its spec changed."""
    held = lock["sources"].get(source["name"])
    if held is None or held["spec"] != spec(source):
        say(f"{source['name']}: pinning")
        lock["sources"][source["name"]] = {"spec": spec(source), "files": pin(source)}
        save(lock, source["name"])
    return lock["sources"][source["name"]]["files"]


def fill_gated(lock: dict, source: dict, files: list[dict]) -> None:
    """A gated file's sha256 comes from the tree API once a token is there."""
    missing = [f for f in files if "hf" in f and f.get("sha256", "") is None]
    if not missing:
        return
    if not TOKEN:
        raise RuntimeError(f"{source['name']} is gated: set HF_TOKEN (a token whose account accepted the terms, "
                           f"see `manual`) so its sha256 can be read and its files downloaded")
    for kind, repo, revision in sorted({tuple(f["hf"][:3]) for f in missing}):
        listed = {e["path"]: e.get("lfs", {}).get("oid") for e in hf_tree(kind, repo, revision)}
        for f in missing:
            if f["hf"][1] == repo:
                if not listed.get(f["hf"][3]) or "*" in listed[f["hf"][3]]:
                    raise RuntimeError(f"{repo}: the API still hides the sha256; accept its terms on the dataset page")
                f["sha256"] = listed[f["hf"][3]]
    save(lock, source["name"])


# ---------------------------------------------------------------------------------------------
# What is done: one JSON line per checked file, the last line for a path wins.

class Done:
    def __init__(self):
        self.path = STATE / "done.jsonl"
        self.records: dict[str, dict] = {}
        self.lock = threading.Lock()
        if self.path.exists():
            for line in self.path.read_text().splitlines():
                try:
                    record = json.loads(line)
                except ValueError:
                    continue                      # a line cut off by a crash
                self.records[record["path"]] = record

    def add(self, record: dict) -> None:
        with self.lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            with self.path.open("a") as sink:
                sink.write(json.dumps(record) + "\n")
            self.records[record["path"]] = record

    def has(self, f: dict) -> bool:
        record = self.records.get(f["path"])
        if not record or record.get("identity") != identity(f):
            return False
        if record.get("unpacked") or record.get("pruned"):
            return True
        try:
            stat = local(f["path"]).stat()
        except FileNotFoundError:
            return False
        return stat.st_size == f["size"] and stat.st_mtime_ns == record["mtime_ns"]


def identity(f: dict) -> str:
    return f.get("sha256") or f.get("git_sha1") or f.get("md5") or f"size:{f['size']}"


class Hashes:
    """sha256 always; md5 or git's blob sha1 when the lock knows one to compare with."""

    def __init__(self, f: dict):
        self.f = f
        self.sha256 = hashlib.sha256()
        self.md5 = hashlib.md5() if f.get("md5") else None
        self.git = hashlib.sha1(f"blob {f['size']}\0".encode()) if f.get("git_sha1") else None

    def update(self, data: bytes) -> None:
        for digest in (self.sha256, self.md5, self.git):
            if digest is not None:
                digest.update(data)

    def read(self, path: Path) -> "Hashes":
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(CHUNK), b""):
                self.update(block)
        return self

    def problem(self) -> str | None:
        f, sha256 = self.f, self.sha256.hexdigest()
        if f.get("sha256") and sha256 != f["sha256"]:
            return f"sha256 {sha256}, the lock says {f['sha256']}"
        if self.md5 is not None and self.md5.hexdigest() != f["md5"]:
            return f"md5 {self.md5.hexdigest()}, the source says {f['md5']}"
        if self.git is not None and self.git.hexdigest() != f["git_sha1"]:
            return f"git sha1 {self.git.hexdigest()}, the tree API says {f['git_sha1']}"
        return None


def accept(f: dict, path: Path, hashes: Hashes, done: Done) -> None:
    """Record a checked file. A URL file's first sha256 goes into the lock."""
    if f.get("sha256", "") is None and "hf" not in f:
        f["sha256"] = hashes.sha256.hexdigest()
    done.add({"path": f["path"], "identity": identity(f), "size": f["size"], "mtime_ns": path.stat().st_mtime_ns,
              "sha256": hashes.sha256.hexdigest()})


# ---------------------------------------------------------------------------------------------
# Downloading one file.

def urls_of(f: dict) -> list[str]:
    if "hf" in f:
        return [hf_url(*f["hf"])]
    if "yandex" in f:
        return [yandex_href(*f["yandex"])]
    return f["urls"]


def download(f: dict, path: Path) -> Hashes:
    part = path.with_name(path.name + ".part")
    path.parent.mkdir(parents=True, exist_ok=True)
    error = None
    for attempt in range(ATTEMPTS):
        if attempt:
            time.sleep(min(300, 5 * 2 ** attempt))
        try:
            candidates = urls_of(f)
            url = candidates[attempt % len(candidates)]
            have = part.stat().st_size if part.exists() else 0
            if have > f["size"]:
                part.unlink()
                have = 0
            hashes = Hashes(f).read(part) if have else Hashes(f)
            if have < f["size"]:
                if have:
                    say(f"  {f['path']}: resuming at {have / 1e6:.0f} MB")
                headers = {**PLAIN, "Range": f"bytes={have}-"} if have else dict(PLAIN)
                with http("GET", url, headers=headers, stream=True, timeout=(30, 300)) as response:
                    if have and response.status_code == 200:          # the server ignored the range
                        have, hashes = 0, Hashes(f)
                    elif response.status_code not in (200, 206):
                        raise IOError(f"HTTP {response.status_code} from {urllib.parse.urlparse(url).hostname}")
                    with part.open("ab" if have else "wb") as sink:
                        for block in response.iter_content(1 << 20):
                            sink.write(block)
                            hashes.update(block)
            size = part.stat().st_size
            if size != f["size"]:
                raise IOError(f"{size} bytes, expected {f['size']}")
            problem = hashes.problem()
            if problem:
                part.unlink()
                raise IOError(problem)
            part.replace(path)
            return hashes
        except (requests.RequestException, OSError) as failure:
            error = failure
            say(f"  {f['path']}: attempt {attempt + 1} of {ATTEMPTS}: {failure}")
    raise RuntimeError(f"{f['path']}: gave up after {ATTEMPTS} attempts: {error}")


def ensure(f: dict, done: Done, can_download: bool) -> str:
    """Make one file present and checked. Returns what happened."""
    if done.has(f):
        return "had"
    path = local(f["path"])
    if path.exists() and path.stat().st_size == f["size"]:
        hashes = Hashes(f).read(path)
        if hashes.problem() is None:
            accept(f, path, hashes, done)
            return "checked"
        if not can_download:
            raise RuntimeError(f"{path}: {hashes.problem()}")
        say(f"  {f['path']}: {hashes.problem()}; downloading it again")
        path.unlink()
    if not can_download:
        raise RuntimeError(f"{path} is missing")
    accept(f, path, download(f, path), done)
    return "downloaded"


# ---------------------------------------------------------------------------------------------
# Unpacking, and the FSD50K license filter.

def members_file(archive: str) -> Path:
    return STATE / "unpacked" / (archive.replace("/", "__") + ".json")


def unrar(source: Path, target: Path, wanted, root: Path) -> dict[str, int]:
    """Python's library has no RAR reader; bsdtar (libarchive) has. Unpacks the wanted members
    and returns their sizes. bsdtar refuses a member that would land outside `target`."""
    tool = shutil.which("bsdtar")
    if not tool:
        raise RuntimeError("unpacking a RAR needs bsdtar (sudo apt-get install libarchive-tools; macOS has it)")
    listed = subprocess.run([tool, "-tf", str(source)], capture_output=True, text=True, check=True).stdout
    names = [name for name in listed.splitlines() if not name.endswith("/") and wanted(name)]
    if not names:
        return {}
    listing = source.with_name(source.name + ".names")
    listing.write_text("".join(name + "\n" for name in names))
    subprocess.run([tool, "-xf", str(source), "-C", str(target), "-T", str(listing)], check=True)
    listing.unlink()
    return {str((target / name).resolve().relative_to(root)): (target / name).stat().st_size for name in names}


def unpack(archive: str, files: list[dict], done: Done, keep: str | None = None) -> None:
    """Unpack one archive (or one split zip made of several files) into its unpack_to folder,
    note every unpacked file's size, then delete the archive. With `keep`, only the members
    whose name matches it are unpacked."""
    target = DATA_ROOT / files[0]["unpack_to"]
    target.mkdir(parents=True, exist_ok=True)
    members: dict[str, int] = {}
    source = DATA_ROOT / archive
    joined = None
    say(f"  unpacking {archive} into {target}")
    if len(files) > 1 or "split" in files[0]:              # zip -s 0 joins a split zip into one file
        if not shutil.which("zip"):
            raise RuntimeError("joining a split zip needs `zip` (sudo apt-get install zip)")
        joined = source.with_name(source.stem + ".joined.zip")
        subprocess.run(["zip", "-q", "-s", "0", source.name, "--out", joined.name], cwd=source.parent, check=True)
        source = joined
    root = DATA_ROOT.resolve()
    wanted = (lambda name: re.search(keep, name) is not None) if keep else (lambda name: True)
    if source.name.endswith(".zip"):
        with zipfile.ZipFile(source) as archive_file:
            for info in archive_file.infolist():
                if not wanted(info.filename):
                    continue
                written = Path(archive_file.extract(info, target)).resolve()
                if not info.is_dir():
                    members[str(written.relative_to(root))] = info.file_size
    elif source.name.endswith(".rar"):
        members = unrar(source, target, wanted, root)
    else:
        with tarfile.open(source, "r|*") as archive_file:
            for info in archive_file:
                if not wanted(info.name):
                    continue
                archive_file.extract(info, target, filter="data")
                if info.isfile():
                    members[str((target / info.name).resolve().relative_to(root))] = info.size
    if not members:              # the archive stays, so a wrong `keep` costs no second download
        raise RuntimeError(f"{archive}: nothing was unpacked" + (f"; no member matches {keep!r}" if keep else ""))
    record = members_file(archive)
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps({"archive": archive, "members": members}, indent=0) + "\n")
    for f in files:
        done.add({"path": f["path"], "identity": identity(f), "sha256": f.get("sha256"),
                  "unpacked": str(record.relative_to(DATA_ROOT))})
        local(f["path"]).unlink(missing_ok=True)
    if joined:
        joined.unlink()


def unpack_all(files: list[dict], done: Done, keep: str | None = None) -> None:
    archives: dict[str, list[dict]] = {}
    for f in files:
        if "unpack_to" in f:
            archives.setdefault(f.get("split", f["path"]), []).append(f)
    for archive, group in sorted(archives.items()):
        if all(done.records.get(f["path"], {}).get("unpacked") for f in group):
            continue
        if len(group) > 1 or "split" in group[0]:
            names = {Path(f["path"]).name for f in group}
            if not any(n.endswith(".zip") for n in names) or not all(local(f["path"]).exists() for f in group):
                say(f"  {archive}: waiting for all of its parts")
                continue
        unpack(archive, group, done, keep)


def fsd50k_licenses(files: list[dict], done: Done) -> None:
    """Delete every FSD50K clip whose license is not CC0 or CC BY (by-nc and sampling+ go), and
    keep the license and uploader of the rest in kept_clips.json for the attribution."""
    root = DATA_ROOT / "fsd50k"
    kept_file = root / "kept_clips.json"
    meta = root / "FSD50K.metadata"
    audio = {"dev": root / "FSD50K.dev_audio", "eval": root / "FSD50K.eval_audio"}
    if kept_file.exists() or not meta.exists() or not all(folder.exists() for folder in audio.values()):
        return
    allowed = re.compile(r"creativecommons\.org/(publicdomain/zero/1\.0|licenses/by/\d\.\d)/?$")
    kept, deleted = {}, set()
    for part, folder in audio.items():
        info = json.loads((meta / f"{part}_clips_info_FSD50K.json").read_text())
        for clip, details in info.items():
            wav = folder / f"{clip}.wav"
            if allowed.search(details["license"]):
                kept[f"{part}/{clip}"] = {"license": details["license"], "uploader": details["uploader"]}
            else:
                wav.unlink(missing_ok=True)
                deleted.add(str(wav.resolve().relative_to(DATA_ROOT.resolve())))
    for record_path in (STATE / "unpacked").glob("fsd50k__*.json"):
        record = json.loads(record_path.read_text())
        record["members"] = {k: v for k, v in record["members"].items() if k not in deleted}
        record_path.write_text(json.dumps(record, indent=0) + "\n")
    kept_file.write_text(json.dumps(kept, indent=0) + "\n")
    say(f"  fsd50k: kept {len(kept)} clips under CC0 or CC BY, deleted {len(deleted)}")


def fsd50k_crowd(files: list[dict], done: Done) -> None:
    """Put FSD50K's crowd clips (sources.FSD50K_CROWD_LABELS) that passed the license filter into
    places/fsd50k-crowd/ as hard links, so the place-noise folder holds them without a second
    copy. clips.json there keeps each clip's labels, license and uploader."""
    root = DATA_ROOT / "fsd50k"
    kept_file = root / "kept_clips.json"
    target = DATA_ROOT / "places" / "fsd50k-crowd"
    if (target / "clips.json").exists() or not kept_file.exists():
        return
    kept = json.loads(kept_file.read_text())
    target.mkdir(parents=True, exist_ok=True)
    clips = {}
    for part in ("dev", "eval"):
        with (root / "FSD50K.ground_truth" / f"{part}.csv").open(newline="") as handle:
            for row in csv.DictReader(handle):
                labels = row["labels"].split(",")
                wav = root / f"FSD50K.{part}_audio" / f"{row['fname']}.wav"
                if f"{part}/{row['fname']}" not in kept or not set(labels) & set(S.FSD50K_CROWD_LABELS) \
                        or not wav.exists():
                    continue
                link = target / wav.name
                if not link.exists():
                    try:
                        os.link(wav, link)
                    except OSError:                       # another file system: a copy
                        shutil.copy2(wav, link)
                clips[row["fname"]] = {"labels": labels, **kept[f"{part}/{row['fname']}"]}
    (target / "clips.json").write_text(json.dumps(clips, indent=0) + "\n")
    say(f"  fsd50k: {len(clips)} crowd clips linked into {target}")


def eigenscape_mono(files: list[dict], done: Done) -> None:
    """An EigenScape Lite recording is ten minutes of 4-channel 48 kHz FLAC. Channel 0 (W, what an
    omnidirectional microphone hears) is written as mono 16 kHz FLAC in pieces of 60 seconds under
    <Class>/, and the 4-channel file is deleted. The loader reads a noise file whole, so a piece
    has to be short."""
    import soundfile
    from scipy.signal import resample_poly

    record_path = members_file("places/eigenscape/Lite-EigenScape.zip")
    if not record_path.exists():
        return
    record = json.loads(record_path.read_text())
    root, written = DATA_ROOT.resolve(), 0
    for name in sorted(record["members"]):
        path = DATA_ROOT / name
        match = re.fullmatch(r"(\w+)\.(\d+)\.flac", path.name)
        if not match or not path.exists():
            continue
        del record["members"][name]
        with soundfile.SoundFile(path) as handle:
            rate = handle.samplerate
            common = gcd(16000, rate)
            for index in range(-(-handle.frames // (60 * rate))):
                wave = handle.read(60 * rate, dtype="float32", always_2d=True)[:, 0]
                if rate != 16000:
                    wave = resample_poly(wave, 16000 // common, rate // common)
                piece = path.parent / match.group(1) / f"{path.stem}-{index:02d}.flac"
                piece.parent.mkdir(parents=True, exist_ok=True)
                soundfile.write(str(piece), wave, 16000, format="FLAC", subtype="PCM_16")
                record["members"][str(piece.resolve().relative_to(root))] = piece.stat().st_size
                written += 1
        path.unlink()
    if written:
        record_path.write_text(json.dumps(record, indent=0) + "\n")
        say(f"  eigenscape: {written} mono pieces of up to 60 s under {DATA_ROOT / 'places' / 'eigenscape'}")


def sph_to_flac(files: list[dict], done: Done) -> None:
    """ICSI's channel files are NIST Sphere with Shorten compression, which soundfile cannot read.
    ffmpeg writes the same samples as FLAC beside each, and the Sphere file is deleted. The file
    is then noted the way an unpacked archive is, so `get` does not fetch it again."""
    tool = shutil.which("ffmpeg")
    for f in files:
        path = local(f["path"])
        if path.suffix != ".sph" or not path.exists() or not done.has(f):
            continue
        if not tool:
            raise RuntimeError("converting Sphere files needs ffmpeg (sudo apt-get install ffmpeg)")
        flac = path.with_suffix(".flac")
        part = flac.with_name(flac.name + ".part")
        subprocess.run([tool, "-hide_banner", "-loglevel", "error", "-y", "-i", str(path), "-f", "flac", str(part)],
                       check=True)
        part.replace(flac)
        record = members_file(f["path"])
        record.parent.mkdir(parents=True, exist_ok=True)
        members = {str(flac.resolve().relative_to(DATA_ROOT.resolve())): flac.stat().st_size}
        record.write_text(json.dumps({"archive": f["path"], "members": members}, indent=0) + "\n")
        done.add({"path": f["path"], "identity": identity(f), "sha256": f.get("sha256"),
                  "unpacked": str(record.relative_to(DATA_ROOT))})
        path.unlink()


AFTER = {"fsd50k-licenses": fsd50k_licenses, "fsd50k-crowd": fsd50k_crowd, "eigenscape-mono": eigenscape_mono,
         "sph-to-flac": sph_to_flac}


def after_steps(source: dict) -> list[str]:
    steps = source.get("after") or []
    return [steps] if isinstance(steps, str) else list(steps)


# ---------------------------------------------------------------------------------------------
# Pruning a labelled batch: the clips the teachers agree on stay, as FLAC; the rest is deleted.

ID_COLUMNS = ("utt_id", "id", "audio_id", "uuid")     # a parquet's own clip id: the first it has
PRIVATE = [Path.home() / "Library/Application Support/OpenRamble", Path.home() / ".openramble/lang-bug"]


def rows_of(path: Path) -> list[dict]:
    return [json.loads(line) for line in Path(path).read_text(encoding="utf-8").splitlines() if line.strip()]


def deletable(path: Path) -> bool:
    """Only audio under $DATA_ROOT or $TRAIN_ROOT, never a test set, the Russian board or a
    private recording."""
    path = Path(path).resolve()
    tests = [DATA_ROOT / part["folder"] for s in S.SOURCES if s["use"] == "test" and s["kind"] == "hf"
             for part in s["parts"]] + [DATA_ROOT / s["folder"] for s in S.SOURCES if s["use"] == "test" and "folder" in s]
    never = tests + PRIVATE + [Path.home() / ".openramble/voice/boards", LOCK]
    return (any(path.is_relative_to(root.resolve()) for root in (DATA_ROOT, TRAIN_ROOT))
            and not any(path.is_relative_to(root.resolve()) for root in never))


def parquet_ids(path: Path) -> set[str] | None:
    import pyarrow.parquet as pq

    names = pq.ParquetFile(path).schema_arrow.names
    column = next((c for c in ID_COLUMNS if c in names), None)
    return None if column is None else {str(x) for x in pq.read_table(path, columns=[column]).column(0).to_pylist()}


def kept_path(source: str, clip: str) -> Path:
    digest = hashlib.sha1(clip.encode()).hexdigest()[:2]          # 256 folders, not millions of files in one
    return DATA_ROOT / "kept" / source / digest / (re.sub(r"[^\w.-]", "_", clip) + ".flac")


def write_flac(row: dict, target: Path) -> float:
    """The row's piece of audio as 16 kHz FLAC. A 16-bit, 16 kHz, one-channel source is copied
    sample for sample; anything else is read as the loader reads it and kept at 24 bits."""
    import soundfile

    offset = float(row.get("offset") or 0.0)
    with soundfile.SoundFile(row["audio"]) as handle:
        exact = handle.samplerate == 16000 and handle.channels == 1 and handle.subtype == "PCM_16"
        if exact:
            handle.seek(int(round(offset * 16000)))
            frames = int(round(float(row["duration"]) * 16000)) if row.get("duration") else -1
            wave, subtype = handle.read(frames, dtype="int16"), "PCM_16"
    if not exact:
        sys.path.insert(0, str(TRAIN))
        from data.audio import read_clip

        samples = int(round(float(row["duration"]) * 16000)) if row.get("duration") else None
        wave, subtype = read_clip(row["audio"], offset, samples), "PCM_24"
    target.parent.mkdir(parents=True, exist_ok=True)
    part = target.with_name(target.name + ".part")
    soundfile.write(str(part), wave, 16000, format="FLAC", subtype=subtype)
    part.replace(target)
    return len(wave) / 16000


def prune_batch(name: str, files: list[dict], labelled: list[dict], kept: list[dict], out: Path, done: Done,
                workers: int, dry: bool) -> dict:
    """`labelled` is every clip the teachers labelled in this batch, `kept` the ones to keep.
    Kept clips are written as FLAC under $DATA_ROOT/kept/<source>/ and listed in `out` with the
    same fields and the new audio. Then every file `labelled` names is deleted, and so is every
    downloaded file of the source the batch covers: a parquet whose clip ids were all labelled,
    or a recording that `labelled` names, directly or as a converted copy beside it (same name,
    another extension). Such a file is noted as pruned in done.jsonl, so `get` never fetches it
    again. lock.json is not touched. Nothing is written or deleted when any path fails the checks."""
    if any(r.get("use") == "test" for r in labelled + kept):
        raise RuntimeError("a row is marked use=test: test sets are never pruned")
    by_id = {str(r["id"]): r for r in labelled}
    missing = {str(r["id"]) for r in kept} - set(by_id)
    if missing:
        raise RuntimeError(f"{len(missing)} kept clips are not in the labelled manifest, e.g. {sorted(missing)[:3]}")
    named = {Path(r["audio"]).resolve() for r in labelled}
    covered, left = [], 0
    for f in files:
        path = local(f["path"])
        if not done.has(f) or not path.exists():
            continue
        if path.suffix == ".parquet":
            ids = parquet_ids(path)
            hit = bool(ids) and ids <= set(by_id)
        else:
            hit = path.resolve() in named or any(p.resolve() in named for p in path.parent.glob(path.stem + ".*"))
        if hit:
            covered.append((f, path))
        elif re.search(AUDIO, path.name):
            left += 1
    reads = [Path({**by_id[str(r["id"])], **r}["audio"]) for r in kept]
    refused = [p for p in [*named, *(path for _, path in covered), *reads] if not deletable(p)]
    if refused:
        raise RuntimeError(f"refused: {len(refused)} paths are outside $DATA_ROOT and $TRAIN_ROOT or in a test "
                           f"set, e.g. {refused[0]}")
    doomed = {p for p in named if p.exists()} | {path.resolve() for _, path in covered}
    summary = {"kept": len(kept), "kept_hours": sum(float(r.get("duration") or 0) for r in kept) / 3600,
               "delete_files": len(doomed), "delete_gb": sum(p.stat().st_size for p in doomed) / 1e9,
               "downloaded_pruned": len(covered), "downloaded_left": left}
    if dry:
        return summary
    import soundfile

    def keep(row):
        merged = {**by_id[str(row["id"])], **row}
        target = kept_path(name, str(row["id"]))
        seconds = write_flac(merged, target) if not target.exists() else soundfile.info(str(target)).duration
        return {**row, "audio": str(target), "offset": 0.0, "duration": round(seconds, 6)}

    with ThreadPoolExecutor(workers) as pool:
        written = list(pool.map(keep, kept))
    temporary = out.with_name(out.name + ".tmp")
    temporary.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in written), encoding="utf-8")
    temporary.replace(out)
    for p in doomed:
        p.unlink(missing_ok=True)
    for f, _ in covered:
        done.add({"path": f["path"], "identity": identity(f), "pruned": str(out)})
    summary["kept_gb"] = sum(Path(r["audio"]).stat().st_size for r in written) / 1e9
    return summary


def prune(lock: dict, name: str, labelled: Path, keep: Path, out: Path | None, workers: int, dry: bool) -> None:
    source = source_named(name)
    if source["use"] != "train" or source["kind"] not in ("hf", "url", "zenodo"):
        raise RuntimeError(f"{name} is {source['use']} data from {source['kind']}; prune only thins training audio "
                           f"that fetch.py downloaded")
    if name not in lock["sources"]:
        raise RuntimeError(f"{name} is not pinned")
    out = out or keep.with_name(keep.name.removesuffix(".jsonl") + ".flac.jsonl")
    summary = prune_batch(name, lock["sources"][name]["files"], rows_of(labelled), rows_of(keep), out, Done(),
                          workers, dry)
    where = "" if dry else f" as FLAC, {summary['kept_gb']:.2f} GB, listed in {out}"
    say(f"{name}: {'would keep' if dry else 'kept'} {summary['kept']} clips ({summary['kept_hours']:.1f} h){where}; "
        f"{'would delete' if dry else 'deleted'} {summary['delete_files']} files ({summary['delete_gb']:.2f} GB), "
        f"{summary['downloaded_pruned']} of them downloaded; {summary['downloaded_left']} downloaded files "
        f"were not in this batch and stay")


# ---------------------------------------------------------------------------------------------
# Commands.

def source_named(name: str) -> dict:
    for source in S.SOURCES:
        if source["name"] == name:
            return source
    raise SystemExit(f"no source {name!r}; plan lists them")


def wanted(names: list[str]) -> list[dict]:
    if names == ["all"]:      # the small things the first paid hour needs come first
        return sorted(S.SOURCES, key=lambda s: ["model", "test", "noise", "train"].index(s["use"]))
    out = []
    for name in names:
        out += [source_named(n) for n in S.GROUPS.get(name, [name])]
    return out


def first_hours(files: list[dict], hours: float, name: str) -> list[dict]:
    """The lock's first files up to `hours`: the lock's order is spread, so a prefix is too.
    Files without hours (licenses, transcripts, metadata) that follow a chosen file come along."""
    if not any("hours" in f for f in files):
        raise RuntimeError(f"--hours needs hours per file, and {name} has none")
    out, total = [], 0.0
    for f in files:
        if f.get("hours", 0) > 0 and total >= hours:
            break
        out.append(f)
        total += f.get("hours", 0)
    return out


def run_script(source: dict) -> None:
    """The program's own downloaders, unchanged."""
    if not TOKEN:
        os.environ.setdefault("HF_HUB_DISABLE_IMPLICIT_TOKEN", "1")   # tokens only from the environment
    if source["kind"] == "ultra":
        say(f"  train/fetch.py: Ultra in {load('pilot_fetch', TRAIN / 'fetch.py').ultra_dir()}")
    elif source["kind"] == "teachers":
        say(f"  label/teachers.py fetch --whisper: {load('teachers', TRAIN / 'label' / 'teachers.py').fetch(True)}")
    elif source["kind"] == "ru-board":
        if sys.platform != "darwin":
            say("  boards/fetch_ru.py converts with afconvert, which only macOS has. On the server the board "
                "comes from the Mac with train/server/send_sets.py; only files already here are checked.")
            return
        subprocess.run([sys.executable, str(VOICE / "boards" / "fetch_ru.py"), "--limit", str(S.RU_BOARD_CLIPS)],
                       check=True)


def free_bytes() -> int:
    folder = DATA_ROOT
    while not folder.exists():
        folder = folder.parent
    return shutil.disk_usage(folder).free


def dry_run(name: str, files: list[dict], done: Done) -> bool:
    """Ask each server for the size of every file still to come, and compare it with the lock."""
    todo = [f for f in files if not done.has(f) and not local(f["path"]).exists()]

    def check(f):
        errors = []
        for url in urls_of(f):                 # the mirrors in order, as a download would
            try:
                size = remote_size(url)
            except (requests.RequestException, RuntimeError) as error:
                errors.append(f"{urllib.parse.urlparse(url).hostname}: {error}")
                continue
            return f, None if size == f["size"] else f"{url} says {size} bytes, the lock {f['size']}"
        return f, f"no size: {'; '.join(errors)}"

    bad = 0
    with ThreadPoolExecutor(8) as pool:
        for f, problem in pool.map(check, todo):
            if problem:
                bad += 1
                say(f"  {f['path']}: {problem}")
    say(f"{name}: {len(files) - len(todo)} on disk, {len(todo) - bad} of {len(todo)} to download answered "
        f"with the locked size ({sum(f['size'] for f in todo) / 1e9:.2f} GB)")
    return bad == 0


def get(lock: dict, source: dict, hours: float | None, workers: int, dry: bool, only: str | None = None) -> bool:
    name = source["name"]
    files = pinned(lock, source)
    if hours is not None:
        files = first_hours(files, hours, name)
    if only:
        files = [f for f in files if re.search(only, f["path"])]
        if not files:
            say(f"{name}: no file matches {only!r}")
            return False
    done = Done()
    for f in files:       # a sha256 first seen in a run that stopped before it wrote the lock
        record = done.records.get(f["path"], {})
        if f.get("sha256", "") is None and "hf" not in f and record.get("sha256"):
            f["sha256"] = record["sha256"]
    fetchable = source["kind"] in ("hf", "url", "zenodo")
    away = source["kind"] == "manual" or (source["kind"] == "ru-board" and sys.platform != "darwin")
    if away:              # only what is already here is checked
        placed = [f for f in files if done.has(f) or local(f["path"]).exists()]
        if not placed:
            say(f"{name}: nothing here yet; " + ("see `manual`" if source["kind"] == "manual" else
                "the server gets the board from the Mac with train/server/send_sets.py"))
            return True
        files = placed
    try:
        fill_gated(lock, source, files)
    except RuntimeError as error:
        say(f"{name}: {error}")
        return False
    if dry:
        if source["kind"] == "manual":
            say(f"{name}: manual, nothing to ask a server")
            return True
        return dry_run(name, files, done)
    if not fetchable and not away:
        run_script(source)
    need = sum(f["size"] for f in files if not done.has(f) and not local(f["path"]).exists())
    largest = max((f["size"] for f in files if "unpack_to" in f and not done.has(f)), default=0)
    if fetchable and need + largest > free_bytes():
        say(f"{name}: needs {(need + largest) / 1e9:.1f} GB with room to unpack, {free_bytes() / 1e9:.1f} GB free")
        return False
    say(f"{name}: {len(files)} files, {sum(f['size'] for f in files) / 1e9:.2f} GB, "
        f"{need / 1e9:.2f} GB to download")
    started, counts, failures = time.time(), {}, []
    with ThreadPoolExecutor(workers) as pool:
        jobs = {pool.submit(ensure, f, done, fetchable): f for f in files}
        for number, job in enumerate(as_completed(jobs), 1):
            f = jobs[job]
            try:
                what = job.result()
            except RuntimeError as error:
                failures.append(str(error))
                say(f"  {error}")
                continue
            counts[what] = counts.get(what, 0) + 1
            if what == "downloaded":
                say(f"  [{number}/{len(files)}] {f['path']} {f['size'] / 1e6:.0f} MB")
    save(lock, name)
    if not failures:
        if source.get("unpack"):
            unpack_all(files, done, source.get("keep"))
        for step in after_steps(source):
            AFTER[step](files, done)
    seconds = time.time() - started
    say(f"{name}: {', '.join(f'{n} {k}' for k, n in sorted(counts.items())) or 'nothing'}"
        f"{f', {len(failures)} failed' if failures else ''} in {seconds:.0f} s")
    return not failures


def verify(lock: dict, names: list[str], workers: int) -> bool:
    """Hash every file on disk again; check every unpacked file's size."""
    done = Done()
    selected = [s["name"] for s in wanted(names)] if names else sorted(lock["sources"])
    healthy = True
    for name in selected:
        if name not in lock["sources"]:
            say(f"{name}: not pinned")
            continue
        files = lock["sources"][name]["files"]

        def one(f):
            record = done.records.get(f["path"], {})
            if record.get("pruned") and record.get("identity") == identity(f):
                return "pruned", ""
            if record.get("unpacked") and record.get("identity") == identity(f):
                listed = json.loads((DATA_ROOT / record["unpacked"]).read_text())["members"]
                wrong = [m for m, size in listed.items()
                         if not (DATA_ROOT / m).exists() or (DATA_ROOT / m).stat().st_size != size]
                return "bad" if wrong else "ok", f"{len(wrong)} of {len(listed)} unpacked files missing or changed"
            path = local(f["path"])
            if not path.exists():
                return "absent", ""
            if path.stat().st_size != f["size"]:
                return "bad", f"{path.stat().st_size} bytes, the lock says {f['size']}"
            hashes = Hashes(f).read(path)
            problem = hashes.problem()
            if problem is None and not done.has(f):
                accept(f, path, hashes, done)
            return ("bad", problem) if problem else ("ok", "")

        counts = {"ok": 0, "absent": 0, "bad": 0, "pruned": 0}
        with ThreadPoolExecutor(workers) as pool:
            for f, (state, why) in zip(files, pool.map(one, files)):
                counts[state] += 1
                if state == "bad":
                    healthy = False
                    say(f"  {f['path']}: {why}")
        pruned = f", {counts['pruned']} pruned" if counts["pruned"] else ""
        say(f"{name}: {counts['ok']} ok, {counts['absent']} not downloaded, {counts['bad']} bad{pruned}, of {len(files)}")
        save(lock, name)
    return healthy


def plan(lock: dict) -> None:
    rows, totals = [], {}
    for source in S.SOURCES:
        files = pinned(lock, source)
        size = sum(f["size"] for f in files)
        hours = sum(f.get("hours", 0) for f in files)
        known = any("hours" in f for f in files)
        unknown = [f for f in files if "hours" not in f and re.search(source.get("audio", AUDIO), f["path"])]
        shown = (f"{hours:,.0f}" + ("+?" if unknown else "")) if known else ("-" if source["use"] in ("model", "noise") else "?")
        if "kept_gb" in source:         # only part of each archive is unpacked: what stays, not what is downloaded
            flac = source["kept_gb"] * 1e9
        elif source.get("pcm") and known:
            flac = sum(f["size"] for f in files if not f.get("hours")) + hours * S.FLAC_MB_PER_HOUR * 1e6
        else:
            flac = size
        largest = max((f["size"] for f in files if "unpack_to" in f), default=0)
        rows.append((source["name"], source["use"], shown, len(files), size, flac,
                     source["license"]))
        for key in (source["use"], "all"):
            t = totals.setdefault(key, [0.0, 0, 0, 0, 0])
            t[0] += hours
            t[1] += len(files)
            t[2] += size
            t[3] += flac
            t[4] = max(t[4], largest)
    if TOKEN:
        for source in S.SOURCES:
            try:
                fill_gated(lock, source, lock["sources"][source["name"]]["files"])
            except RuntimeError as error:
                say(f"{source['name']}: {error}")
    print(f"{'source':28} {'use':6} {'hours':>8} {'files':>6} {'GB':>9} {'GB FLAC':>9}  license")
    for name, use, hours, count, size, flac, license in rows:
        print(f"{name:28} {use:6} {hours:>8} {count:>6} {size / 1e9:>9.1f} {flac / 1e9:>9.1f}  {license}")
    print()
    for key in ("train", "test", "noise", "model", "all"):
        hours, count, size, flac, _ = totals[key]
        shown = "-" if key == "model" else f"{hours:,.0f}"
        print(f"{'total ' + key:28} {'':6} {shown:>8} {count:>6} {size / 1e9:>9.1f} {flac / 1e9:>9.1f}")
    largest = totals["all"][4]
    print(f"\nAs downloaded: {totals['all'][2] / 1e12:.2f} TB. With the plain 16-bit audio as FLAC: "
          f"{totals['all'][3] / 1e12:.2f} TB.")
    print(f"Unpacking needs room for the largest archive once more: {largest / 1e9:.0f} GB.")
    partly = [s["name"] for s in S.SOURCES if "kept_gb" in s]
    print(f"{', '.join(partly)}: only part of each archive is unpacked, and GB FLAC is what stays on disk.")
    print("Hours: '?' is not known without a token or a download; '-' is not speech.")


def manual(lock: dict) -> None:
    cv = source_named("commonvoice")
    print("1. Common Voice Scripted Speech 27.0, from the Mozilla Data Collective, signed in as Mik.")
    print(f"   Start at {S.CV_PAGE}, open each dataset below, accept its terms, and download the archive.")
    print("   Put each archive, under exactly this name, into", DATA_ROOT / cv["folder"])
    for f in cv["files"]:
        print(f"     {f['language']:8} {f['name']}  {f['size']:,} bytes  sha256 {f['sha256']}")
    print("   Then run `get commonvoice`: it checks size and sha256 (from Common Voice's own release")
    print(f"   notes) and unpacks to {DATA_ROOT / cv['folder'] / S.CV_RELEASE}/<locale>, which data/build.py reads.")
    print("   If the site names a file differently, rename it; the sha256 decides.")
    print()
    print("2. The ivrit.ai datasets are gated with automatic approval. Signed in to Hugging Face, open each")
    print("   page once and accept the terms, then make a read token and export it as HF_TOKEN:")
    repos = sorted({p["repo"] for s in S.SOURCES if s["name"].startswith("ivrit") for p in s["parts"]})
    for repo in repos:
        print(f"     https://huggingface.co/datasets/{repo}")
    print("   With HF_TOKEN set, `plan` fills in the sha256 the API hides from anonymous readers.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("plan", help="pin what is not pinned, print hours, files, GB and disk")
    g = commands.add_parser("get", help="download sources: names, a group (yodas-granary) or all")
    g.add_argument("sources", nargs="+")
    g.add_argument("--hours", type=float, help="only the lock's first files up to this many hours (a spread sample)")
    g.add_argument("--only", help="only the files whose path in the lock matches this regular expression")
    g.add_argument("--workers", type=int, default=8)
    g.add_argument("--dry-run", action="store_true", help="ask the servers for sizes, download nothing")
    v = commands.add_parser("verify", help="hash every downloaded file again")
    v.add_argument("sources", nargs="*")
    v.add_argument("--workers", type=int, default=8)
    commands.add_parser("manual", help="the steps Mik does by hand")
    r = commands.add_parser("prune", help="after labelling a batch: keep the agreed clips as FLAC, delete the rest")
    r.add_argument("source")
    r.add_argument("--labelled", type=Path, required=True, help="the manifest the teachers labelled")
    r.add_argument("--keep", type=Path, required=True, help="the clips to keep, e.g. merge_ru.py's train.jsonl")
    r.add_argument("--out", type=Path, help="the kept clips' manifest (default: <keep>.flac.jsonl)")
    r.add_argument("--workers", type=int, default=8)
    r.add_argument("--dry-run", action="store_true", help="say what would be kept and deleted, change nothing")
    args = parser.parse_args()

    lock = read_lock()
    if args.command == "plan":
        plan(lock)
        return 0
    if args.command == "manual":
        manual(lock)
        return 0
    if args.command == "verify":
        return 0 if verify(lock, args.sources, args.workers) else 1
    if args.command == "prune":
        try:
            prune(lock, args.source, args.labelled, args.keep, args.out, args.workers, args.dry_run)
        except RuntimeError as error:
            say(f"{args.source}: {error}")
            return 1
        return 0
    healthy = True
    for source in wanted(args.sources):
        try:
            healthy &= get(lock, source, args.hours, args.workers, args.dry_run, args.only)
        except (RuntimeError, requests.RequestException, subprocess.CalledProcessError) as error:
            say(f"{source['name']}: {error}")
            healthy = False
    return 0 if healthy else 1


if __name__ == "__main__":
    raise SystemExit(main())
