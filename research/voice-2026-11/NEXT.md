# The next build: text you do not have to fix

Written on 30 November 2026. The sources are in
[notes/next-build.md](notes/next-build.md). The model work is in
[PLAN.md](PLAN.md), and crowded places are in [CROWD.md](CROWD.md).

## The goal

OpenRamble is the best dictation that runs on the device, on the one public
board that scores dictation apps. The board is Voice Arena's Dictation Bench. It
counts the share of drafts that a person can send without a single edit.

| Tool | Drafts that need no edit | How it works |
|---|---:|---|
| The leaders: Function Voice, Aqua Voice, Wispr Flow | 79% to 83% | Cloud recognition and a cloud model that rewrites |
| Spokenly | 74% | Cloud recognition, and rules that only remove fillers and write numbers |
| ChatGPT and Claude | 64% | Cloud, nearly word for word |
| Superwhisper | 60% | Cloud at its default settings |
| Apple Dictation | 35% | On the device. It is the only such tool on the board, and it is last. |
| OpenRamble | being measured | On the device |

Spokenly matters most to us. It reaches 74% without a model that rewords, so the
upper part of the board is open to an app that keeps our promise never to reword.

The judges do not count punctuation, capital letters, or whether a number is
written in words or digits. They count wrong words, leftover hedges, wrong names,
and anything that must be exact, such as an e-mail address.

## What goes into the build

Ranked by how strongly the evidence says people feel it.

| # | Direction | Today | What we build | On the device |
|---|---|---|---|---|
| 1 | Hedges and restarts | Clean Verbatim removes "um", stutters and "scratch that". It keeps "I mean", "kind of" and "I think we, we should". | Clean Verbatim also removes hedges and repeated starts. It still only deletes words. | Yes |
| 2 | Exact text | No formatting of e-mail addresses, links or file names. | Rules that write a spoken e-mail address, link, file name and number in its written form. A rule changes only the form it matches. | Yes |
| 3 | Names from where you write | The dictionary, and the model leans toward its spellings. Nothing is read from the app before recognition. | Read the field you are typing in, take a short list of names from it, and lean toward them for this take. | Yes. It changes our privacy text, so Mik decides. |
| 4 | Learning from your edits | It exists and is off. | On by default, with a small notice and an undo each time a word is learned. | Yes. Mik decides. |
| 5 | Microphones | On this Mac the microphone opens in 77 ms, and 31 of 178 takes lost up to 0.2 s at the start. Bluetooth is not measured. | Measure AirPods, then fix what the numbers show. It is the fourth most common complaint about dictation apps. | Yes |
| 6 | Long takes | Half of all takes have text in 0.2 s, and long takes wait 0.4 to 0.8 s. | Text within the same short time for a take of any length. | Yes |
| 7 | A public score | Word errors on read speech. | Our number on the board's 151 public clips, then a request to be listed. | The scoring sends public clips' text to a judge model. |

Left for the build after this one:

- **Our own model.** Crowds, Russian and Hebrew come from the training in
  [PLAN.md](PLAN.md), which waits for the server account.
- **An iPhone keyboard.** The three leading apps began dictating inside their
  keyboards a week ago. It is a project of its own, after the App Store listing.
- **Corrections in ordinary words,** such as "Tuesday, no wait, Wednesday". The
  board does not count them.

## Where we already lead

- Text that cannot be pasted waits on the panel, which answers the most common
  complaint about dictation apps.
- A lost take can be recognized again from the Library.
- The median wait is among the fastest of any app measured.
- The app cannot answer a dictated request in place of typing it. That cost three
  apps on the board whole drafts.

## How we keep it honest

- The board's 151 public clips are a test only. No rule is tuned on them, because
  the other 608 clips are private and a tuned score would not hold there.
- Every rule is built on our own development clips and must leave the 1,422 clean
  test recordings word for word as they are, apart from the words it is meant to
  remove.
- Our first score comes from audio files and one judge, so it guides the work. The
  official score needs the board's own run through the microphone path.
