# The whisper round: from 25 files to the result

State of 31 December 2026: everything here is ready, and nobody has recorded anything. RULE.md isn't fixed yet.

People whisper ten sentences to their MacBook ([the app](../../web/voices/README.md#the-whisper-round)) and send a file. This kit plays the same recordings to four other dictation apps, takes Ramble's texts from the reader, and counts. What counts stands in [RULE.md](RULE.md), and the kit does no more and no less.

Tried on 31 December 2026 with made-up people and made-up apps, in Python 3.9 and Chromium. **Not tried yet: a real app, a real whisper, `soundway` since its place for notes changed.** Before the real round do all of it once with one file of a try, in folders of its own: `voices.py --whispers --folder ~/Try receive --try`, then `prepare.py --rehearsal ~/Try ~/Try-Count`, and everything below. The practice sound needs a second file there, with its number in `~/Try/left-out.txt`. Such a round says REHEARSAL at every step and never gives a sentence.

## Before anybody gets the app

- **The first microphone against what macOS gives.** The other apps hear the first of the three microphones, 29 dB louder, because that is how macOS was seen to hand it out. Record one whisper both ways and compare. If macOS gives something better, RULE.md says that nobody records yet.
- **Contracts.** The paper that people sign names Wispr Flow, Typeless and Superwhisper and says that a contract holds each of them to Europe's rules. Wispr Flow and Typeless publish theirs. Superwhisper gives its own only on request: without it in hand its name goes out of the paper (`web/voices/whisper/words.json`) and it hears nobody.
- **One whole try** with somebody who is never counted, as above, with the real apps.

## The order

Everything stays on the Mac, and only the three online apps send what they hear. All commands run in this folder. Python needs numpy.

| | What | How long |
|---|---|---|
| 1 | **RULE.md is fixed** before anybody gets the app: `python3 -B prepare.py --fix 0.80.0 COMMIT`, with the whole commit that this version was built from (`git rev-parse`). From then on every program looks whether a word of RULE.md or `accepted.txt` changed | |
| 2 | **Files come in**, during four weeks. `python3 ../../web/voices/mac/voices.py --whispers receive`. Whoever may never be counted goes into `~/Ramble Whispers/left-out.txt`, one a line: `007 works on Ramble`. **One of these has to be there**, with a whole file: the practice sound is their half minute read aloud | a minute a file |
| 3 | `python3 -B prepare.py ~/Ramble\ Whispers ~/Ramble\ Whisper\ Count` says who counts and which sentence belongs to which room. It makes nothing if a recording is shorter than the recorder counted, and names it | a few minutes |
| 4 | **Ramble reads** ([its own page](reader/README.md)), into `~/Ramble Whisper Count/answers/ramble.jsonl` | |
| 5 | **The other apps listen**, see below | 4 times 75 minutes |
| 6 | `python3 -B count.py --differences ~/Ramble\ Whisper\ Count > differences.txt` goes to a judge who doesn't know which app wrote what. What they accept goes to `accepted-more.txt` in the round's folder, whole lines as in `accepted.txt`. If it is nothing, the file is empty | |
| 7 | `python3 -B count.py ~/Ramble\ Whisper\ Count` writes `result.txt` and `counts.tsv`. **It counts once** | seconds |
| 8 | `python3 -B second.py ~/Ramble\ Whisper\ Count` counts once more and writes `second.tsv`. It was written by somebody who had not seen `count.py`. `cmp` on `counts.tsv` and `second.tsv` says whether they counted the same: if not, nothing is published before it is clear why. Then look at the step that each of them prints. The draws differ, so at an edge the steps can too, and the lower one holds | seconds |
| 9 | `voices.py --whispers forget-films`. Delete the whispers in every app's own history | |

Until step 6 nobody opens the folder `answers`. `count.py` says nothing but what is missing until every app has read everybody.

## The days with the other apps

25 people with ten sentences and one half minute of silence are 275 takes for each app. I reckon with 7 seconds for a sentence and 6 for your hands: about 70 minutes an app, 75 to 90 with pauses. In the silent half minutes the page waits ten seconds more for a text. Two apps on one day, two on another is bearable, and so is one each evening. Finish an app within a day or two, so that it stays one version.

1. `cc soundway.c -framework CoreAudio -framework CoreFoundation -o soundway && ./soundway on` puts output and input on Zoom's virtual device. Volume all the way up, no other sound. `./soundway off` puts it back.
2. `python3 -B serve.py ~/Ramble\ Whisper\ Count`, and open the address in Chrome.
3. Choose the app. The page says how it has to be set. Tick each line after you looked, every time: what you ticked is what is written down. If the maker stores or trains and nothing ends that, say so there: then the app hears nothing.
4. The page plays three tones and says whether they come back unchanged. Then one practice take, which doesn't count.
5. For each take, four presses: **the app's key** starts it, **Return** plays, the page turns black, **the app's key** stops it, and **Return** says that its text is complete. If nothing comes within ten seconds, Return says that.
6. After each take the page compares what arrived with what it played. If a piece is missing or the loudness changed, it goes back to the tones and plays that take once more.

You hear nothing, and the texts are blurred on purpose. After five people the page asks you to stand up. You can stop at any white page or just close the window: it goes on there, also days later. "Once more" is for a wrong key or an app that wasn't listening, ten times for each app, never for a text that looks bad. The tenth is the last, also if the window was closed in the middle.

**Somebody takes the consent back** before the count: `voices.py --whispers receive` or `forget`, and then `python3 -B prepare.py --forget 012 ~/Ramble\ Whisper\ Count`.

## The files, for another program

All are UTF-8. What isn't named here may be ignored.

**The last line of RULE.md**, once it is fixed: `Ramble's version: 0.80.0 . Commit: … . Date: … . Sum: … . FIXED`. The sum is the SHA-256 of everything above this line and then accepted.txt.

**`takes.json`**: `rule` and `accepted` are the SHA-256 of RULE.md and accepted.txt, `version` and `commit` are from the last line of the rule, `rehearsal` says that nothing here may be a result. `people` is a list of `{person, set, why}`, and who has an empty `why` counts. `takes` is a list in the order of playing:

| Field | |
|---|---|
| `take` | the recorder's own name of the recording |
| `person`, `at` | "007", and its place in the round, 0 to 12 |
| `kind` | `whisper`, `silent` (nobody dictates), `practice` (never counted, by somebody who isn't) |
| `room` | the one that was measured: `quiet`, `softer`, `as loud`, `outside`. Empty for `silent` |
| `under` | so many dB the two voices were under the whisper |
| `trouble` | empty, or what the recorder still found wrong after asking twice |
| `said` | the sentence, empty for `silent` |
| `seconds`, `sound` | |

**`answers/wispr-flow.jsonl`, `typeless`, `superwhisper`, `apple-dictation`**: one JSON object a line, `{app, version, setup, take, text, status, why, late, heard_db, at}`. `status` is `played` (a take begins), `ok`, `empty`, `broken` (technical, `why` says it) or `out` (the app is left out). `why` can stand beside `ok` and `empty`, too: something was wrong, and nothing could be played once more. `setup` is what was ticked, with ` | ` between. **The last line of a take with `ok` or `empty` is what counts.** If more than ten takes were `played` once more, nothing is counted.

**`answers/ramble.jsonl`**, from the reader: one JSON object a line, each take once for each row.

| Field | |
|---|---|
| `person`, `take` | as above |
| `row` | `ramble` decides. `ramble-new` has nothing taught and no camera |
| `text` | what stands in the field without a click, or "" |
| `waited` | what waits for a click, or "". It counts as not written |
| `version`, `commit` | as in RULE.md, or both counts refuse |
| `build` | one and the same in every line, or both refuse |

**`accepted.txt`** and `accepted-more.txt`: one sentence a line, `#` begins a remark. In `{a|b|c}` each form is right, and the first is what the person reads. A line in `accepted-more.txt` replaces the one of the same sentence.

**A word** is as RULE.md says. A letter that is written as two signs is the same as one (NFC). ’ ‘ ʼ ` are the same as '. Everything that is no word only separates: "7:30" is two words, "e-mail" too, "don't" is one. A sentence has as many words as its first forms together. Its mistakes are the fewest changed, missing and added words between the text and any choice of the forms, and without a single word written every word as it was read.

**`counts.tsv`**: `row person take room trouble words mistakes`, with tabs, this line on top, sorted by row and then by take. `room` is `silent` for the half minute, and `words` is 0. Only people who count stand in it. `mistakes` stands there with every added word. The count uses `mistakes` or `words`, whichever is smaller, but never for the half minute. Rows: `apple-dictation ramble ramble-new superwhisper typeless wispr-flow`.

**The range**: 10,000 draws of as many people as there are, with putting back. In each draw the mistakes of Ramble are added up, and those of every other app, and the smallest of these is divided by Ramble's. The 100 lowest and the 100 highest are left out. No mistake of Ramble's in a draw is "endless", none on both sides is 1. A room alone is drawn from the people who have a sentence in it, as many as they are, and the result says how many.

## What is in this folder

| File | |
|---|---|
| `prepare.py` | Who counts, which room, one sound for each take |
| `serve.py`, `page.*`, `tap.js`, `soundway.c` | The page and the cable. They talk to this Mac only |
| `count.py`, `words.py`, `accepted.txt` | The count |
| `second.py` | The second count, with nothing in common but `accepted.txt` |
| `reader/` | Ramble itself writes down what people said |
| `rehearse.py` | `python3 -B rehearse.py NEW-FOLDER`: the whole way with 25 made-up people, four times, with a known truth and both programs |
| `test_kit.py`, `page.test.mjs` | `python3 -B -m unittest test_kit test_second`, and `node page.test.mjs` (needs Playwright, 4 minutes) |
