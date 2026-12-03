# Own engine ledger, November 2026

Mik's request on 22 November 2026 was to write OpenRamble's own recognition
library, so that recognition is much faster on slow computers. Each entry
below records what was measured, the hypothesis, the result and the decision.
Negative results stay. `DESIGN.md` in this folder is the design that follows
from them.

Raw outputs are outside the repository in `~/.openramble/own-engine/`. The
hosted-machine numbers come from the workflow `engine-bench.yml`, whose logs
GitHub keeps for 90 days. The run numbers are given with each table.

"Multiply-adds per second" is the unit used for kernels. One second of audio
costs the Parakeet encoder about 7.9 billion multiply-adds: 629 million per
encoder frame, and 12.5 frames per second.

## M1. Where a CPU run's time goes

Method. transcribe.cpp at the shipped commit (`dacdba09`), built for arm64
with the CPU backend, Parakeet Ultra Q4_K_M, one thread, an 8 s clip in a
loop on the M4 Pro, sampled for ten seconds with `sample`.

Result. The encoder is 98.5% of a run, and inside it the time is in the
matrix products, not around them.

| Where | Share of the samples |
|---|---|
| `ggml_vec_dot_q4_K_q8_K`, the 4-bit dot product | 68% |
| float matrix product (the two 1x1 convolutions) | 11% |
| quantizing activations to 8 bits (`quantize_row_q8_K_ref`) | 3% |
| 8-bit matrix product (attention output) | 2% |
| everything else, each under 2.5% | 16% |

Graph building and memory allocation do not appear. A run takes 160 ms per
second of audio with one thread, 85 ms with two and 44 ms with four.

Reading. ggml multiplies one weight row by one frame per call. For every such
pair it unpacks the same 4-bit weights again, and its arm64 routine adds each
group of 32 products across a register before applying the group's scale.

Decision. A faster engine has to be a faster matrix product first. The
language alone changes nothing, because transcribe.cpp is already C++ on C.

## M2. How the shipped builds are configured

Read from `core/ramble-engine/Cargo.toml`, the fork's Rust build script and
`desktop-release.yml`, and confirmed on the hosted machines.

- Windows and Linux give recognition one thread (`ramble-engine`), because
  four threads lost to one under load in October (H10 in the model-upgrade
  ledger). The Intel Mac gives it four threads, in the Swift adapter and in
  `ramble-engine`.
- Windows and Linux ship the Q8_0 model (740 MB), because ggml ran the Q4_K_M
  file (486 MB) 1.29 times slower on the CPU (H13). That was measured on the
  M4 Pro. S2 measures it on the hosted machines and finds the opposite on
  x86.
- The Intel slice of the Mac framework is built for a 2019 instruction floor
  with AVX2 and FMA switched off. Every Intel Mac that macOS 14 supports has
  both.
- On Windows and Linux the build leaves ggml's `GGML_NATIVE` at its default,
  so the runtime is compiled for whatever processor the build machine has.
  See M3.

## M3. The published Linux package needs AVX-512

Hypothesis. If the release machine had AVX-512, the published package uses
it, and stops with an illegal instruction on a computer without it.

Method. The hosted job "Published packages, instruction sets" downloads the
0.37.0 packages from the repository's release, disassembles the main
executable and counts instructions by the registers they name (run
45033169110).

| Package | Instructions | On AVX-512 registers | On mask registers | On 256-bit registers | Fused multiply-adds |
|---|---|---|---|---|---|
| Linux `.deb`, `openramble-desktop` | 3,468,090 | 86,539 | 3,407 | 46,405 | 1,898 |
| Windows setup, `openramble-desktop.exe` | 3,157,114 | 0 | 466 | 21,377 | 904 |

The same workflow shows the cause on a Windows runner, where ggml's configure
step printed `Adding CPU backend variant ggml-cpu: /arch:AVX512 GGML_AVX512`.

Result. The Linux package contains 86,539 instructions that only run on a
processor with AVX-512. Intel removed AVX-512 from its consumer processors
in 2021 and AMD added it in 2022, so most computers cannot run them. The
Windows package needs AVX2 and FMA, which processors from 2013 on have. It
also has 466 instructions on AVX-512 mask registers, and I have not checked
whether recognition reaches them.

Decision. Not fixed here, because it changes a shipping build. It is reported
to Mik as a release problem with a one-line remedy for the current runtime
(build with `GGML_NATIVE=OFF` and a fixed instruction set). The engine removes
the cause, because it chooses its instructions when it starts.

## K1. A 4-bit product that keeps ggml's arithmetic (first version)

Hypothesis. Unpacking a weight row once and using it for several frames,
with the same integer sums and the same float order as ggml, gives the same
bits several times faster.

Method. `engine/tools/kbench.c` runs real weight matrices of block 0 against
100 frames of pseudo-random activations. On the Mac it also calls ggml's own
routines from the fork's static library, for speed and for a bit-for-bit
comparison.

Result on the M4 Pro, one thread, billions of multiply-adds per second:

| Kernel | ggml | First version |
|---|---|---|
| Q4_K, 1024 to 4096 | 60 | 114 |

All 409,600 outputs are bit-identical to ggml's, and the plain C, NEON and
AVX2 versions are bit-identical to each other.

On GitHub's Intel machines the gain was smaller (run 45015846565). The AVX2
version reached 65 billion per second on a Xeon 6975P, where transcribe.cpp
as a whole already works at an effective 71. It spent one multiply per frame
on each group's scale and ended every block with horizontal sums.

Decision. Keep the arithmetic, change the layout. See K2.

## K2. Frames in the vector lanes

Hypothesis. The encoder always multiplies a weight matrix by every frame of
the clip. If the activations are stored 16 frames at a time, four columns
interleaved, one instruction multiplies four weights by 8 or 16 frames and
each lane holds one frame's sum. On AVX2 the 16-bit sums of a whole group of
32 columns then fit in 16 bits (8 x 2 x 15 x 127 is below 32,768), so a group
needs one 8-bit multiply per four columns and a single widening multiply at
its end, which also applies the scale.

Result, one thread, billions of multiply-adds per second (run 45030438487
and the M4 Pro). The last column is transcribe.cpp's effective rate for the
whole encoder on the same machine, which is 7.9 divided by its seconds per
second of audio.

| Machine | Q4_K kernel | 8-bit kernel | Float kernel | transcribe.cpp, whole encoder |
|---|---|---|---|---|
| M4 Pro | 113 to 134 | 122 to 134 | 43 to 48 | 49 |
| Intel Mac, i7-8700B | 70 to 87 | 42 | 34 to 36 | 16.6 as shipped, 24.5 built with AVX2 |
| Linux arm64, Neoverse-N2 | 42 to 45 | 44 | 15 | 13.3 |
| Windows, Xeon Platinum 8573C | 55 to 58 | 41 | 30 | 19 |
| Linux x86-64, EPYC 9V74 | 74 to 80 | 51 | 42 | 63 |

The outputs are still bit-identical to ggml's arm64 routine and across the
three kernel sets. The table is the state of that run. K4 and K5 changed the
kernels afterwards, and S1 has the final times.

Decision. Adopt. The kernel is 2.4 times transcribe.cpp's effective rate on
the M4 Pro, 3 times on Windows, 3.3 times on Linux arm64, 4.8 times on the
Intel Mac as shipped, and 1.2 times on a new AMD server, where ggml built for
that exact processor is already fast.

## K3. ggml's routine called directly on Linux and Windows (not resolved)

`kbench` calling `ggml_vec_dot_q4_K_q8_K` directly gives all zeros on the
x86 runners and wrong values on Linux arm64, although the same harness is
bit-identical on the Mac. I did not find the reason. The comparison is
therefore reported only for the Mac, and every speed comparison on the
hosted machines uses transcribe.cpp as a whole, through its public
interface, which gives the right words.

## K4. GCC and MSVC kept the accumulators in memory

Hypothesis. The kernel of K2 was fast when Clang built it and slow when GCC
or MSVC did. On GitHub's Linux Xeon the whole engine took 1,272 ms for an 8 s
clip where transcribe.cpp took 950 ms (run 45033442799), although the same
source was 4.8 times transcribe.cpp's rate on an older Intel Mac.

Cause. The loops kept their sums in small arrays of vector registers. Clang
turns such an array into registers. GCC and MSVC keep it in memory, so every
addition went through a store and a load.

Change. The products are written with one named variable per register, and
there is one function per number of frame vectors.

Result. The outputs are unchanged, bit for bit. On the Linux Xeon the 8 s
clip went from 1,272 to 1,146 ms and the 30 s clip from 5,662 to 4,953 ms
(run 45034315337). The gain was smaller than expected, and K5 found the rest.

Decision. Adopt, and keep vector registers out of arrays in every kernel.

