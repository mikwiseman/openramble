# Teaching our speech model one person's voice, on that person's Mac

A trial in MLX, Apple's library for its graphics processors. It does on the Mac itself what `../../daily-teach` does on a rented card: for the blocks of the
encoder it learns a scale and a shift for the 1,024 values that enter them, x * (1 + s) + t. Nothing of it is in the app, nothing is sent anywhere, and
whether it helps anybody is not known yet. If it does, the same steps go to MLX Swift, which is why the code is short and has no other parts than numpy.

| file | what it does |
|---|---|
| `model.py` | reads the app's model file and computes it: mel, encoder, the network of past words, the joint network, the pieces of a text |
| `loss.py` | the TDT loss of one clip and its gradient |
| `teach.py` | the recipe of `../../daily-teach/server/learn.py`; writes the numbers `../../daily-teach/fold.py` reads |
| `thin.py` | a second way to teach, with thin matrices beside every matrix of the encoder and the joint network, and what it costs; see its own section |
| `crowd.py` | makes the public clips the model is held on: one voice, voices over each other, strangers alone, with and without Voice Lock |
| `measure.py` | what it costs on this computer (`cost`), and whether the loss on lessons nobody taught falls (`learns`) |
| `collect.py`, `pack.py`, `company.md` | the file of other people's clips that the app downloads: where they come from, and how it is made again |
| `test_loss.py`, `test_crowd.py`, `test_model.py`, `test_thin.py` | see "How it was checked" |

## Run it

    python3 -m venv ~/mlx-teach && ~/mlx-teach/bin/pip install mlx numpy
    ~/mlx-teach/bin/python crowd.py PUBLIC 30 VOICES SPEAKER
    ~/mlx-teach/bin/python teach.py LESSONS.jsonl WAVDIR MODEL.gguf OUT --blocks 4 --public PUBLIC
    python3 ../../daily-teach/fold.py MODEL.gguf MINE.gguf 1 OUT/s1.f16 OUT/s2.f16 OUT/s3.f16

The download is 53 MB for macOS 15 on Apple silicon (MLX 0.33.0 for Metal 46.7 MB, its Python part 0.7 MB, numpy 5.5 MB). `MODEL.gguf` is the app's own file
(894 MB), which is on the Mac already. `LESSONS.jsonl` has `{"id", "audio", "duration", "text"}` a line, `PUBLIC` holds WAV files of other people. `VOICES` are recordings of single people who speak alone,
`PERSON-*.wav`, and `SPEAKER` is `weight.bin` of the model that knows voices, which the app has too.

**Voice Lock.** A public clip with an `.npz` beside it is heard with the lock on. That file says whose voice the lock listens to and how much every 80 ms sound like it; `crowd.py`
gets both from the engine itself. So the encoder is held with the lock on as well as off, and where only strangers speak, words cost something (`QUIET`): the loss of the empty
text, divided by the 80 ms steps of the clips with strangers alone. That is what our training code does (`row_normalized_empty_label_loss`). `teach.py` needs neither the engine nor the model that knows voices. A pack of public clips can be made once, for
everybody.

**`--blocks N`** teaches what enters the last N blocks. Everything before them never changes, so it runs once and its output is kept in half floats: 2 KB for
each 80 ms of sound, 1.5 MB a minute. After that only N blocks run. The weights of the blocks before are read one block at a time and dropped again.

**N = 0** teaches a scale and a shift on what the encoder puts out. That is the last tensor pair of the encoder, `enc.blocks.31.norm_out.weight` and `.bias`:
the output is `norm * weight + bias`, so weight * (1 + s) and bias * (1 + s) + t is exact, and no layer of Voice Lock comes after it. `fold.py` never touches
that pair and refuses a file with 2,048 numbers, so `teach.fold_output` writes it. `joint.enc` would be the wrong place: its weights are 8 bits in groups of
32 inputs that share one scale, so a scale for each input would have to be rounded.

**One clip at a time.** The gradients of a batch of 60 seconds are added up clip by clip. That is the same as the batch, needs no padding and no masks (the
engine has none), and the memory is that of the longest clip.

