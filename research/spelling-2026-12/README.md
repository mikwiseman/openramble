# English words in a Russian sentence (24 Dec 2026)

People who dictate in Russian say English words all the time. Voice 5.1 hears most of them right and
writes many in Russian letters: "диджитал", "реал тайм". It knows the other spelling too. So the engine
asks for it, and the spelling that people type stays. There is no second model, no setting and nothing to
choose: `ore_usual_spelling` at the end of `engine/src/ore_decoder.c`.

## How it works

1. The take is recognized as before. In every piece with Russian letters the decoder notes how many nats
   the best piece in Latin letters was behind.
2. If it was nowhere behind by less than 8, that is all. In plain Russian words it is 10 or more, so
   most plain Russian takes end here.
3. Otherwise the decoder reads the same encoder output once more with 5 nats added to Latin letters, and
   if needed once more with 8. It still writes only where it had decided to write, and a word keeps one
   alphabet. That gives "digital" and "real time", but also "deploy" for "деплой".
4. In each place where the two texts differ (at most three words against four), the Latin spelling wins if
   - **it sounds the same**: of the consonants that are left when both are written with the same signs,
     one of two or three may differ, or half of four and more. One consonant is too few to tell;
   - **and people type it more often**, by `spelling.bin`: the average over the words of the place.
5. A word keeps the size of its first letter. Names keep the large letters the model gives them.

Left alone: words from the person's dictionary, words that Voice Lock's second look put in, and texts in
Ukrainian, Bulgarian and other languages with these letters (the test of `core/ramble-text/src/cyrillic.rs`).

So are 28 mishearings that the app's own dictionary repairs. It knows "фичер флэк" as "feature flag" and
"брандж" as "branch". On the first Mac run the engine made "фичер Fleck" and "brands" of them, and then the
dictionary knew neither. They are in the table as phrases that nothing outweighs.

## The table

`scripts/build_spelling.py` makes `spelling.bin` (1.27 MB, 401,374 words and the 28 mishearings, hashes
only) from word counts in Russian sentences, that is, with at least three Russian words and at least half of
the words Russian:

- Habr Q&A (`its5Q/habr_qna`, CC0): 19 million words of technical questions and answers, code left out;
- Russian web pages of FineWeb-2 (ODC-By): 96 million words from four files far apart. Two of them were
  also counted for large letters, leaving out the first word of each sentence.

One source is not enough. By Habr alone "дом" would become "dom". By web pages alone fewer technical words
come out in Latin letters. The plain average of the two rates did as well as eight other ways to join them.
An English word that is in SCOWL and a Russian word that is in `ru-words.bloom` get a floor, because rare
words are missing from any count.

## Result

Public recordings, used for tests only. Settings were chosen on one half of the talk. The rule for passing
was written before any number was read, and the other half was opened once. Voice 5.1 Q8_0, one guess
(greedy, as on Mac and iPhone), pure C kernels, x86-64.

| Recordings | What was counted | Before | After |
|---|---|---|---|
| Russian talk with English words, 337 videos, last half (CS-YODAS) | English words not right, of 463 that a second model also hears | 120 | 72 |
| | English words not right by the caption alone, of 667 | 292 | 222 |
| | all wrong words of 100 | 23.74 | 23.16 |
| Read sentences, 337, one reader (CS-FLEURS) | all wrong words of 100 | 19.6 | 17.6 |
| A Russian podcast typed by people, 87 clips | English words not right, of 128 | 52 | 40 |
| Plain Russian, 200 takes | takes changed / worse | | 3 / 1 |
| Plain English, 200 takes | takes changed | | 0 |
| Russian and English one after the other, 200 takes | all wrong words, difference | | +0.02 |
| Ukrainian and Bulgarian, 40 takes | takes changed | | 0 |

"Not right" is a wrong word, or Russian letters where people type Latin ones more often. English letters
where people type Russian ones ("deploy") count as not right too. By the same talk's captions letter for
letter, which know nothing of the table, 0.6 to 0.7 fewer words of 100 differ.

With **four guesses**, as on Windows, Linux and the server, 80 videos of the first half: 60 to 39 English
words not right of 153 (one guess on the same videos: 62 to 43).

**Cost**, four threads, x86-64: a plain Russian take of 5 seconds takes 3 ms longer (under 1%). A take of
14 seconds full of English words takes 90 ms longer than its 1,030.

## What it does not do

- A Russian ending on an English word gets lost: "в Яндексе" can become "в Yandex".
- "Брекзит" became "Brexit" once in plain Russian. Both are typed.
- An English word that the model misheard stays misheard. That was 1 in 8 of the English words in talk.
- What a person taught Ramble to replace is known here only by its right form. Taught "клод" for "Claude",
  Ramble can still get "cloud" from here. The heard forms have to be handed over too.

## Tried and left out

- **A lean without the table** writes "deploy" and "bitcoin" where people type "деплой" and "биткоин".
- **A second model for English words.** GigaAM writes even more of them in Russian letters. A small
  English model hears some words better, but it hears English everywhere, and by sound and spelling alone
  it spoils more Russian words than it repairs.
- **Counting a Russian word by its stem** changed nothing.

## Run it again

```sh
cmake -S engine -B /tmp/ore && cmake --build /tmp/ore --target ore-cli
TABLE=Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin
# a text file with one 16 kHz WAV a line, clips of any length
ORE_WHOLE=1 /tmp/ore/ore-cli dump "$MODEL" /tmp/ore/list 4 | cut -f1,2 > /tmp/ore/without.tsv
ORE_WHOLE=1 /tmp/ore/ore-cli dump "$MODEL" /tmp/ore/list 4 --spelling "$TABLE" | cut -f1,2 > /tmp/ore/with.tsv
```