## K5. A fixed cost per recognition: unpacking every weight row

Observation (run 45034315337, Windows, AMD EPYC 7763, MSVC, one thread). The
engine's encoder took 864, 1,146, 1,708, 2,891 and 5,202 ms for clips of 2,
4, 8, 16 and 30 s. A straight line through those points is 155 ms per second
of audio plus 554 ms that does not depend on the length.

Cause. Each kernel unpacked a weight row from 4 bits to bytes before using
it. The model has 503 million such weights, so every recognition unpacked
503 million of them whatever its length, in a loop MSVC does not vectorize.

Change (commit `26ae0d9`). The kernels read the 4-bit weights from the
mapped file as they go and mask them in a general register. Block headers
are decoded with three masked 32-bit shifts, which is ggml's method.

Result. On the M4 Pro, the same machine before and after, an 8 s clip went
from 747 to 690 ms on one thread and from 256 to 234 ms on four. On Windows
the next run had a different processor, so there is no like-for-like pair.
On that machine (run 45044832938, EPYC 9V74 with an AVX2 build) an 8 s clip
takes 1,158 ms and a 30 s clip 4,424 ms. The ratio is 3.8, as it should be
when nothing is fixed.

Decision. Adopt.

## K6. Kernels for x86 processors without AVX2

The `sse` set uses SSSE3 and SSE4.1, which Intel has had since 2008 and AMD
since 2011. It is the AVX2 kernel at half the width. Processors of that age
have no fused multiply-add, so a result can differ from the other sets in its last
bits. `kbench` therefore checks this set to a tolerance of one part in ten
thousand, and the others bit for bit. On the sample clips it gives the same
text as the other sets on every x86 machine (run 45044832938).

No processor without AVX2 can be measured from here, so the set was timed on
the hosted processors with the better sets switched off. An 8 s clip on one
thread takes 1.8 to 3.3 s, about twice the AVX2 time on the same machine, and
0.8 to 1.5 s on four threads (S1).

Decision. Adopt. transcribe.cpp as OpenRamble builds it does not start on
these processors.

## K7. Kernels for AVX-512 with VNNI

Observation. One configuration was slower than transcribe.cpp. On an AMD
EPYC 9V74, against transcribe.cpp compiled for that exact processor, which
uses AVX-512, the AVX2 kernels took 1,227 ms for an 8 s clip where
transcribe.cpp took 1,017 ms (run 45044832938). On an Intel Xeon 6975P the
figures were 1,146 and 956 ms (run 45034315337).

Change. A fifth kernel set uses the VNNI instruction that multiplies four
8-bit weights by four columns of sixteen frames and adds into 32-bit sums. It
keeps the same integers and the same order of float additions, so it is held
to the plain C table bit for bit.

Result (run 45046209178, Linux x86-64 on an AMD EPYC 9V45, transcribe.cpp
compiled for that processor). The set gives the plain C table's bits.

| One thread, billions of multiply-adds per second | `avx512` | `avx2` |
|---|---|---|
| Q4_K kernel | 139 to 151 | 105 to 112 |
| 8-bit kernel | 131 | 78 |
| Float kernel | 90 | 62 |

| Whole recognition, ms | engine, `avx512` | engine, `avx2` | transcribe.cpp |
|---|---|---|---|
| 8 s, one thread | 623 | 846 | 613 |
| 30 s, one thread | 2,246 | 3,038 | 2,210 |
| 8 s, four threads | 313 | 400 | 355 |
| 30 s, four threads | 1,195 | 1,573 | 1,158 |

The same run on an EPYC 9V74, an older AMD design. The set gains less
there: the Q4_K kernel does 77 to 90 billion multiply-adds a second where the
`avx2` set does 70 to 74, and an 8 s clip takes 1,107 ms where the `avx2` set
takes 1,227 ms. transcribe.cpp on that machine was the AVX2 build, at
1,636 ms. That run had no transcribe.cpp compiled for the 9V74. Against
the earlier run's 1,017 ms the engine would be about 9% slower on that
processor, and a later run measures it (below).

On Windows the set is not always a gain (run 45047905043, MSVC). On a Xeon
Platinum 8573C an 8 s clip takes 1,303 ms with `avx512` and 1,605 ms with
`avx2`. On an EPYC 9V74 it takes 1,246 ms with `avx512` and 1,126 ms with
`avx2`, so the engine's own choice costs 10% there. The float kernel is the
cause: 33 billion multiply-adds a second with `avx512` against 43 with
`avx2` on that machine, where GCC on the same processor gives 46 and 45. The
4-bit kernels are level there.

Change (commit `3c1b967`). AMD processors of family 19h with AVX-512, which
is the generation of the EPYC 9V74, now get a table named `avx512+avx2`. It
has the AVX-512 integer kernels and the AVX2 float kernel. Intel processors
and the newer AMD generation keep the whole `avx512` set, because the
512-bit float kernel wins there. The choice is made from the processor's
vendor and family, not from a timing.

Result (run 45050213787, first attempt). No job landed on an AMD processor
of that generation. On an Intel Xeon 6975P the new table gives the plain C
table's bits in every comparison, and the float kernel does 60 billion
multiply-adds a second in `avx512` and 50 in `avx512+avx2`, which is why
Intel keeps `avx512`. All seven machines print the common checksum.

Result (the same run, third attempt). The Linux job with transcribe.cpp
compiled for its own processor landed on an EPYC 9V74. The engine chose
`avx512+avx2` there, so the detection works, and the table gives the plain
C table's bits. Under GCC the two AVX-512 tables are equally fast on that
processor (1,102 and 1,099 ms for the 8 s clip), and both are 9% faster than
`avx2` (1,210 ms). The job is also the first with the AVX-512 kernels and a
transcribe.cpp compiled for the 9V74 together:

| EPYC 9V74, ms | engine, `avx512+avx2` | transcribe.cpp for that processor |
|---|---|---|
| 8 s, one thread | 1,102 | 1,009 |
| 8 s, two threads | 580 | 546 |
| 8 s, four threads | 517 | 533 |
| 30 s, one thread | 4,088 | 3,953 |
| 30 s, two threads | 2,102 | 2,074 |
| 30 s, four threads | 1,871 | 1,948 |

The engine is 9% slower than such a build on one thread for the 8 s clip,
3% slower for the 30 s clip, and 3 to 4% faster on four threads.

Still not measured. Both Windows jobs of that attempt landed on an EPYC
7763, which has no AVX-512. So the case the change was made for, MSVC on the
9V74, has no measurement with the new table.

Decision. Adopt. On the EPYC 9V45 the engine is level with a transcribe.cpp
compiled for that exact processor: between 0.89 and 1.16 times its speed over
five clip lengths and three thread counts. The 2 s clip is the slow end
(206 against 184 ms on one thread), because of the fixed cost listed under
"Not done". The engine is not faster there. The share of the time outside
the 4-bit product is what remains, and the float kernel is the largest part
of it.

## K8. The M4's matrix unit against NEON, the 8-bit matrix extension and Accelerate

Question. On Apple silicon the engine loses to the Metal runtime the Mac app
ships (S1: 133 ms on eight threads against 80 ms for an 8 s clip on the M4
Pro). Is there an instruction set on the processor that closes the gap?

Method. `tools/apple_matmul_probe.c` multiplies one encoder matrix, 4096 rows
of 1024 8-bit weights, by 112 frames of 8-bit activations (470 M
multiply-adds) four ways and checks every integer result against a plain
loop. M4 Pro, 23 November 2026, load average 4, best of 5 to 7.

| Way | Time | Multiply-adds a second |
|---|---|---|
| NEON dot products, one thread | 4.14 ms | 114 G |
| 8-bit matrix extension (`smmla`), one thread, packing counted | 4.81 ms | 98 G |
| Matrix unit (SME `smopa`), one thread | 0.26 ms | 1,786 G |
| Matrix unit, two threads | 0.28 ms | 1,696 G |
| Matrix unit, four threads | 0.18 ms | 2,595 G |
| Matrix unit, eight threads | 0.17 ms | 2,780 G |
| Accelerate `cblas_sgemm`, single precision | 0.41 ms | 1,146 G |

Found.

- One thread on the matrix unit does 16 times the work of one NEON thread,
  and twice the work of all eight NEON threads of S1 together.
- The 8-bit matrix extension is no faster than dot products here, so the
  "Not done" item for it is closed for Apple silicon. It may still pay on
  Neoverse-N2 and Snapdragon X, which was not measured.
- More threads add little (1.5 times at four), which fits one matrix unit
  per group of cores.
- The activations the engine already makes (`ore_qact.q`, 16 frames by 4
  columns in 64 bytes) are exactly one operand of `smopa`. The weights are
  not: the instruction wants 16 rows by 4 columns, and the file stores rows.

