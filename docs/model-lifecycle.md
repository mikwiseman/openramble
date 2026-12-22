# Model lifecycle

Ramble downloads its models only after the person asks for them. One download
brings the speech model, OpenRamble Voice 5.1, as a single GGUF file (894 MB on
Mac, Windows and Linux, 489 MB on iPhone and Android), and on Mac, Windows,
Linux and Android the small speaker model (14 MB on the Mac, 7 MB elsewhere).
On iPhone the speaker model is a separate download. The Hebrew model (741 MB,
Mac only) is separate too.

Each committed manifest defines:

- the upstream repository and immutable revision;
- every required relative file path;
- the exact byte count and SHA-256 checksum;
- an optional GitHub Releases mirror for availability.

Downloads first enter a unique staging directory. Every file is checked before
the complete revision is promoted atomically and marked ready. Interrupted,
partial, oversized, missing, or corrupted downloads are never treated as an
installed model.

Changing a model revision or its quantization requires a regenerated manifest,
updated attribution, package tests, offline runtime checks, and a documented
comparison. Changing model quality does not block unrelated application
releases, but no quality claim should be made without matching evidence.

Model release assets are operational dependencies and must remain available
even when application release history is cleaned up.

## Engine residency and reload economics

Ramble's own engine ([`ore`](../engine/README.md)) maps the model file into
memory instead of copying it, and runs it on Metal on Apple silicon and on the
processor on Intel Macs. A warm load took **0.05 s** on an M4 Pro, measured with
a 740 MB model of the same family
([board](../research/ore-bench-2026-12/BOARD.md)). The load of the 894 MB model
in the app has no published measurement yet.

That load needs no managing, which is the point of the number being here.

The Core ML engine of the first versions cost 2.4 GB resident and, far worse,
spent its load time on Core ML program specialization for the Neural Engine —
cached by the OS in `com.apple.e5rt.e5bundlecache`, a cache macOS purges
exactly when memory is short. A purged cache made the next load take **13.5–16
s**. The engine was therefore at its slowest precisely when the machine was
already struggling, and its own 2.4 GB made that struggle likelier.

Almost every automatic lifecycle rule this document used to describe existed to
keep that number away from a person mid-dictation: memory-pressure eviction,
proactive rewarm with settle windows, a pressure gauge readable across
isolations, and jittered respawn backoff for a worker that jetsam had killed.
They are gone, because their cause is. Nothing evicts the engine in reaction
to memory any more; a memory squeeze is the operating system's business.

What remains is simple enough to state in full:

- the model loads when the app becomes ready, and stays loaded until an hour
  passes with no dictation and no recording. Then the app releases it. The
  hour is fixed and has no setting. Nothing releases the engine earlier, and
  there is no memory-pressure eviction, so an 8 GB Mac also keeps the model
  for up to an hour after the last take. Five minutes, the old default, made
  106 of 303 key presses in a week cold; the same week's gaps project about
  one in ten for an hour;
- a take that finds the engine resting reloads it once the take is listening.
  The reload rides under the voice and never competes with the microphone
  start, where the first word lives. A load beside that start made its
  slowest tenth go from 291 to 378 ms in one run and changed nothing in
  another; the load has the whole take to finish either way;
- a stop-time load, if one is still in flight, is waited out and the words are
  inserted normally — the panel says "Waking the model…" rather than claiming
  to transcribe.

On Apple silicon the encoder is pinned to Metal rather than left to the OS.
That costs a little in the best case and removes an entire class of variance:
with an automatic placement the same recording could take a very different path
depending on what else on the Mac wanted the accelerator, which is not
something anyone can explain to the person waiting.