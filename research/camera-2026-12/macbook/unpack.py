# /// script
# requires-python = ">=3.11"
# dependencies = ["torch", "safetensors", "numpy", "einops"]
# ///
"""Takes the weights and the word pieces out of FLARE's checkpoint, at half precision."""
import sys
from io import BytesIO
from pathlib import Path
from zipfile import ZipFile

home = Path(sys.argv[1])
sys.path[:0] = [str(home / "speechless/script"), str(home / "speechless/Engine")]
import convert_flare

out = home / "flare"
out.mkdir(exist_ok=True)
convert_flare.convert(home / "flare_last.pt", out)


def pieces(node):
    """The sentence-piece model lies somewhere inside the training task's state, as bytes."""
    fields = getattr(node, "fields", None)
    if isinstance(fields, dict):
        for value in fields.values():
            yield from pieces(value)
    elif isinstance(fields, (bytes, bytearray)):
        yield bytes(fields)


with ZipFile(home / "flare_last.pt") as archive:
    state = convert_flare.Index(BytesIO(archive.read("archive/data.pkl"))).load()["task_state"]
found = [b for value in state.values() for b in pieces(value)]
assert len(found) == 1, f"{len(found)} word-piece models found"
(out / "spm.model").write_bytes(found[0])