**The loss is light.** A plain TDT loss computes 8,198 scores in every cell of frames times pieces of text. For a clip of 25 s that is 39,680 cells and 208
billion products, as much as 27 of the encoder's blocks. Which cells matter is known after the first time: in all the others fewer than 1 in 10^20 of the ways
pass. Those are left out from then on. Of that clip 1 cell in 23 is left, of one of 11 s 1 in 12, and the loss is the same to 12 digits, before the teaching
and after it.

## What differs from the recipe, and what is missing

- The public batch has 60 seconds; there it is one file of 97. What the files there hold (cafes, music, distant rooms, the lock on, other languages) is known, how much of each is
  not. `SHARES` in `crowd.py` is a choice: half with the lock off, a fifth the owner alone, a fifth the owner over one or two others, a tenth strangers alone.
- The training code there could not be read here (`run_people`, `voice_addon`). Taken from `../../voice-2026-11/train/train.py` instead: loss divided by the
  pieces of the batch, `sigma` 0.02, no dropout. If the lessons get noise or a change of level there, they don't here. `voice_addon.list_form`, which refuses
  texts that cannot be right for their sound, is missing: only texts the model cannot write and clips over 30 seconds are left out, and the first line printed says how many are used.
- The 8-bit weights are unfolded, and the values that meet them are not rounded. The engine rounds both.
- **The rate is the same for all numbers, and it does not fit all of them** (in the recipe on the server, too). A shift moves by up to 0.001 a step. What
  enters the first block is typically about 245, the blocks after it 5, the last block 0.4, and the encoder's output is about 0.02. So for N = 0 a step is a
  twentieth of a value, and the loss rises again in the third pass; for the blocks in the middle a shift hardly moves and the scales do the work. With
  `--sized` a shift counts in the size of the values that enter its block; see "Shifts in their own size". It is off unless asked for.

## How it was checked

    python3 -m unittest test_loss test_crowd
    MODEL=<model file> ORE=<ore-cli built from engine/> CLIPS=<folder of WAV files> SPEAKER=<weight.bin> python3 -m unittest -v test_model

- **Text:** 7 clips of LibriSpeech dev-clean by 7 people, 3 to 29 seconds: the pieces are the engine's, all 406 of them. The encoder's output is 1.5 to 5.3
  parts of 100 apart from the engine's, on one clip of 4 seconds 11.8.
- **Where that comes from:** the engine rounds the values to 8 bits. With the same rounding put in, single blocks are 0.00003 to 0.003 apart from the engine,
  no more than they are from themselves after a change in the sixth digit of what enters. The mel numbers agree to 0.000003.
- **Voice Lock:** the same 7 clips with the lock on, each once listening to the one who speaks and once to somebody else. The words are the engine's in all 14; one comma differs. The
  encoder's output is 1.4 to 4.4 parts of 100 apart, as with the lock off, and with the engine's rounding so are single blocks.
- **The price of strangers' words:** its gradient through real blocks with the lock on, against finite differences, within 3 parts of 100.
- **Loss:** against all ways written out one by one (up to 6 frames and 3 pieces), against finite differences, and against the PyTorch loss our models are
  trained with (`tdt_loss.py`, itself checked against NeMo), values and gradients. The PyTorch part is skipped without torch.
- **Gradient through real blocks:** against finite differences, within 2 parts of 100. With checkpoints it is the same gradient.
- **Leaving cells out:** on 12 lessons after a full training with N = 0 the loss is the same to 12 digits with those cells and without them.
- **Half floats**, which a Mac's graphics processor will use: on a clip of 8 s with 4 blocks the loss's gradient is 0.7 to 1.6 parts of 100 apart from
  float32. For the public clips it hangs on how large the learned numbers are: at 0.01 it is 1.3 to 3.8 parts of 100 on five clips of six, with the lock on or off, and 10 on the
  sixth; at 0.001 it is 15 to 27, and at 0.0001 noise alone, for then the change is lost when x * (1 + s) + t goes back to half floats. So in the first steps nothing useful holds the
  model, while it has hardly moved. All this was checked on a common processor.
  `--exact` teaches in float32. On an M4 Pro, one English and one Russian speaker, one training each: the learned numbers are 1.5 and 2.6 parts of 100 apart, the public clips moved equally far
  (0.854 and 0.170 parts of 100), and the wrong words on held-back speech are 170 and 170 of 2,983, and 153 (half floats) and 149 of 2,356, the 4 words in 2 clips. So half floats stay: 48 seconds
  against 64, and 2.1 GB against 2.5.
