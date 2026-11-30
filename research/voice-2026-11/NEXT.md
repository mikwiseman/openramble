# The next build: text you do not have to fix

Written on 30 November 2026. The sources are in
[notes/next-build.md](notes/next-build.md). The model work is in
[PLAN.md](PLAN.md), and crowded places are in [CROWD.md](CROWD.md).

## The goal

OpenRamble is the best dictation that runs on the device, on the one public
board that scores dictation apps. The board is Voice Arena's Dictation Bench. It
counts the share of drafts that a person can send without a single edit.

The numbers below are for the board's 151 public clips, which we can run
ourselves.

| Tool | Drafts that need no edit | How it works |
|---|---:|---|
| The leaders: Function Voice, Aqua Voice, Wispr Flow | 81% to 83% | Cloud recognition and a cloud model that rewrites |
| Spokenly | 76% | Cloud recognition, and rules that only remove fillers and write numbers |
| ChatGPT and Claude | 65% to 66% | Cloud, nearly word for word |
| Superwhisper | 62% | Cloud at its default settings |
| **OpenRamble 0.44.0** | **50%** | On the device |
| Apple Dictation | 35% | On the device. It is the only such tool on the board, and it is last. |

Our 50% comes from audio files and one judge, Claude Opus 5.5 with the board's
own rules and counting. It guides the work, and it is not an official score.

Spokenly matters most to us. It reaches 76% without a model that rewords, so the
upper part of the board is open to an app that keeps our promise never to reword.

## What our 75 failed drafts needed

| Kind of edit | Drafts that needed it | Score if it were fixed, at most |
|---|---:|---:|
| Hedges and repeated starts. "like" alone is 16 cases. | 33 | 61% |
| The same, plus exact text such as e-mail addresses, links and code names | 50 | 69% |
| Wrong words and names | 40 | 70% if only these were fixed |
| A better model with the same rules | | 83% |

- **Rules that are safe reach 53.6%, not 69%.** The 69% assumed a rule could make
  every such edit. The rules are now built, in pull requests 126 and 127, with no
  meant word lost on any test. Hedges and repeated starts gave 2.7 points and
  e-mail addresses and links 0.6. The rest of the hedges are mostly a "like" in
  the middle of a sentence, which a rule cannot tell from a "like" that is meant.
  The rest of the exact text is names and code names, which no rule can know.
- **A better model adds 12 points by itself.** We put the best open English model,
  Qwen3-ASR 1.7B, through the same clips and the same text pipeline. It scored 62%,
  and its drafts with wrong words fell from 40 to 21. It is the teacher our own
  model learns English from in [PLAN.md](PLAN.md).
- **Together they reach the top of the board.** With the rules on top of that
  model's drafts the score would be up to 83%, which is where the cloud leaders
  are.
- **Long takes fail for every model.** Only 1 of 10 long drafts needed no edit,
  with our model and with the better one.

The sizes in the table are upper limits, and the first two rows proved far above
what safe rules deliver. So the order of the levers is now this:

| Lever | Worth | What it needs |
|---|---|---|
| A better model | 12 points, measured | The training in [PLAN.md](PLAN.md) |
| Names and code names from where you write | up to 8 points | Reading the field you type in, which is Mik's decision |
| Hedges in the middle of a sentence | up to 8 points | Something that judges each word in its sentence and can only delete, such as a small model. It is a study before it is a feature. |
| The safe rules | 3.3 points, done | Merging pull requests 126 and 127 | The files
are `boards/results/dictation-bench-0.44.0.json` and
`boards/results/dictation-bench-qwen3-asr.json`.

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

- **Our own model.** It is worth 12 points on this board, and it brings crowds,
  Russian and Hebrew. It comes from the training in [PLAN.md](PLAN.md), which
  waits for the server account. Its English target gains one measure from this
  page: drafts with a wrong word on dictation speech.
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
