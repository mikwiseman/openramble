# `libore` SDK (MIT)

Language bindings and minimal examples for OpenRamble's offline speech recognition
engine (`engine/`, `libore`). Plain C11 core, zero network access, zero telemetry,
zero process spawns, and memory-mapped GGUF weights.

## Build `libore` (static + shared)

```bash
cmake -S engine -B build-ore -DCMAKE_BUILD_TYPE=Release -DORE_BUILD_SHARED=ON
cmake --build build-ore -j
```

This produces:

- `build-ore/libore.a` (static archive)
- `build-ore/libore.dylib` / `build-ore/libore.so` / `build-ore/ore.dll` (shared library)

## C

```bash
cc -O2 -Wall -Wextra -Iengine/include sdk/c/example.c build-ore/libore.a \
   -lpthread -lm -framework Metal -framework Foundation -o ore-example
./ore-example [path/to/model.gguf]
```

## Python (`ctypes`, zero dependencies)

```python
from openramble_ore import OreModel, OreSession, OrePreRoll, OreStream, OreTrie, ore_version

print("libore:", ore_version())

with OrePreRoll(duration_ms=400, sample_rate=16000) as rb:
    rb.push([0.0] * 1600)
    tail = rb.snapshot()

with OreModel("model.gguf") as model, OreSession(model) as session:
    session.set_vocabulary_weighted([("OpenRamble", 1, 1.0), ("ore_trie", 0, 0.7)])
    with OreStream(session) as stream:
        stream.feed(samples)
        snap = stream.flush()
        print(snap.committed)
```

Run tests:

```bash
ORE_LIBRARY_PATH=build-ore/libore.dylib python3 -m unittest sdk/python/test_sdk.py -v
```

## Node.js (ESM + TypeScript definitions)

```js
import { oreVersion, backendCaps, OrePreRoll, OreTrie, OreModel, OreSession, OreStream } from "./sdk/node/index.mjs";

console.log("libore:", await oreVersion());
console.log("backends:", await backendCaps());
```

Run tests:

```bash
ORE_LIBRARY_PATH=build-ore/libore.dylib node sdk/node/test.mjs
```

## Surface summary

- **Models & Sessions**: `ore_model_open`, `ore_session_open`, `ore_run`, `ore_run_pass`
- **Weighted Prefix-Trie Biasing**: `ore_trie_*`, `ore_session_set_vocabulary_weighted`
- **Streaming & Two-Pass Preview**: `ore_stream_open`, `ore_stream_feed`, `ore_stream_peek`, `ore_stream_flush`, `ore_stream_set_fast_session`
- **Real-Time DSP Front End**: `ore_preroll_*`, `ore_dsp_whisper_lift`, `ore_dsp_clean_frame`, `ore_dsp_aec`
- **Single-Pass Multi-Head & Capabilities**: `ore_pass_result`, `ore_backend_probe`, `ore_model_decoder_arch`
