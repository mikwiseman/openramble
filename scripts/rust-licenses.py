#!/usr/bin/env python3
"""The licences of all Rust libraries in the Mac app, in one file that lies in the app.

    scripts/rust-licenses.py FILE

Asks cargo what `core/ramble-ffi` is linked with, so nobody has to keep a list. What
only runs while the app is built is not in it. A library without a licence stops it.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROGRAM = "ramble-ffi"
MACS = ("aarch64-apple-darwin", "x86_64-apple-darwin")
# These come without the text of their licence.
WITHOUT_TEXT = {"MPL-2.0": ROOT / "licenses/MPL-2.0.txt"}
LINE = "=" * 78
ABOUT = """Rust libraries in Ramble for the Mac, and their licences

Where a library may be used under one of several licences, Ramble uses it under the MIT
licence. All of them are used unchanged, and their source is at the address behind the name."""


def cargo(*words: str) -> str:
    return subprocess.run(["cargo", *words, "--locked"], cwd=ROOT, check=True, stdout=subprocess.PIPE, text=True).stdout


def linked() -> list[dict]:
    on = [word for mac in MACS for word in ("--target", mac)]
    tree = cargo("tree", "--package", PROGRAM, "--edges", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}", *on)
    names = {tuple(line.split()[:2]) for line in tree.splitlines() if line.strip()}
    return sorted((one for one in json.loads(cargo("metadata", "--format-version", "1"))["packages"]
                   if one["source"] and (one["name"], f"v{one['version']}") in names),
                  key=lambda one: (one["name"], one["version"]))


def text_of(folder: Path, license: str) -> str:
    papers = sorted(path for path in folder.iterdir()
                    if path.is_file() and path.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE")))
    if any("MIT" in path.name.upper() for path in papers):
        # The others are the ones to choose from, but for letters and their properties.
        papers = [path for path in papers if any(word in path.name.upper() for word in ("MIT", "UNICODE", "NOTICE"))]
    if not papers and license in WITHOUT_TEXT:
        papers = [WITHOUT_TEXT[license]]
    if not papers:
        raise SystemExit(f"No licence in {folder.name} ({license}).")
    return "\n\n".join(path.read_text(errors="replace").strip() for path in papers)


def file_for(libraries: list[dict]) -> str:
    """Libraries with the very same text share it."""
    same: dict[str, list[str]] = {}
    for one in libraries:
        text = text_of(Path(one["manifest_path"]).parent, one["license"] or "")
        about = f"{one['name']} {one['version']} ({one['license']})  {one['repository'] or 'https://crates.io/crates/' + one['name']}"
        same.setdefault(text, []).append(about)
    return f"\n\n{LINE}\n\n".join([ABOUT, *("\n".join(names) + "\n\n" + text for text, names in same.items())]) + "\n"


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1].startswith("-"):
        raise SystemExit(__doc__)
    libraries = linked()
    if not libraries:
        raise SystemExit(f"cargo names no library in {PROGRAM}.")
    Path(sys.argv[1]).write_text(file_for(libraries))
    print(f"  the licences of {len(libraries)} Rust libraries")
