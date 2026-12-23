# What you take back is crossed out

A prototype from December 2026, in [crossing-out](crossing-out). Nothing of it ships.

People correct themselves aloud. "Send it to Anna, no, to Peter" is what was said, and "Send it to Peter" is what was meant. Ramble 0.66 has rules for this, for a day, a month or a number. Here a small net reads the whole sentence and says for each word whether it goes. It only takes words away.

| Said | The text |
| --- | --- |
| Let's meet at **[**five, no, six, no wait**]**, five thirty in front of the cinema. | Let's meet at five thirty in front of the cinema. |
| **[**Can we move**]**, can we push the call to next week? I'm not ready yet. | Can we push the call to next week? I'm not ready yet. |
| Давай встретимся **[**в пять, нет, в шесть, нет, подожди**]**, в половине шестого у кинотеатра. | Давай встретимся в половине шестого у кинотеатра. |
| There's no rush, Friday is fine, and no, you don't need to bring anything. | The same: nothing is taken back. |

This is real output, from the models of the first round. The sentences are made up.

## When it acts

- **Only where somebody corrects themselves:** the words that go must hold a word that takes something back ("no", "sorry", "I mean", "нет", "ой", "точнее"), or the words after them must begin with the same word.
- **Only when it is sure:** 95% for the words together, and 70% for each of them. Otherwise everything stays. A correction that is left in can be seen and deleted. A word that is missing may never be noticed.
- **The text is mended around the gap:** no doubled comma, no comma before a full stop, and a capital at the start of the sentence.

## How it was taught

There are two nets, one for English and one for Russian. Each began as a public one that had already read a lot of text (ELECTRA small, rubert-tiny2). The corrections are invented: a program takes a sentence, puts a wrong word or a false start into it and a "no, wait" behind it, and so knows which words have to go. The sentences come from MASSIVE, FLEURS and Disfl-QA, all CC BY 4.0; Disfl-QA also brings corrections that people wrote. No recording or text of a user was used.

The first English net, which made the examples above, had also read DisfluencySpeech. The second round did without it, and so must the one that ships, unless its licence allows it.

## How it runs

Plain Rust with no dependency and no `unsafe`, on one thread. The library opens no file and no connection: the app gives it the bytes of the model. It compiles for iPhone, Android, the browser and Linux, and has run on Linux only. Mac and Windows have not been tried.

| | English | Russian |
| --- | --- | --- |
| The file: weights in 8 bits, and the word list | 14.1 MB | 30.1 MB |
| A sentence of 15 words | 21 ms | 8 ms |
| A sentence of 40 words | 53 ms | 18 ms |
| Memory of the whole program, with the file in it | 18 MB | 34 MB |

The times are the best of 50 on one core of a server (Xeon, 2.1 GHz), while two trainings ran beside it; the middle ones are up to a third longer. The build is for any x86-64 processor. For one with AVX2 the same code takes about half as long. A text with no word that takes back and no word said twice does not ask the net at all.

**8 bits lose nothing that shows.** On 400 sentences, 200 with a correction and 200 without, PyTorch with full weights and this program cross out the same words in every one.

Most of the Russian file is its table of 83,828 pieces of words. That is the place to save.

To try it, in `crossing-out`:

```
python convert.py MODEL_FOLDER vocab.txt en.net --language en --lower
python convert.py MODEL_FOLDER vocab.txt ru.net --language ru
cargo build --release
echo "Send it to Anna, no, to Peter." | target/release/crossing-out en.net
echo "Send it to Anna, no, to Peter." | target/release/crossing-out en.net --clean
```

`cargo test` needs no model. `compare.py` holds the program against PyTorch, and `examples/measure.rs` takes the times.

## How it would live in Ramble

- **Nothing to learn and nothing to press.** You speak as you do, and the text says what you meant.
- **Nothing is lost.** History keeps the words that were crossed out and shows them so. A tap brings them back.
- **Every word, for those who want it.** Raw dictation stays raw, and never asks the net.
- **On the device**, like everything else. The two files are data, as the speech model is.

## Results

The test: 100 made-up sentences with a correction and 100 without, in each language. Another language
model wrote them without having seen the lessons, and nothing was trained on them. Right means every word
right.

| | English, Ramble 0.66 | English, this | Russian, Ramble 0.66 | Russian, this |
| --- | --- | --- | --- | --- |
| Typed, with a correction | 25 of 100 | 83 of 100 | 17 of 100 | 65 of 100 |
| Typed, nothing to correct | not measured | 100 of 100 | not measured | 96 of 100 |
| Spoken and heard, with a correction | 22 of 97 | 74 of 97 | 6 of 94 | 53 of 94 |
| Spoken and heard, nothing to correct | not measured | 99 of 100 | not measured | 95 of 100 |

"Spoken and heard" is the honest one: computer voices (Piper, two for each language) read the same
sentences, Ramble's recognizer wrote them down, and the net had to work with what it heard. Nine
sentences are left out, because nobody can tell which of the heard words were taken back. Two of the 96 were put right by a
rule that was added after seeing them: a word between quotes is meant.

On 100 much harder sentences, with every odd way to correct oneself, the first nets got 14 of 50 right in
English and 5 of 50 in Russian. Mostly they left the sentence as it was.

**A second round** learned from more invented corrections. In English it finds more, 93 of 100 typed and 83
of 97 spoken, but it also takes words out of sentences that were meant as said, 6 of 100 typed ("Check
[the oven], the cake should be ready by now"). A word that is missing is worse than a correction that is
left in, so the numbers above are from the first round. In Russian the second round changed nothing that
shows: 65 of 100 typed, 48 of 94 spoken.

## What it needs

- **Real rambling.** Invented corrections are cleaner than real ones. A few hours of people who think
  aloud, with the words marked that they took back, would teach more than any number of invented ones.
- **A larger net for Russian**, if that is not enough. The one here has three layers.
- **A try on dictations** of the people who use it, before anybody else gets it.
