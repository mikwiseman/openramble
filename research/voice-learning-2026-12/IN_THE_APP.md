# How a lesson could run inside the app

A study of 23 December 2026, read from sources; nothing was built. Two ways were compared. **First choice: MLX Swift in a small helper program beside Ramble.** Gradients in our own
engine stay the second way, if lessons prove useful and the size or the upkeep of MLX hurts.

## MLX Swift in a helper

| | |
|---|---|
| Version read | [0.33.1](https://github.com/ml-explore/mlx-swift/releases) of 7 December 2026, MIT |
| Runs on | macOS 14 and later, as Ramble does; [Apple silicon only](https://github.com/ml-explore/mlx/blob/v0.33.0/CMakeLists.txt#L60) |
| Has what `mlx/` needs | gradients, checkpoints (new in this version), layer norm, convolution, half floats |
| To port | about 740 lines of Python, and `../daily-teach/fold.py` |
| Build | Swift 6.3; [`swift build` cannot make the Metal library, `xcodebuild` can](https://github.com/ml-explore/mlx-swift#xcodebuild), and our DMG is made from an Xcode archive |
| Size | not measured; [a report of 2024](https://github.com/ml-explore/mlx-swift/issues/116) has 7.4 MB for the Metal part and 26 MB of code for two kinds of processor |

Why a helper and not a part of the app: its 4 GB of memory come back when it ends, a fault in it ends the helper and not a dictation, and it can be stopped at once when a key goes down.
Both use the same graphics processor either way, so a lesson has to pause between two clips while someone dictates.

**What our own rules ask for.** MLX Swift compiles code for sockets, which only its distributed mode uses. The helper must be built without it and go through `check-network-surface.sh`
as a binary, or the promise about the network is not checked any more. `build-dmg.sh` and the smoke test refuse a program without an Intel half: a stub or a written exception is needed. Kept
lessons need a paragraph on privacy in the README before they land.

**Who can't learn.** Intel Macs, whichever way. The first whole lesson by the finished helper, on 24 December 2026 on an M4 Pro: 17 minutes and 4.3 GB at its peak (voices 3.0, teacher 4.1, lesson 9.4, test 0.4 minutes). A Mac with 8 GB will take much longer; nobody has tried.

## Gradients in our own engine

Nothing computes backwards in `engine/src` today. The weights need no gradients, only the values do. To write: a forward pass that keeps its values, about seven kernels (the product with
8-bit weights turned round, layer norm, SiLU, attention with distances, GLU, the depthwise convolution, Voice Lock), the joint network and the loss in C, AdamW, and a test of each against finite
differences and against `mlx/`. It adds almost nothing to the size. But a wrong gradient fails silently, and the work would touch the file every dictation on an Apple chip runs through.

## The first three steps

1. **An empty helper with MLX and one gradient**, through the real DMG script, signed and notarized, on macOS 14 and on the newest. Shows size, signing, and what our gates say.
2. **The model and the loss in Swift beside the Python**, on the same public clips: the same loss, gradients as near as half floats allow.
3. **A whole lesson on a Mac with 8 GB while someone dictates.** Shows time, memory, how much a dictation waits, and that stopping halfway loses nothing.