What it does not show. The probe multiplies plain 8-bit numbers. The Q4_K
arithmetic the engine keeps bit for bit has a 6-bit scale and a minimum for
every 32 columns of every row. Counted on paper, keeping it on the matrix
unit takes two passes of products and about as many side instructions again,
which lands near four NEON threads, not above them. The gain needs weights
stored as 8-bit numbers with one scale for a row. That is a new model file
and changes the numbers, so it has to pass the word-error gate before
anything ships. M1, M2 and M3 have no matrix unit, so this is a path for M4
and later only.

## T1. A thread pool that waits for no one

Background. Windows and Linux ship one thread because ggml's four threads
were 1.9 times slower than one when the machine was busy (October's H10).
ggml makes every thread wait at a barrier after every node of the graph, so
one thread the system has not scheduled stops all of them.

Design. Work is handed out in chunks from a shared counter, and the calling
thread takes chunks too. When the caller has taken the last chunk it closes
the job and waits only for the workers that are inside it. A worker that
wakes up late finds the job closed and does not join. Idle workers spin for
150 microseconds and then sleep on a condition variable. The spin is timed,
because a pause instruction takes 40 ns on x86 and almost nothing on arm64.

Timed spinning and sharing the decoder's products among the threads took
an 8 s clip on four threads of the M4 Pro from 234 to 197 ms, and its
decoding part from 40 to 17 ms. transcribe.cpp decodes that clip in 21 ms
with Accelerate.

Result on idle machines (run 45044832938, 30 s clip, one thread to four).
Linux arm64 with four cores goes from 7,525 to 2,154 ms, which is 3.5 times.
The x86 machines have two cores with two threads each, and go from 4,677 to
2,265 ms (Linux) and from 6,513 to 3,179 ms (Windows), which is 2.1 times.
The address, undefined-behaviour and thread sanitizers report nothing.

Result on a busy machine. October's rule was that with 14 busy processes
the four-thread median must not be slower than the one-thread median. The
test was run three times on the M4 Pro (14 cores) on 22 November, 8 s clip,
median of five. The Mac was never idle to begin with, because other sessions
were working on it.

Round 1, at 18:58, load average 9 as found:

| 8 s clip, median, ms | as found | with 14 more busy processes |
|---|---|---|
| engine, one thread | 724 | 1,483 |
| engine, four threads | 251 | 612 |
| transcribe.cpp CPU, one thread | 2,252 | 2,912 |
| transcribe.cpp CPU, four threads | 2,224 | 3,228 |

Rounds 2 and 3, with the 14 busy processes and a test suite from another
session running:

| 8 s clip, median, ms | round 2 | round 3 |
|---|---|---|
| engine, one thread | about 1,100 to 1,300 | about 1,100 to 1,300 |
| engine, two threads | 991 | 1,316 |
| engine, four threads | 683 | 788 |
| transcribe.cpp CPU, one thread | 2,459 | 4,778 |
| transcribe.cpp CPU, two threads | 2,613 | 2,656 |
| transcribe.cpp CPU, four threads | 1,998 | 1,953 |

In all three rounds the engine's four threads are faster than its one, by
1.4 to 2.4 times. The rule passes for the engine. transcribe.cpp's four
threads were slower than its one in round 1 and faster in rounds 2 and 3, so
October's finding did not reproduce in two rounds of three.

Limits of this test. It is one machine, a Mac that other work was already
loading, and transcribe.cpp's one-thread time varies by 1.9 times between
rounds. It has not been run on Windows or Linux, where the engine would
ship.

## P1. The same words: all 1,422 FLEURS clips

Method. `ore-cli dump` and `tcpp-probe dump` print text, token ids, token
times and confidences for every English and Russian FLEURS test clip, the
set the October and November gates used. `tools/parity.py` compares them and
scores word errors as the polish loop did. Three runtimes were compared on
the M4 Pro with Parakeet Ultra Q4_K_M: the engine, transcribe.cpp on its CPU
backend, and transcribe.cpp on Metal, which is what the Mac app ships.

| | English, 647 clips, 14,481 words | Russian, 775 clips, 15,105 words | Both |
|---|---|---|---|
| transcribe.cpp, CPU | 727 errors, 5.02% | 746 errors, 4.94% | 1,473, 4.98% |
| engine | 723 errors, 4.99% | 749 errors, 4.96% | 1,472, 4.98% |
| transcribe.cpp, Metal | 735 errors, 5.08% | 735 errors, 4.87% | 1,470, 4.97% |

| Clips whose text differs from transcribe.cpp's CPU backend | English | Russian | Both |
|---|---|---|---|
| engine | 61 | 69 | 130 of 1,422 |
| transcribe.cpp, Metal | 60 | 69 | 129 of 1,422 |

Among the 130 clips where the engine's text differs, 27 have fewer word
errors than the CPU backend's and 24 have more.

Reading. The engine does not give the same text on every clip, and no two
implementations of this model do. transcribe.cpp's own two backends differ on
129 clips. The differences are spellings the model is undecided about, e.g.,
"wild card" and "wildcard". Token times differ on about half the clips for
both pairs, because the frame a token is written at moves by one.

The reason is in the arithmetic. Activations are rounded to 8 bits before
every product, so a difference in the last bit of a float sometimes rounds
the other way, and after 24 blocks the two encoders agree to about 2%.
Layer by layer, the engine's mel features match transcribe.cpp's to one part
in a million, block 0 to 0.15%, and the last block to 3.6%
(`cmp_dumps.py`, on the fork's validation build).

Decision. The gate is word error rate, and it passes: 1,472 errors against
1,473 and 1,470 in 29,586 words.

## P2. Taught words

Method. The 70 spoken sentences and 60 terms of
`research/term-biasing-2026-10`, both runtimes on the CPU, with the terms
off and on.

| Terms found | transcribe.cpp off | transcribe.cpp on | engine off | engine on |
|---|---|---|---|---|
| English, test half | 23 of 37 | 32 of 37 | 23 of 37 | 32 of 37 |
| English, dev half | 27 of 41 | 34 of 41 | 27 of 41 | 34 of 41 |
| Russian, test half | 1 of 34 | 1 of 34 | 3 of 34 | 3 of 34 |
| Russian, dev half | 1 of 31 | 1 of 31 | 1 of 31 | 1 of 31 |

On the first 200 FLEURS clips of each language, with all 60 terms on, the
terms changed 1 English and 3 Russian transcripts in transcribe.cpp and 2
and 3 in the engine.

On the 358 of those 400 clips where the two runtimes agree without the
terms, they agree on all 358 with them, and the transcripts that change are
the same ones, e.g., "Sapufila" becomes "Supabase" in both.

Decision. The port of the phrase-boost automaton behaves as the fork's does.

## L1. Audio longer than 30 seconds

The app never gives the engine more than 30 s. For completeness the engine
ports transcribe.cpp's segmenter: a clip past the model's limit is cut at
pauses found by the model's own speech-detection head and recognized piece by
piece (`ore_longform.c`, commit `26ae0d9`).

Test. Three clips from the fork's samples, 609 s in all, both runtimes on the
M4 Pro with four threads.

| Clip | Words in each runtime | Words that differ |
|---|---|---|
| 70 s | 170 | 0 |
| 233 s | 638 | 0 |
| 306 s | 812 | 3 |

The three are "it, no" against "it. No", "why'd" against "why did", and
"working class" against "working-class". The last token has the same time in
both runtimes on each clip, so the cuts fall on the same samples. The 70 s
clip gives identical text in both runtimes on every hosted machine (run
45044832938).

A model without the speech-detection head (the v3 family) is refused past
120 s.

## X1. The same output on every machine

Method. The hosted job prints a checksum of the engine's output for four
sample clips: text, token ids, times, and confidences to six decimals.

First result (run 45034315337). The checksum was the same on the M1, both
Intel Mac jobs and Linux arm64, and different on Linux x86-64 and Windows.
On Linux x86-64 the cause was glibc's single-precision `tanh`, `sin`, `cos`
and `exp`, which round differently there. The engine now uses its own `exp`
and the double-precision functions rounded once (commit `26ae0d9`).

Result (run 45044832938). macOS arm64, Linux arm64, Linux x86-64 on two
different processors and the Intel Mac give the same checksum. On every
machine the plain C table and the vector table give the same output.

Windows. In run 45044832938 both Windows machines gave one checksum, which
was not the others'. The cause was the two-byte line endings of the file the
checksum is taken of. The workflow now leaves them out.

Result (run 45046209178, commit `e7f8137`). All seven machines print
`30b41b143a18db2d`: Windows x86-64 twice, Linux x86-64 on two processors,
one of them with the `avx512` set, Linux arm64, the Apple M1 and the Intel
Mac. The M4 Pro prints the same.

Against transcribe.cpp on those four clips: the text is identical on every
machine, and all 282 token ids are equal. Three token times differ by one
encoder frame of 80 ms, which is why the job logs say "tokens and times:
DIFFERENT".

## R1. Memory, load time and size

M4 Pro, Parakeet Ultra Q4_K_M, four threads, `/usr/bin/time -l`.

| | engine | transcribe.cpp, CPU |
|---|---|---|
| Peak memory footprint, 8 s clip | 118 MB | 479 MB |
| Peak memory footprint, 30 s clip | 159 MB | 583 MB |
| Model load, file already in the cache | 21 to 27 ms | 83 to 93 ms |
| Instructions for an 8 s clip | 35 billion | 80 billion |
| Static library | 146 KB | several megabytes |
| Source | 7,300 lines of C | 100,000 lines and ggml |

The engine maps the model file and uses the weights where they lie, so they
are file pages the system can drop and reload. transcribe.cpp 0.4.1 copies
them. A cold first load reads the 486 MB file from disk in both cases.

## A1. What the built library asks of the system

`engine/scripts/check-symbols.sh` lists every symbol `libore.a` leaves for
the system to supply and fails on any outside a short list: memory, strings,
math, sorting, one file mapped read-only, a clock, threads, and the
compiler's own helpers. There is no socket, no loader, no process and no
environment variable. The hosted job runs it on Linux and macOS, and it
passes (run 45044832938). The repository's own
`scripts/check-network-surface.sh` passes with `engine/` present, and
`ore-cli` gives the right sentence when the system denies it all network
access (`sandbox-exec` with `deny network*`).

## S1. Speed, whole recognitions

Two hosted runs are recorded, because GitHub gives a different processor
each time. Run 45046209178 is the final code (commit `e7f8137`). Run
45044832938 is the code before the `avx512` set. Best of three, wall time in
milliseconds, engine against transcribe.cpp at the same number of threads.
Every machine has four logical processors. `tools/speed_table.py` prints
every clip length from the files in `data/`.

Both runtimes read the Q4_K_M file in every table of S1. Windows and Linux
ship the Q8_0 file, so "as shipped" in S1 means the shipped build and not
the shipped model file. S2 has the comparison with the Q8_0 file. The Intel
Mac does ship Q4_K_M, so its rows compare what ships.

### Run 45046209178, the final code

One thread:

| Machine, and how transcribe.cpp was built | 8 s clip | 30 s clip |
|---|---|---|
| Windows, EPYC 7763, as shipped (the build chose AVX2) | 1,353 against 2,088, 1.5 times | 5,153 against 7,845, 1.5 times |
| Windows, EPYC 7763, built for AVX2 | 1,332 against 2,074, 1.6 times | 5,022 against 7,833, 1.6 times |
| Intel Mac, i7-8700B, as shipped | 2,435 against 4,867, 2.0 times | 9,836 against 14,750, 1.5 times |
| Intel Mac, i7-8700B, built for AVX2 | 1,983 against 2,495, 1.3 times | 7,020 against 9,696, 1.4 times |
| Linux arm64, Neoverse-N2 | 1,953 against 5,376, 2.8 times | 7,457 against 18,441, 2.5 times |
| Linux x86-64, EPYC 9V74, built for AVX2 | 1,107 against 1,636, 1.5 times | 4,158 against 6,188, 1.5 times |
| Linux x86-64, EPYC 9V45, built for that processor | 623 against 613, 0.98 times | 2,246 against 2,210, 0.98 times |
| Apple M1, CPU only | 1,102 against 2,112, 1.9 times | 4,702 against 9,102, 1.9 times |

Four threads:

| Machine | 8 s clip | 30 s clip |
|---|---|---|
| Windows, as shipped | 688 against 1,102, 1.6 times | 2,538 against 3,906, 1.5 times |
| Windows, built for AVX2 | 688 against 1,102, 1.6 times | 2,523 against 3,862, 1.5 times |
| Intel Mac, as shipped | 892 against 1,935, 2.2 times | 3,329 against 6,611, 2.0 times |
| Intel Mac, built for AVX2 | 708 against 915, 1.3 times | 2,625 against 3,360, 1.3 times |
| Linux arm64 | 545 against 1,392, 2.6 times | 2,188 against 4,778, 2.2 times |
| Linux x86-64, built for AVX2 | 520 against 836, 1.6 times | 1,858 against 2,939, 1.6 times |
| Linux x86-64, built for that processor | 313 against 355, 1.1 times | 1,195 against 1,158, 0.97 times |
| Apple M1, CPU only | 474 against 854, 1.8 times | 1,916 against 3,354, 1.8 times |

The `sse` set on the same machines with AVX2 switched off in software, 8 s
clip on one and on four threads: 2,815 and 1,241 ms on the Windows EPYC
7763, 3,294 and 1,111 ms on the Intel Mac, 2,407 and 1,082 ms on the EPYC
9V74, 1,789 and 766 ms on the EPYC 9V45. The shipped transcribe.cpp builds
need at least AVX, so these have no baseline. In the Intel Mac job
that built transcribe.cpp as shipped, the `sse` set took 3,091 and 1,225 ms.

### Run 45044832938, before the `avx512` set

Every row but the Intel Mac as shipped, which is run 45034315337.

One thread:

| Machine, and how transcribe.cpp was built | 8 s clip | 30 s clip |
|---|---|---|
| Windows, Xeon Platinum 8573C, as shipped (the build chose AVX-512) | 1,622 against 3,396, 2.1 times | 6,513 against 13,038, 2.0 times |
| Windows, EPYC 9V74, built for AVX2 | 1,158 against 1,644, 1.4 times | 4,424 against 6,366, 1.4 times |
| Intel Mac, i7-8700B, as shipped | 1,704 against 3,836, 2.3 times | 5,089 against 14,309, 2.8 times |
| Intel Mac, i7-8700B, built for AVX2 | 1,916 against 2,867, 1.5 times | 9,020 against 11,181, 1.2 times |
| Linux arm64, Neoverse-N2 | 1,907 against 5,225, 2.7 times | 7,525 against 18,321, 2.4 times |
| Linux x86-64, EPYC 7763, built for AVX2 | 1,479 against 2,122, 1.4 times | 5,870 against 8,067, 1.4 times |
| Linux x86-64, EPYC 9V74, built for that processor | 1,227 against 1,017, 0.83 times | 4,677 against 3,986, 0.85 times |
| Apple M1, CPU only | 1,093 against 2,381, 2.2 times | 4,576 against 9,145, 2.0 times |

Four threads:

| Machine | 8 s clip | 30 s clip |
|---|---|---|
| Windows, as shipped | 830 against 1,662, 2.0 times | 3,179 against 5,738, 1.8 times |
| Windows, built for AVX2 | 594 against 936, 1.6 times | 2,245 against 3,234, 1.4 times |
| Intel Mac, as shipped | 707 against 2,073, 2.9 times | 2,937 against 6,599, 2.2 times |
| Intel Mac, built for AVX2 | 776 against 1,049, 1.4 times | 2,861 against 3,796, 1.3 times |
| Linux arm64 | 540 against 1,396, 2.6 times | 2,154 against 4,724, 2.2 times |
| Linux x86-64, built for AVX2 | 703 against 1,013, 1.4 times | 2,659 against 3,568, 1.3 times |
| Linux x86-64, built for that processor | 617 against 544, 0.88 times | 2,265 against 1,975, 0.87 times |
| Apple M1, CPU only | 567 against 1,004, 1.8 times | 2,048 against 3,632, 1.8 times |

### What the two runs say together

**Windows depends on the processor.** "As shipped" leaves the instruction
set to the build machine. On the Xeon the build chose AVX-512 and
transcribe.cpp took 3,396 ms for the 8 s clip. On the EPYC 7763 it chose
AVX2 and took 2,088 ms. The engine took 1,622 and 1,353 ms. So the engine is
2.1 times faster at equal threads on one Windows machine and 1.5 times on
the other. Why the AVX-512 build is that slow on the Xeon was not
investigated.

**MSVC and GCC build transcribe.cpp to the same speed.** On the EPYC 7763
the AVX2 build takes 2,074 ms on Windows and 2,122 ms on Linux. On the EPYC
9V74 it takes 1,644 and 1,636 ms.

**One thread shipped against four.** The app gives recognition one thread on
Windows and Linux. Against that, the engine on four threads takes 688 ms
where transcribe.cpp takes 2,088 ms on the EPYC 7763 (3.0 times), 830 against
3,396 ms on the Xeon (4.1 times), and 545 against 5,376 ms on Linux arm64
(9.9 times).

**The Intel Mac runner varies.** It is a shared machine. The same engine
code took 1,983 ms and 2,435 ms for the 8 s clip on one thread in two jobs
of one run, and a second pass inside the slower job took 2,016 ms. Its
ratios are therefore ranges.

**The Intel Mac against what it ships.** Intel Macs ship the as-shipped
build with Q4_K_M on four threads, so the four-thread row is the comparison
with what people have. Three runs give, engine against transcribe.cpp:

| Run | 8 s clip, four threads | 30 s clip, four threads |
|---|---|---|
| 45034315337 | 707 against 2,073, 2.9 times | 2,937 against 6,599, 2.2 times |
| 45046209178 | 892 against 1,935, 2.2 times | 3,329 against 6,611, 2.0 times |
| 45047905043 | 1,080 against 2,306, 2.1 times | 3,710 against 7,134, 1.9 times |

**The decoder is the engine's weak part on the Intel Mac.** On one thread it
takes 274 ms of the 8 s clip where transcribe.cpp, which uses Apple's
Accelerate there, takes 151 ms. On four threads it is 174 against 154 ms.

### The M4 Pro

On the M4 Pro (two alternating rounds, load average 7 to 9, best of ten),
engine against transcribe.cpp's CPU backend, in milliseconds:

| Clip | One thread | Two threads | Four threads |
|---|---|---|---|
| 2 s | 190 against 335 | 107 against 183 | 59 against 99 |
| 8 s | 704 against 1,302 | 383 against 709 | 198 against 403 |
| 30 s | 2,886 against 5,415 | 1,464 against 2,798 | 771 against 1,568 |

The engine is 1.8 to 2.0 times the CPU backend there. Metal, which the Mac
app ships, takes 80 ms for the 8 s clip and 142 ms for 15.8 s. Metal is 2.5
times faster than the engine on four threads, and 1.7 times faster than the
engine on eight (133 ms), so the Mac app on Apple silicon keeps Metal.

## S2. Against what Windows and Linux ship: the Q8_0 file

Question. Windows and Linux ship `parakeet-ultra-Q8_0.gguf` on one thread,
because October's H13 found that ggml runs Q4_K_M 1.3 times slower than Q8_0
on the M4 Pro's processor. S1 used Q4_K_M in both runtimes. If H13 held on
the hosted machines, the runtime people have today would be faster than
S1's transcribe.cpp column and the engine's gain smaller.

Method (run 45047905043, commit `5a85844`, the five Linux and Windows jobs).
Each job downloads the Q8_0 file, checks its hash, compares the text of both
runtimes on the four sample clips, and times both runtimes with it on 1, 2
and 4 threads for clips of 2, 8 and 30 s, best of three. The Q4_K_M tables
come from the same job. GitHub gave these processors: an EPYC 7763 to both
Linux x86-64 jobs, an EPYC 9V74 to the Windows job with the default build,
which chose AVX-512, and a Xeon Platinum 8573C to the Windows job with the
AVX2 build.

Result 1. The engine runs the Q8_0 file. Its text is identical to
transcribe.cpp's on the four clips on all five machines.

Result 2. H13 does not hold on these machines. transcribe.cpp runs Q8_0
slower than Q4_K_M on every x86 machine and 5% faster on Linux arm64.

| transcribe.cpp, 8 s clip, one thread, ms | Q8_0 | Q4_K_M |
|---|---|---|
| Linux x86-64, EPYC 7763, default build | 2,200 | 1,816 |
| Linux x86-64, EPYC 7763, AVX2 build | 2,213 | 2,022 |
| Windows, EPYC 9V74, default build | 2,066 | 1,753 |
| Windows, Xeon 8573C, AVX2 build | 3,258 | 2,433 |
| Linux arm64, Neoverse-N2 | 4,922 | 5,199 |

So the runtime people have today is slower than S1's transcribe.cpp column
on x86, and the engine's gain against it is larger than S1 shows.

Result 3. At the same number of threads, transcribe.cpp with Q8_0 against
the engine with each file, in milliseconds. The ratio is transcribe.cpp's
time divided by the engine's.

| 8 s clip | Threads | transcribe.cpp, Q8_0 | engine, Q4_K_M | engine, Q8_0 |
|---|---|---|---|---|
| Linux x86-64, EPYC 7763 | 1 | 2,200 | 1,424, 1.5 times | 1,670, 1.3 times |
| | 2 | 1,129 | 769, 1.5 times | 860, 1.3 times |
| | 4 | 1,137 | 717, 1.6 times | 848, 1.3 times |
| Windows, EPYC 9V74 | 1 | 2,066 | 1,246, 1.7 times | 1,511, 1.4 times |
| | 2 | 1,072 | 658, 1.6 times | 809, 1.3 times |
| | 4 | 1,034 | 600, 1.7 times | 734, 1.4 times |
| Windows, Xeon 8573C | 1 | 3,258 | 1,303, 2.5 times | 1,668, 2.0 times |
| | 2 | 1,761 | 703, 2.5 times | 889, 2.0 times |
| | 4 | 1,650 | 960, 1.7 times | 844, 2.0 times |
| Linux arm64, Neoverse-N2 | 1 | 4,922 | 1,862, 2.6 times | 1,927, 2.6 times |
| | 2 | 2,494 | 989, 2.5 times | 1,002, 2.5 times |
| | 4 | 1,309 | 530, 2.5 times | 542, 2.4 times |

| 30 s clip | Threads | transcribe.cpp, Q8_0 | engine, Q4_K_M | engine, Q8_0 |
|---|---|---|---|---|
| Linux x86-64, EPYC 7763 | 1 | 8,688 | 5,523, 1.6 times | 6,208, 1.4 times |
| | 4 | 4,428 | 2,662, 1.7 times | 3,084, 1.4 times |
| Windows, EPYC 9V74 | 1 | 8,243 | 4,674, 1.8 times | 5,558, 1.5 times |
| | 4 | 4,100 | 2,187, 1.9 times | 2,630, 1.6 times |
| Windows, Xeon 8573C | 1 | 12,722 | 5,176, 2.5 times | 6,358, 2.0 times |
| | 4 | 6,218 | 3,484, 1.8 times | 3,132, 2.0 times |
| Linux arm64, Neoverse-N2 | 1 | 17,533 | 7,235, 2.4 times | 7,093, 2.5 times |
| | 4 | 4,503 | 2,009, 2.2 times | 1,967, 2.3 times |

The Xeon has two cores with two threads each, and its four-thread cells are
unsteady. The engine with Q4_K_M was slower there on four threads than on
two. Over every cell of the run, 2 s clips included, the lowest ratio is
1.18 (engine with Q8_0, EPYC 7763, 2 s clip, four threads).

Result 4. Against what a person has today, which is transcribe.cpp with
Q8_0 on one thread, the engine with Q4_K_M:

| 8 s clip, ms | today | engine, two threads | engine, four threads |
|---|---|---|---|
| Linux x86-64, EPYC 7763 | 2,200 | 769, 2.9 times | 717, 3.1 times |
| Windows, EPYC 9V74 | 2,066 | 658, 3.1 times | 600, 3.4 times |
| Windows, Xeon 8573C | 3,258 | 703, 4.6 times | 960, 3.4 times |
| Linux arm64, Neoverse-N2 | 4,922 | 989, 5.0 times | 530, 9.3 times |

For the 30 s clip the same comparison gives 3.0 and 3.3 times on the EPYC
7763, 3.4 and 3.8 times on the EPYC 9V74, 4.8 and 3.7 times on the Xeon, and
4.5 and 8.7 times on Linux arm64.

Result 5. In the engine, Q4_K_M is 10 to 20% faster than Q8_0 on x86 and
within 4% of it on Linux arm64. The 8-bit product needs a correction for
signed weights that the 4-bit product does not.

Decision. The engine should be given the Q4_K_M file on every platform. It
is the faster file in the engine and 254 MB smaller, it is the file the Mac
already ships, and P1 measured its word errors. With either file the engine
is faster than what ships on every machine and thread count measured.

Limits. One run, three clip lengths, and one processor of each kind. The
1.5 to 1.7 times on the AMD machines is the gain a person with a two-core
computer would see if the app gave transcribe.cpp the same threads.

## W1. The engine in the app: Windows, Linux and the server

Change (23 November, pull request 116). `core/ramble-engine` compiles
`engine/` with the `cc` crate (`build.rs`) and no longer depends on
transcribe.cpp. `src/ore.rs` is the only unsafe code and mirrors `ore.h`.

- **Threads.** `Engine::load` asks for the number of processors, at most
  four. The server's pool calls `Engine::load_with_threads(dir, 1)`.
- **Long audio.** `ramble-engine` still cuts at 30 s itself, at the quietest
  20 ms of the last 5 s, as it did for transcribe.cpp.
- **Older processors.** Pull request 114 had made the desktop app refuse a
  processor without AVX2. That is removed: `processor.rs`,
  `UnsupportedProcessor`, the refusal in `Dictation::begin`, the tray text
  and the settings window opening at launch. `processor_notice()` is added
  to the session's notices instead, and says recognition will be slower.
- **Checks.** `scripts/check-desktop-portability.sh` reads every object the
  crate compiled and allows newer instructions only in the two kernel files.
  `scripts/check-network-surface.sh` reads `engine/src` and `engine/include`
  for sockets, processes and the environment.

Not seen: the settings window's notice on such a processor. It was read in
`index.html`, not looked at.

## P3. Word errors on x86 with the file the packages ship

Question. P1 compared the engine with transcribe.cpp on the M4 with the
4-bit file. Windows and Linux download the Q8_0 file. Is the engine as
accurate with it on x86?

Method (run 45206608695, job "FLEURS, Linux x86_64", Ubuntu 22.04, commit
`dcacf2f`; the arithmetic did not change after it). All 1,422 English and
Russian FLEURS test clips, 29,586 words, through four setups, compared by
`tools/parity.py`. The baseline is transcribe.cpp built as the 0.42.1
packages build it, with Q8_0.

| Setup | Word errors | Rate | Clips whose text differs from the baseline | Fewer errors, more errors |
|---|---|---|---|---|
| transcribe.cpp, Q8_0 | 1,440 | 4.87% | | |
| Engine, Q8_0 | 1,437 | 4.86% | 47 | 11, 8 |
| Engine, Q4_K_M | 1,472 | 4.98% | 381 | 79, 97 |
| transcribe.cpp, Q4_K_M | 1,489 | 5.03% | 380 | 74, 107 |

Found. With the shipped file the engine is as accurate as the shipped
runtime. The 4-bit file costs 32 to 49 more errors in either runtime, which
agrees with pull request 115 (H17). So the packages keep Q8_0, and the gain
that matters is the engine's with Q8_0.

## S3. Against the packages as built, idle and busy

Method (run 45225801224, commit `300ac80`). An 8 s clip, the Q8_0 file,
milliseconds, best of the job. "Ships" is transcribe.cpp built with the
0.42.1 packages' settings on one thread. Busy means one busy process on
every processor of the machine.

| Machine | Ships, idle | Engine, 4 threads, idle | Ships, busy | Engine, 4 threads, busy |
|---|---|---|---|---|
| Linux, EPYC 7763, Ubuntu 22.04 | 2,541 | 851 | 3,757 | 2,166 |
| Windows, Xeon 8573C | 3,284 | 833 | 5,493 | 1,418 |
| Linux arm64, Neoverse-N2 | 5,070 | 557 | 5,807 | 1,646 |

Found.

- Idle, the engine is 3.0, 3.9 and 9.1 times faster. Busy, 1.7, 3.9 and 3.5
  times.
- The weakest case is the busy two-core Linux machine: the engine's four
  threads beat its own one thread by 1.5 times there (2,057 against 3,136
  with the 4-bit file).
- transcribe.cpp on four threads on a busy machine took 4,678 ms on Linux
  and 17,786 ms on Windows, against 3,757 and 5,493 on one. That is the
  stall its one-thread setting avoids.
- The engine opens the model in 51 to 57 ms idle; transcribe.cpp takes 230
  to 530 ms.

## A2. Processors without AVX2, emulated

Method (the same run, the Ubuntu 22.04 job, QEMU 6.2). The program the
crate builds recognizes a 4.5 s Russian clip on three emulated processors.

| Emulated processor | Kernels | Emulated time | Words |
|---|---|---|---|
| Opteron_G1, 2003, SSE2 only | `generic` | 207 s | the same |
| Nehalem, 2008 | `sse` | 43 s | the same |
| IvyBridge, 2012, AVX without AVX2 | `sse` | 43 s | the same |

The times are the emulator's and say nothing about a real processor. The
step runs only on Ubuntu 22.04: Ubuntu 26.04's own C library refuses a
processor below x86-64-v3, so nothing starts under those emulated
processors there. The IvyBridge line of the step's output shows a QEMU
warning where the kernel name should be, because it prints the first line
of standard error.

## E1. Eight bits with one scale per row: the words

Question. K8 found the M4's matrix unit fast only on 8-bit weights with one
scale for a whole row. Does the model keep its words in that layout?

Method (23 November). `tools/row8_convert.py` turns every Q4_K and Q8_0
matrix of the Mac's file, `parakeet-ultra-Q4_K_M.gguf`, into Q8_0 blocks
that carry the same scale along a row: the row's largest magnitude over 127,
in half precision, with the numbers rounded to it. The engine's Q8_0 kernels
then compute what a row-scaled kernel would. The weights move by 0.74% to
2.87% of their size, 0.86% for the middle tensor, and the file is 740 MB,
as large as Q8_0. All 1,422 FLEURS clips ran through the engine on four
threads of the M4 Pro, scored by `tools/parity.py`.

| | English, 14,481 words | Russian, 15,105 words | Both |
|---|---|---|---|
| Engine, Q4_K_M (P1) | 723 | 749 | 1,472, 4.98% |
| Engine, one scale per row | 740 | 739 | 1,479, 5.00% |
| transcribe.cpp on Metal, what ships (P1) | 735 | 735 | 1,470, 4.97% |

Against the engine on the 4-bit file, 79 English clips read differently (8
with fewer errors, 23 with more) and 87 Russian clips (24 fewer, 16 more).

Found.

- Over both languages the layout costs 7 errors in 29,586 words, 0.02
  points, the size of the gap between transcribe.cpp's own two backends.
- English leans the wrong way: of the 31 English clips whose error count
  changed, 23 got worse, which chance gives about 1% of the time. So the
  layout costs English about 0.1 points. Russian leans the other way, within
  chance.
- The file was made from the 4-bit weights and carries their rounding too.
  Made from full-precision weights it would likely do better. No such copy
  of Parakeet Ultra is on this Mac, so that was not tried.
- The conversion reads the file the Mac already has and takes about 3 s in
  NumPy. Done in C when the model opens, an M4 needs no new download, at the
  price of about 250 MB more memory than the mapped 4-bit file.

Next. The layout holds well enough to build the kernel: weights repacked at
load into the matrix unit's tiles of 16 rows by 4 columns, and streaming mode
around each product. M1 to M3 have no matrix unit and keep Metal.

## K9. A kernel for the matrix unit

Change (23 November, branch `claude/engine-notes-m4`). A table named `sme`,
chosen only by name so far: the NEON table plus `gemm_r8`
(`src/ore_kernels_sme.c`). When a session on it opens, `ore_model_prepare_r8`
makes a copy of every encoder matrix stored as Q4_K or F16 (the two 1x1
convolutions included) as 8-bit numbers with one scale per row, packed in
the unit's tiles of 16 rows by 4 columns (`src/ore_r8.c`). The product runs
in streaming mode: one SMOPA adds 16 rows by 16 frames over 4 columns, four
tiles take 64 frames per weight load, and the tiles are read out frame by
frame, scaled and summed in single precision after every scale-block of the
activations. `tests/selftest.c` checks it bit for bit against the same
arithmetic written plainly, on 1 to 70 frames and a split row range.

Profile, one thread, 8 s clip, `sample` (self time):

| | Q4_K products | Half-precision products | Everything |
|---|---|---|---|
| NEON | 61% | 27% | about 635 ms |
| Matrix unit, Q4_K only | 4.3 times faster | now over half of the time | about 490 ms |

So the half-precision 1x1 convolutions went onto the unit too, and with
them the gain shows.

Threads. The M4 Pro has ten performance cores in two clusters and four
efficiency cores. More threads on the unit than it serves only queue, and a
thread the system puts on an efficiency core holds every product up. With
the workers at `QOS_CLASS_USER_INITIATED`, one thread on the unit was
fastest: encoder 87 ms on eight threads against 95 ms for NEON. With the
workers at `QOS_CLASS_USER_INTERACTIVE` two threads help.

Activations. Read-outs after every 256 columns cost about as much as the
products. One scale per frame for the whole row (`ore_quantize_rows`) needs
one read-out per product.

Speed, 8 s clip, eight threads, best of three rounds that took turns so
that every variant met the same load. Other chats were booting simulators,
and the load average stayed near 25, so this is a busy Mac, not an idle one.

| Variant | Wall, ms | Encoder, ms |
|---|---|---|
| NEON | 122 | 107 |
| Unit, one scale per 256 columns, one thread | 337 | 321 |
| Unit, one scale per 256 columns, two threads, interactive workers | 206 | 182 |
| Unit, one scale per frame, one thread | 93 | 78 |
| Unit, one scale per frame, two threads, interactive workers | 103 | 82 |

On the quieter Mac earlier the first unit variant took 87 ms against 95 ms
for NEON. The variant with one scale per 256 columns suffers most from the
load, because its read-outs are long stretches of streaming-mode work that a
busy core is taken away from.

## E3. One activation scale per frame: the words

The fast variant above changes the arithmetic, so it was run on all 1,422
clips (two unit threads, interactive workers).

| | English | Russian | Both |
|---|---|---|---|
| Engine, NEON (P1) | 723 | 749 | 1,472 |
| Unit, one scale per 256 columns (E2) | 734 | 739 | 1,473 |
| Unit, one scale per frame | 736 | 753 | 1,489 |
| Unit, one scale per 1,024 columns | 734 | 749 | 1,483 |

Found. One scale per frame costs 17 errors in 29,586 words, 0.06 points,
the same count as transcribe.cpp with the 4-bit file on x86 (P3). A scale
per 1,024 columns, which is one scale per frame for every matrix but the two
that take 4,096 inputs, costs 11. So most of the cost is in the matrices of
1,024 inputs, and a coarser scale only there would not recover it. These
differences are near the size of the noise between implementations, but
they all lean the same way.

Where this stands. The unit keeps the words when activations keep a scale
per 256 columns, and it is fast only when they do not. Neither variant beats
Metal's 80 ms yet, so the Mac keeps Metal. What is left to try:
SME2's four-vector read-outs and conversions to cut the read-out cost of the
accurate variant (`-DORE_R8_ABLOCK=256` with `-DORE_R8_ROWSCALE=1` is that
variant on the row path), or activations split into a high and a low 8-bit
part with one scale per frame (two products, one read-out, about 15 bits),
and measuring on an idle Mac.

The ceiling, counted. The matrices the unit takes hold about 600 million
weights, so an 8 s clip (112 frames after padding) is about 67 billion
multiply-adds. At the 1.8 to 2.7 trillion a second K8 measured, that is 25
to 37 ms even with no read-out at all. The rest of the encoder (attention,
layer norms, convolutions, the position terms) took about 40 ms on eight
NEON threads. So a perfect kernel lands the encoder near 65 to 80 ms, about
where Metal is, and not far below it. On Apple silicon the matrix unit can
make the engine a match for Metal, which would still be worth having for
the load time (about 50 ms against Metal's model load) and for a Mac whose
graphics processor is busy. It cannot make it much faster. What would cut the
person's wait further on every Mac is recognizing closed stretches of a take
while they still speak (see Not done).

## E2. The matrix unit's words

Method. All 1,422 FLEURS clips through the `sme` table with one unit and one
activation scale per 256 columns, Q4_K and F16 matrices on the unit.

| | English | Russian | Both |
|---|---|---|---|
| Engine, NEON, Q4_K_M (P1) | 723 | 749 | 1,472 |
| Engine, matrix unit | 734 | 739 | 1,473 |
| transcribe.cpp on Metal, what ships (P1) | 735 | 735 | 1,470 |

Found. The matrix unit keeps the words: one error more than NEON, three
more than Metal, in 29,586 words. English leans slightly worse (8 clips
better, 18 worse) and Russian slightly better (25 better, 17 worse), as in
E1, and the half-precision convolutions in 8 bits cost nothing visible.

## M4. Apple silicon Metal backend, parallel mel, zero-copy Q8_0 decoder, CPU pos cache, and TDT beam search (December 2026)

Mik asked to replace `transcribe.cpp` on Apple silicon with our own engine
(`ore`), improve CPU speed on all other platforms, and evaluate quality
upgrades rigorously across our full benchmark suites.

### Changes landed

1. **Native Apple silicon Metal backend** (`engine/src/ore_metal.m`,
   `engine/src/ore_metal_shaders.h`, macOS `arm64` only, ARC-compatible,
   `ORE_NO_METAL` keeps Rust/Windows/Linux/iOS 100% pure C):
   - Zero-copy `mmap` weights via `newBufferWithBytesNoCopy` (no anonymous
     weight copy; zero weight duplication).
   - `BM=32, BN=64, BK=32` 128-thread `simdgroup_half8x8 -> simdgroup_float8x8`
     GEMMs for `Q4_K`, `Q8_0`, `F16`, and `F32` with 8 function-constant
     epilogues (plain half, SiLU, residual add, half-weighted residual add,
     FP32 bias, ReLU+bias, subsampling flatten, plain FP32) and fused QKV.
   - Fused `layer_norm_chain` (`norm_out` + next block `norm_ff1`), online-softmax
     FlashAttention-style `rel_pos_attn_hd128` (zero O(T²) buffer), GPU-side
     `joint.enc` projection, and lazy private-memory `pos_proj` cache sized to
     384 frames (30.7 s, pre-populated during launch warmup so no first-long-take
     key-up rebuild occurs).
   - Chunked command buffers (8 layers per buffer) when an abort callback is
     installed so key-up preemption finishes in ~10–15 ms.
2. **Parallel mel** (`ore_mel_compute_pool` in `engine/src/ore_mel.c`):
   bit-identical across threads; 30 s mel drops from 13.8 ms to 3.6 ms (4t)
   and 1.9 ms (8t).
3. **Zero-copy Q8_0 decoder + SDOT `gemv_q80` + cached `pred_proj`**
   (`engine/src/ore_decoder.c`, `ore_kernels_{neon,avx2,sse,generic}.c`):
   keeps `embed`, `lstm_wx`, `lstm_wh`, `pred_w`, and `out_w` memory-mapped in
   `Q8_0` instead of unpacking ~65 MB of FP32 at load; uses `vdotq_s32` (NEON)
   and `maddubs` (AVX2/SSE). Model load drops to 2 ms (CPU) / 37 ms (Metal);
   30 s decode drops from ~45 ms to 24–27 ms; Metal max RSS drops to 47.1 MB
   (vs 298.6 MB for `transcribe.cpp`).
4. **CPU lazy FP16 `pos_proj` cache** (`engine/src/ore_encoder.c`, up to 384
   frames on desktop, 192 frames on iOS): eliminates the `[2T-1, d] x [d, d]`
   `att_pos` GEMM in every layer on Intel Macs, Windows, Linux, and iOS.
5. **Frame-synchronous TDT beam search** (`ore_session_set_beam_width` in
   `engine/src/ore_decoder.c`): L1-tiled batched `out_w` GEMV, refcounted
   predictor-state sharing across blank transitions, `logaddexp` alignment
   merging, and Aho-Corasick vocabulary boost integration.

### Negative results kept in the record

- **LayerNorm shared-memory WAR race (fixed):** early Metal prototype reused
  one `s_buf[8]` across mean and variance reductions, causing non-deterministic
  hallucinations (32% EN / 23.8% RU WER). Fixed by separate `s_sum`/`s_var`/
  `s_mean`/`s_inv` buffers; verified 0 diff lines across back-to-back 100-clip
  runs.
- **Q4_K `float d1[8], m1[8]` unrolling:** increased register pressure and
  regressed 8 s encode from 40 ms to 44.6 ms and 30 s from 112 ms to 151.8 ms.
  Reverted.
- **256-thread `BM=64, BN=64` GEMM with per-simdgroup staged stores:** extra
  barriers and smaller grid regressed 8 s encode from 39.2 ms to 47.2 ms and
  30 s from 111.9 ms to 147.0 ms. Reverted to 128-thread `BM=32, BN=64` with
  coalesced `float4`/`half4` epilogue.
- **TDT beam=4 as default (rejected; kept opt-in):** across 9 real voice boards
  (1,551 clips, 33,916 words), `beam=4` improved WER by -0.08 pp overall
  (10.42% -> 10.34%, -27 errors; strongest on `noise_pink5` -0.50 pp and
  `ru_farfield` -0.54 pp), cut `nospeech` hallucinations from 3 to 1 on 100
  clips, and raised `dictation-bench` vocabulary term recall from 95.7% to
  96.8% (-14 errors vs greedy+vocab), but added +40 to +114 ms of decode
  latency on 8–30 s clips. Greedy (`beam_width = 1`) stays the fast default;
  beam search is exposed via `ore_session_set_beam_width`.

### Measured results (Apple M4 Pro, Parakeet Ultra Q4_K_M)

**Single-utterance latency (median wall ms, real EN speech, `asr-bench` 20 runs on idle Mac):**

| Engine | 2 s | 4 s | 8 s | 16 s | 30 s | Peak RSS |
|---|---|---|---|---|---|---|
| `transcribe.cpp` Metal (shipping baseline, idle Mac) | 35.3 | 54.3 | 82.1 | 145.8 | 271.0 | 298.6 MB |
| `ore` Metal 4t (idle Mac, `asr-bench` 20 runs) | 21.4 | 29.0 | 45.3 | 74.4 | 133.1 | 60.0 MB |
| `ore` Metal 4t (during live Zoom video call) | 27.1 | 35.8 | 55.0 | 98.2 | 178.3 | 47.1 MB |
| `ore` Metal 4t under 100% 14-core CPU saturation | — | 54.4 | 93.6 | 154.2 | 225.9 | — |
| `ore` CPU NEON 4t (before Step 2–3) | 60.3 | 122.7 | 216.1 | 423.8 | 835.5 | — |
| `ore` CPU NEON 4t (after parallel mel + SDOT + pos cache) | 54.5 | 103.0 | 184.7 | 369.6 | 732.4 | — |
| `ore` CPU NEON 8t (before -> after) | 41.9 -> 37.0 | 78.6 -> 71.5 | 148.7 -> 133.7 | 291.9 -> 262.9 | 579.4 -> 473.9 | — |

**Streamed dictation (`asr-bench stream`, idle Mac, character-identical transcripts):**

| Engine | Model load | 30 s total / tail wait | 60 s total / tail wait | Peak RSS |
|---|---|---|---|---|
| `transcribe.cpp` Metal | 7.28 s | 0.40 s / 200 ms | 0.91 s / 220 ms | 282.3 MB |
| `ore` Metal | 0.03 s | 0.20 s / 80 ms | 0.28 s / 60 ms | 61.2 MB |

**Full 1,422-clip FLEURS parity (29,586 words, 4.27 hours of real speech):**

| Engine | EN 647 (14,481 w) | RU 775 (15,105 w) | Combined (29,586 w) | Throughput |
|---|---|---|---|---|
| `transcribe.cpp` CPU | 727 (5.02%) | 746 (4.94%) | 1,473 (4.979%) | — |
| `ore` CPU NEON | 723 (4.99%) | 749 (4.96%) | 1,472 (4.975%) | — |
| `ore` Metal + SDOT Q8_0 | 732 (5.05%) | 738 (4.89%) | 1,470 (4.969%) | 150.5x RT (102.2 s for 4.27 h) |

## M5. iPhone Metal backend, zero-copy weight windows, aliased GPU scratch, memory trim, and 2P-core/thermal tuning (December 2026)

Mik asked whether `ore` had an iPhone-specific adaptation and approved building
and shipping one. Before this change, `ORE_HAS_METAL` was limited to macOS
`arm64`, so the iPhone app ran `ore` on NEON CPU with four worker threads and
never freed its encoder scratch on backgrounding or memory warnings.

### Changes landed

1. **Hybrid foreground Metal and background NEON on iOS** (`engine/src/ore_metal.h`,
   `engine/src/ore_metal.m`, `engine/src/ore.c`, `engine/Package.swift`,
   `engine/CMakeLists.txt`):
   - Enabled `ORE_HAS_METAL` on iOS `arm64` (`MTLGPUFamilyApple7` on physical
     devices, A14 / iPhone 12 and newer; enabled in iOS Simulator on Apple
     silicon so Metal tests run in CI and locally).
   - Lazy Metal context creation on iOS when `gpu_enabled == 0` so background
     App Intent launches touch zero Metal APIs.
   - `ore_session_set_gpu_enabled(s, enabled)` flips an atomic gate checked
     before every Metal command buffer commit (every 6 Conformer layers on iOS
     for `T > 32`). Any background cutoff or non-abort command buffer error
     returns `-1` from `ore_metal_encode` and falls through seamlessly to NEON
     CPU without losing the take.
2. **Zero-copy overlapping weight windows for 256 MB Metal devices**
   (`engine/src/ore_metal.m`):
   - On 4 GB iPhones and iOS Simulator, `[MTLDevice maxBufferLength]` is 256 MB
     while `parakeet-ultra-Q4_K_M.gguf` is 486 MB. The backend slices the
     read-only `mmap` into up to 16 page-aligned `newBufferWithBytesNoCopy:`
     windows with 32 MB overlap (3 windows for Parakeet Ultra), and forbids the
     anonymous `newBufferWithBytes:` copy fallback on iOS so Jetsam is never
     hit with a 486 MB duplicate.
3. **Aliased private GPU scratch and smaller iOS `pos_proj` cache**
   (`engine/src/ore_metal.m`):
   - Replaced 13 separate private `MTLBuffer` allocations with two 256-byte
     aligned aliased scratch pools (`scratch0`, `scratch1`) covering both
     subsampling and all 24 Conformer blocks. Cuts macOS Metal peak memory
     footprint on 30 s clips from 253.4 MB to 225.6 MB (-27.8 MB) with zero
     latency regression.
   - iOS `pos_proj` cache starts at 128 frames (10.2 s, ~12.5 MB) instead of
     384 frames (~38 MB) on Mac, growing only on longer foreground clips.
4. **Memory trimming (`ore_session_trim`) and iPhone CPU/thermal tuning**
   (`engine/include/ore.h`, `engine/src/ore_threads.{h,c}`,
   `Packages/LocalASR`, `apps/ios/OpenRamble`):
   - `ore_session_trim(s)` frees CPU and GPU encoder scratch and `pos_proj`
     caches while keeping mapped weights, compiled Metal pipelines, taught
     vocabulary, and the last result intact.
   - iOS default CPU pool size is `min(cpus, 2)` (matching iPhone's two
     performance cores and avoiding efficiency-core stragglers) with a 50 us
     spin timeout (down from 150 us on desktop).
   - `ore_session_set_active_threads(s, n)` caps active workers without
     rebuilding the pool. `apps/ios` wires `UIApplication` foreground,
     resign-active, background, memory-warning, Low Power Mode, and thermal
     notifications (`1` CPU thread under Low Power Mode or `.serious`/`.critical`
     thermal state; `ore_session_trim()` on background and memory warnings).

### Measured results (Parakeet Ultra Q4_K_M, 486 MB)

**iOS Simulator on Apple M4 Pro (256 MB `maxBufferLength`, 3 zero-copy weight windows):**

| Clip | iOS Metal (ms) | iOS NEON 2t (ms) | Speedup |
|---|---|---|---|
| 2 s | 23.8 | 102.4 | 4.3x |
| 8 s | 43.6 | 342.4 | 7.9x |
| 30 s | 123.0 | 1,386.8 | 11.3x |

**iOS Simulator physical footprint lifecycle (`ios_verify.c`, 30 s clip):**

| Stage | Physical footprint | Notes |
|---|---|---|
| Background launch (`gpu=0`, model open) | 8.2 MB | Zero Metal device or pipeline creation |
| Background NEON 2t recognition | 32.1 MB | Exact transcript match |
| Foreground Metal 30 s recognition | 74.0 MB | 3 zero-copy windows, 2 aliased scratch buffers |
| After `ore_session_trim()` | 25.5 MB | 48.5 MB freed immediately |
| Foreground Metal resume after trim | 26.0 MB | Pipelines stayed warm; exact transcript match |

**macOS Metal regression check (M4 Pro, 30 s clip):** peak memory footprint
dropped from 253.4 MB to 225.6 MB (-27.8 MB); 8 s stayed at 41.5 ms and 30 s
at 120.8 ms.

**Parity (199 EN+RU FLEURS clips, 2,253 s of speech):** 0 of 199 transcripts
differed across previous macOS Metal, new aliased macOS Metal, and windowed +
6-layer-chunked iOS Metal.

**Not yet measured on physical iPhone hardware.** No physical iPhone was
connected during implementation; TestFlight `1.1 (13)` carries this build for
device timing and real-device Jetsam verification.

## Not done

- **The kernel choice on Windows on an AMD Zen 4 processor.** The `avx512`
  set was 10% slower there than `avx2`. The change for it is in the code, and
  the engine picks the new table on that processor under Linux. It has not
  been timed under Windows (K7).
- **A fixed cost of 20 to 60 ms per recognition on CPU.** The CPU engine
  decodes the headers of about 2 million weight blocks every time. It shows on
  short clips: 206 against 184 ms for 2 s on the EPYC 9V45. Keeping the decoded
  headers would cost about 47 MB of memory.
- **4-bit weights for the two 1x1 convolutions.** They are stored in half
  precision and multiplied in single precision, at 15 to 49 billion
  multiply-adds a second where the 4-bit kernel does 42 to 134. They are 12%
  of the arithmetic and about 30% of the time. Quantizing them needs a
  converted model file and a word-error gate.
- **Arm's 8-bit matrix extension** on Neoverse-N2 and Snapdragon X. On
  Apple silicon it gave nothing (K8).
- **A graphics path for Windows and Linux.** Not built. On Windows and Linux a
  graphics processor would likely beat any CPU kernel on machines that have a
  working driver, and no such machine can be measured from here.
- **Windows on Arm.** The code has the paths for it. It was not built or run.
- **Why calling ggml's routine directly fails on Linux and Windows** (K3).
