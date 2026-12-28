#!/usr/bin/env python3
"""Compiles engine/shaders/*.comp to SPIR-V and writes src/ore_vulkan_shaders.h.

The header is committed, so building the engine needs no shader compiler.
After changing a shader:  python3 engine/tools/build_shaders.py
CI compiles them again with --check, which compares the instructions.

Needs glslangValidator and spirv-opt (Ubuntu: glslang-tools, spirv-tools).
"""
from __future__ import annotations

import argparse
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ENGINE = Path(__file__).resolve().parent.parent
HEADER = ENGINE / "src" / "ore_vulkan_shaders.h"
SHADERS = [
    ("gemm_q80", "gemm.comp", ["-DWEIGHTS=0"]),
    ("gemm_q4k", "gemm.comp", ["-DWEIGHTS=1"]),
    ("gemm_f32", "gemm.comp", ["-DWEIGHTS=2"]),
] + [(n, f"{n}.comp", []) for n in
     ("norm", "scores", "softmax", "mix", "glu", "depth", "owner", "first", "halve", "pack")]


def compile_all() -> str:
    out = [
        "// ore_vulkan_shaders.h - the shaders of engine/shaders as SPIR-V 1.0.",
        "// Written by tools/build_shaders.py. Change the .comp files, not this one.",
        "#ifndef ORE_VULKAN_SHADERS_H",
        "#define ORE_VULKAN_SHADERS_H",
        "",
        "#include <stdint.h>",
        "",
    ]
    with tempfile.TemporaryDirectory() as tmp:
        for name, file, flags in SHADERS:
            raw, small = Path(tmp) / f"{name}.raw", Path(tmp) / f"{name}.spv"
            subprocess.run(["glslangValidator", "-V", "--quiet", "--target-env", "vulkan1.0", *flags,
                            str(ENGINE / "shaders" / file), "-o", str(raw)], check=True)
            subprocess.run(["spirv-opt", "-O", "--strip-debug", str(raw), "-o", str(small)], check=True)
            words = struct.unpack(f"<{small.stat().st_size // 4}I", small.read_bytes())
            out.append(f"static const uint32_t k_{name}_spv[{len(words)}] = {{")
            for i in range(0, len(words), 10):
                out.append("    " + " ".join(f"0x{w:08x}," for w in words[i:i + 10]))
            out += ["};", ""]
    out += ["#endif  // ORE_VULKAN_SHADERS_H", ""]
    return "\n".join(out)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="fail when the committed header is not what the shaders give")
    args = ap.parse_args()
    text = compile_all()
    if args.check:
        if HEADER.read_text() != text:
            print("engine/src/ore_vulkan_shaders.h is older than the shaders: run engine/tools/build_shaders.py")
            return 1
        return 0
    HEADER.write_text(text)
    print(f"wrote {HEADER.relative_to(ENGINE.parent)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
