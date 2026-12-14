# Offline speaker score reference

This is a one-thread numerical reference for the same masked speaker scores used
by the Mac. The C kernels take verified weights, mono 16 kHz PCM and sample ranges
in memory. The Rust adapter compares their normalized embeddings with a remembered
voice using the existing gate. No shipping target links this experiment.

Use the revision and hashes in the diarization manifest in LocalASR. The host must
verify the complete file before passing it to the C code. The structural checks
alone cannot authenticate a model. See THIRD_PARTY_LICENSES.md for attribution.
Keep weights, PCM, speaker identifiers, profiles and predictions out of git.

Run the standalone synthetic tests from this directory on Linux.

```sh
cc -std=c99 -O3 -ffp-contract=off -Wall -Wextra -Werror -pedantic unit.c -lm -o "$TMPDIR/kernels"
"$TMPDIR/kernels"
python3 -B checks.py
```

The optional offline comparison in `prepare.py` requires the original private
replay and a locally installed, verified model bundle. Its digest checks reject
a different run. Only the private staging directory contains audio. Use `sh run.sh`
in that directory on Linux with the Cargo dependencies already cached.