- **Into the file:** made-up numbers for 3 blocks through `fold.py`, and for N = 0 through `fold_output`. The engine writes the same text as this code with
  both.

**Does it learn?** One reader of LibriSpeech dev-clean, 36 clips of one chapter (5.2 minutes) as lessons, 9 clips of another chapter (1.0 minute, 184 words)
held back, 5.4 minutes of 16 other people to hold the encoder. The lessons' text has the reference's words and, where both agree, our model's capitals and
marks.

| loss a piece of text | lessons | held back | public clips moved |
|---|---|---|---|
| before | 0.1232 | 0.1381 | 0 |
| N = 0, each training | 0.1160, 0.1164, 0.1163 | 0.1354, 0.1355, 0.1339 | 0.0010, 0.0010, 0.0011 |
| N = 0, their average | 0.1162 | 0.1349 | 0.0008 |
| N = 4, each training | 0.1134, 0.1134, 0.1133 | 0.1361, 0.1359, 0.1361 | 0.0006, 0.0006, 0.0007 |
| N = 4, their average | 0.1134 | 0.1360 | 0.0006 |

So the gradient points the right way. It says nothing about use: the model already had 2 of those 184 words wrong, and still has 2 after every training.

**And Voice Lock?** The same lessons, one training each, with 8 minutes of public clips made by `crowd.py` from 20 people of LibriSpeech test-clean. Read on 60 clips of 20 other
people, all with the lock on: 24 in which only strangers speak, 36 with the owner in them.

| N | public clips in the teaching | loss, held back | clips moved | strangers: how unlikely silence is, for each 80 ms | written in | owner silenced |
|---|---|---|---|---|---|---|
| | not taught | 0.1381 | 0 | 0.0028 | 4 of 24 | 0 of 36 |
| 4 | lock off only | 0.1360 | 0.0007 | 0.0027 | 4 of 24 | 0 of 36 |
| 4 | with the lock on, no price | 0.1360 | 0.0007 | 0.0027 | 4 of 24 | 0 of 36 |
| 4 | with the lock on, `QUIET` 1 | 0.1360 | 0.0007 | 0.0026 | 4 of 24 | 0 of 36 |
| 4 | with the lock on, `QUIET` 10 | 0.1366 | 0.0008 | 0.0021 | 4 of 24 | 0 of 36 |
| 32 | lock off only | 0.1349 | 0.0046 | 0.0030 | 4 of 24 | 0 of 36 |
| 32 | with the lock on, `QUIET` 1 | 0.1349 | 0.0060 | 0.0027 | 4 of 24 | 0 of 36 |

So five minutes of lessons don't harm the lock, whether the model is held with the lock on or not. This is too little to say what the price and the clips with the lock on are good for: on
the server, where one person's 42 minutes taught and nothing held the model, the lock broke.

**Shifts in their own size.** The same lessons once more with the last 4 blocks, 8 minutes of public clips, three trainings each and their average. "Moved" is over 20 of the clips of other people,
with the lock on.

| a shift of 1 means | loss, lessons | loss, held back | each training | clips moved |
|---|---|---|---|---|
| (not taught) | 0.1232 | 0.1381 | | 0 |
| 1, as so far | 0.1134 | 0.1361 | 0.1360, 0.1361, 0.1361 | 0.0007 |
| the size of its own channel | 0.1117 | 0.1362 | 0.1362, 0.1362, 0.1363 | 0.0009 |
| the size of its block, `--sized` | 0.1080 | 0.1349 | 0.1348, 0.1349, 0.1351 | 0.0015 |

So with `--sized` four blocks learn from five minutes what all 32 learned without it (0.1349, one training), in a fifth of the time. One speaker and one minute of held-back speech: a reason to test it
properly and nothing more. It is also a faster rate for the shifts, and more passes or a higher rate for all numbers were not tried beside it. The test is in `../README.md`.

## What it costs

