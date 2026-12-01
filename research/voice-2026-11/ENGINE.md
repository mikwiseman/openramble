# The engine: pushing the limits

> [BRIEF.md](BRIEF.md) is the current plan, after three rounds of review on 1 December 2026. Where this page differs from it, the brief is right.

Written on 1 December 2026. The engine's own design note and every experiment behind it
are in [../own-engine-2026-11/DESIGN.md](../own-engine-2026-11/DESIGN.md) and
[LEDGER.md](../own-engine-2026-11/LEDGER.md). The earlier speed research on the Mac is in
[../asr-performance-2026-08/](../asr-performance-2026-08/). The model work is in
[PLAN.md](PLAN.md), and how we measure is in [EVAL.md](EVAL.md).

## Where we are

- **We have our own engine.** It is in `engine/`, about 7,300 lines of C with no
  dependencies. It ships on Windows, Linux, the Linux server, Intel Macs and the iPhone.
- **It is 3 to 9 times faster than transcribe.cpp as shipped on those computers,** with
  the same words: 1,472 word errors on 1,422 FLEURS clips against 1,473.
- **Apple silicon Macs still run our fork of transcribe.cpp on the graphics chip.** For
  an 8 second clip on an M4 Pro it takes 80 ms, and our engine takes 133 ms on eight
  processor threads.
- **What a person feels is the wait after the key is released.** On an M4 Pro half of
  all takes have their text in 181 to 210 ms, and 95% in 500 to 600 ms. Long takes wait
  the longest.

## What the measurements say about speed

1. **The language is not where the time is.** On the processor, 98.5% of a run is the
   encoder, and 81% of the encoder is three matrix routines of a few hundred lines. They
   are the same processor instructions in C, in Rust or in any other language. A rewrite
   in another language would cost weeks and gain no speed. So the engine stays in C, and
   the work goes to the three places below.
2. **Most of the wait is caused by when we start.** In our own journal, 264 of 292 takes
   were recognized only after the key was released. Recognizing the finished stretches
   of a take while the person still speaks took long takes from 174 to 748 ms down to 55
   to 75 ms in the August research, with the same tokens. It was not shipped, because
   Apple's runtime could not be stopped in the middle of a step. Our own engine can be.
3. **The fastest hardware on a Mac is one we do not use.** Apple's neural chip encoded 15
   seconds of audio in 22 to 32 ms in August. The graphics chip takes 80 ms for 8
   seconds today. We left Apple's runtime because of its 16 second cold start and its
   stalls. Our own kernels on the graphics chip are not written yet.
4. **The model sets the floor.** A take of one sentence must be encoded whole after the
   key is released, because the model was trained to see the whole clip. A model that is
   also trained to read speech in order, with a short look ahead, leaves only the last
   half second to compute at key release.

## The goal

| # | Result | Today | Target |
|---|---|---|---|
| 1 | The wait from key release to text, for a take of any length, on an Apple silicon Mac | Half of takes 181 to 210 ms, 95% within 500 to 600 ms | Half within 150 ms and 95% within 300 ms |
| 2 | One engine of our own on every computer, as fast as what ships there | Apple silicon runs transcribe.cpp: 80 ms for 8 s on an M4 Pro | Our engine at 80 ms or less there, with the same words |
| 3 | A 9.3 second take in under a second on two threads of a slow computer | Met on Windows and Linux x86. Missed on Linux arm64 (1.15 s) and on the Intel Mac (1.1 to 1.5 s) | Met on every reference machine |
| 4 | Memory and start | Our engine holds 118 MB and opens a model in 25 ms. The runtime on Apple silicon holds several hundred MB | Under 150 MB and under 100 ms everywhere |

## How the engine is measured

The rules of [EVAL.md](EVAL.md) hold here too.

- **The measure is what a person feels.** The time from key release to text, for takes of
  2, 5, 10, 30 and 60 seconds, warm, after ten idle minutes, and with every processor
  busy. The middle value and the slowest 5% are both reported.
- **The same words first.** A faster engine is measured on all 1,422 FLEURS clips, and
  its word errors must be inside the margin of the engine it replaces. A new form of the
  model file also passes the ship gate in `boards/gate.sh`.
- **Every time has a spread.** Each figure is the middle of repeated runs with their
  range. Two engines are compared only inside one job on one machine, because the hosted
  machines differ by up to 40% between runs.
- **Reference machines anyone can use.** `engine-bench.yml` runs on GitHub's Windows,
  Linux x86, Linux arm64, Intel Mac and M1 machines. The M4 Pro is measured here. An M1,
  M2 or M3 Mac with a real graphics chip is missing and is needed for result 2.
- **The rivals.** transcribe.cpp on the graphics chip, Apple's runtime on the neural
  chip as FluidVoice uses it, and Apple's own recognizer, on the same takes.

## The order of work

| # | Step | What it needs | Go on when |
|---|---|---|---|
| 0 | Split the wait into its parts on this Mac: the end of the audio, the features, the encoder, the decoder, the text rules, the paste | Timers that exist in the bench tool, and an idle Mac | We know which part is largest for a short and for a long take |
| 1 | Recognize finished stretches while the person speaks, and stop that work the moment the key is released | The engine's abort call, and its use on Apple silicon or a way to stop the graphics chip's work | The same tokens as today on every test take, and the wait never longer than today at any release moment |
| 2 | Our own kernels on the Mac's graphics chip | A probe first: one matrix product in the model's own shape against what 80 ms implies | The probe beats what ships. Then the encoder, then the same-words gate |
| 3 | A model that also reads in order, with a short look ahead | Training, as a seventh trial after the six in [PLAN.md](PLAN.md) | No loss on the gate sets when it reads the whole clip, and the last half second is all that is left at key release |
| 4 | A model file made for the kernels: fewer bits per weight, trained that way | Training after the full run, and new kernels | The ship gate, at a smaller file and less time |
| 5 | Names taken from where the person writes, and a search over several candidates | The decoder, which is 1.5% of the time | More drafts on the dictation board need no edit, at no visible cost in time |
| 6 | The small costs the ledger lists: 20 to 60 ms of repeated header decoding, the two convolutions in 4 bits, a cache of the position tables | The engine only | Each is faster on the reference machines with the same words |

Steps 0, 1, 2 and 6 cost nothing and need no server. Steps 3 and 4 are where the engine
and the model meet, and they follow the model's full training run.

## What is not known

- **How the wait divides.** Step 0 measures it. If recognition is under half of the
  wait, steps 1 and 3 matter more than step 2.
- **Whether our own kernels can beat the graphics chip's library.** On the processor a
  kernel in the model's shape did twice the library's rate. Nothing says the same holds
  on the graphics chip until the probe runs.
- **M1, M2 and M3 Macs.** None is here to measure.
- **A model that reads in order.** Published models of this family lose some accuracy in
  that mode. Whether ours can keep full accuracy when it reads the whole clip is what
  the trial shows.