Measured on a Linux machine with 4 virtual cores (Xeon, 2.1 GHz), 3 threads, float32, clips of 2 to 20 seconds. The mlx-cpu wheel brings a slow reference BLAS
(0.7 billion products a second); OpenBLAS was put in its place (about 45 billion). A whole teaching with as many public minutes as lessons is twice "once",
then the first time, then nine times (3 passes, 3 trainings) the two "each time" columns; the difference of the first time counts once.

| N | once, a minute of sound | lessons, the first time | lessons, each time | public clips, each time | whole teaching, a minute of lessons | MLX's memory | the program |
|---|---|---|---|---|---|---|---|
| 0 | 16.5 s | 7.5 s | 1.4 s | 0.0 s | 52 s | 0.31 GB | 1.02 GB |
| 4 | 17.4 s | 13.7 s | 6.3 s | 3.0 s | 126 s | 0.70 GB | 1.43 GB |
| 8 | 16.5 s | 18.2 s | 10.3 s | 5.8 s | 186 s | 1.12 GB | 1.83 GB |
| 32 | 10.6 s | 48.8 s | 37.9 s | 23.5 s | 585 s | 4.10 GB | 4.80 GB |

In half floats, as on a Mac, the longest lesson (19 s) takes 0.47 GB of MLX's memory with N = 4 and 0.67 GB with N = 8, measured here as well. With N = 32 it
should be 2.2 GB, and 1.9 GB with checkpoints: that is reckoned from the two, not measured.

**On a Mac, measured once:** an M4 Pro taught N = 4 with 20.2 minutes of lessons and 20 minutes of public clips, all three trainings, in 89 seconds and with at most 2.1 GB (23 December
2026, before Voice Lock was in). The table below says 1 to 2.7 minutes for that.

**All 32 blocks on the same Mac**, one step with a minute of lessons and a minute of public clips, three times (`measure.py cost`, 23 December 2026, 13:56): 1.2 s for a minute of lessons and 0.7 s for a minute
of public clips, each pass; before that 0.7 s once for each minute of sound; at most 2.54 GB of MLX's memory, without checkpoints. The run gave way to other work a third of the time, so it can be faster.
With as many public minutes as lessons that makes 1.9 s for a minute of speech and pass: reckoned, not measured, 6 minutes for 21 minutes of speech, 3 passes and three trainings, and 20 minutes
with 10 passes. A whole lesson with all 32 blocks has not run to its end on a Mac yet.

**The estimate for other Macs and other N.** A minute of sound through one block is 18.8 billion products, and as many on the way back. A lesson
goes forward twice and back once each time, a public clip once and once. That makes 1.5, 4.9, 8.3 and 29 trillion for a minute of lessons with N = 0, 4, 8 and
32. How fast a Mac does them:

- Our own engine on an M4 Pro takes 121 ms for 30 seconds with 24 such blocks (`../../own-engine-2026-11/LEDGER.md`), 1.9 trillion a second.
- An M1 with 8 graphics cores does 0.26 of an M4 Pro with 20 in the same kind of work (the prompts of a 7B model in llama.cpp, 117 and 450 tokens a second,
  github.com/ggml-org/llama.cpp/discussions/4167), so 0.5 trillion.
- MLX on short clips will hardly reach that. The range below goes from all of it down to a third of it. An M4 Pro with 16 graphics cores needs a fifth more.

| half an hour of lessons | N = 0 | N = 4 | N = 8 | N = 32 |
|---|---|---|---|---|
| M4 Pro, 24 GB | 0.5 to 1.5 min | 1.5 to 4 min | 2.5 to 7 min | 8 to 23 min |
| M1, 8 GB | 1.5 to 5 min | 5 to 15 min | 9 to 25 min | 40 to 120 min, with checkpoints |

Up to N = 8 the memory is no obstacle for an M1 with 8 GB. N = 32 fits by the numbers, but beside macOS and open programs it will be tight. The program then
puts checkpoints between the blocks by itself.

## A second way: thin matrices (31 December 2026)

For somebody who has read known sentences there is a stronger lesson. Beside each of the 11 matrices of every block and the 3 of the joint network stands a thin one of rank 8, 9.3 million
numbers in all where the first way has 65,536. It hears each lesson 20 times, slower, as it is or faster and with parts of the picture blanked, in one training and without clips of other people.
`thin.py` computes it, and `Packages/LessonHelper` has the same in Swift (`ThinPupil`). Nothing of the app calls it yet.

**Is it right?** With a tenth left out by chance the slopes agree with finite differences to 3 parts of 100, along all numbers and along the joint network's alone. The PyTorch program that chose
this lesson gives the same slopes to 1 part in 80,000, the Swift one to 5 in 1,000 or better. Half floats on an M1 differ from whole ones by 1.6 parts of 100.

**What it costs.** An M1 with 7 GB (`macos-15`, one of GitHub's, virtual), twelve sentences read by the Mac's own voice, 33 s in all, 3 passes, of which the first is slower. "Today" is the first way
with all 32 blocks and as much of other people as of the person. Seconds for a minute of lessons and pass, in passes 2 and 3; the time is reckoned from the faster of the two, for 21 minutes of lessons.

| | a sentence of 2.8 s | two together, 5.5 s | MLX's memory at most | 21 minutes of lessons |
|---|---|---|---|---|
| today (3 passes, 3 trainings) | 12.9 and 11.9 | 9.3 and 9.4 | 1.9 GB | 29 to 37 min |
| thin, one clip after the other (20 passes) | 18.7 and 18.2 | 13.8 and 15.8 | 2.2 GB | 96 to 128 min |
| **thin, as it is now** (20 passes) | 10.4 and 8.9 | 8.5 and 11.9 | 2.4 GB | **59 to 62 min** |

Three things made it twice as fast without another result: the clips of a step go through the blocks together, the next block is prepared while the graphics processor computes this one, and all
numbers lie in one row, so that a step is one piece of work and not 700 (49 ms instead of 149). As with the first way, cells of the loss that no way passes are left out from the second time on.

An M4 Pro took 9.4 minutes for today's lesson in the finished helper. With the same ratio the new one takes it 15 to 20 minutes: reckoned, not measured. The numbers of two runs on GitHub's machine
lie up to a third apart. Not measured: the Swift lesson on a Mac, and what a dictation waits meanwhile.

**Into the model file.** The matrices are written anew in the file's 8 bits. What a lesson changed by less than half a step gets lost. After three steps of training
that is between a seventh and a third of what was won on one sentence; after the 800 of a whole lesson it wasn't measured apart, but every reading that chose this lesson was from a written file.

**Does it harm?** `whole.py` gave a whole lesson on the same M1 to each of the three readers of LibriSpeech dev-clean with the most minutes, people whom Ramble understands well. 6 to 7 minutes of each
taught, in 13.5 to 15.1 minutes and at most 2.5 GB. With that pace 21 minutes would take 45, because these sentences are longer. The engine read everything from the written file. Shipped model, then taught:

| reader | own sentences held back, wrong words | the same over a stranger, lock on | only strangers, lock on: clips of 30 with words | words there |
|---|---|---|---|---|
| 652 | 8, then 7 of 164 | 23, then 18 of 372 | 4, then 4 | 62, then 76 |
| 1993 | 5, then 4 of 126 | 27, then 21 of 579 | 11, then 13 | 196, then 223 |
| 1462 | 1, then 2 of 307 | 11, then 10 of 440 | 6, then 7 | 101, then 126 |
| together | 14, then 13 of 597 | 61, then 49 of 1,391 | 21, then 24 of 90 | 359, then 425 |

So the readers themselves are not harmed, and nobody is silenced. **But Voice Lock leaks a little more**: a fifth more words of strangers, and more for each of the three. It doesn't break as it did on the
server. The app's own check (`LessonVerdict`) allows no clip a word more, so it would refuse all three of these versions, and it should. Before this lesson goes into the app, clips of other people
with the lock on have to hold the model, as in the first way. That makes it about twice as long, and it isn't tried yet. Three readers and 90 mixtures show the direction, not its size.

    python3 thin.py cost LESSONS.jsonl WAVDIR MODEL.gguf
    python3 whole.py LIBRISPEECH MODEL.gguf SPEAKER ORE_CLI OUT
    MODEL=... CLIP=... TEXT=... python3 -m unittest -v test_thin
