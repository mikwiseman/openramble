# Letters nobody said (23 Dec 2026)

In hesitating English, Voice 5 writes a lone small letter where a word was broken off: "so s we can",
"it was f fine". Most of them are the start of the next word. The likely cause is the training text:
the AMI meeting texts type a broken-off start as a bare letter (106 in the 14,584 words of the test
part, beside 170 letters said by name, which carry a dot). A model trained without that habit is the
real answer. Until then the engine takes them out, in `ore_drop_stray_letters` at the end of
`engine/src/ore_decoder.c`.

## How it works

The frames from the word before to the word after are read twice, with the letter and without it. A
letter said by its name owns its frames, and the text is far less likely without it. The letter goes
when it makes the text less than 2 nats (about 7 times) likelier. The model's own score, the length of
the letter and the pause around it do not tell the two kinds apart; this does.

It stays whatever the numbers say when

- the text is not English by the test of [`marks-2026-12`](../marks-2026-12/README.md): two different
  common English words or one short form, no letter outside ASCII, one common word in twelve;
- it is a capital, has a mark, or is the first or the last word;
- another lone letter stands beside it ("x m l"). The same letter again ("f f f after") is weighed as
  one;
- the word beside it is a number ("q four") or has no vowel ("df s");
- it follows "the", "a" or "an" and does not begin the next word: "the h in" is a noun, "the w when" is
  a word begun twice;
- it is "a", "i", or "v" for "versus", or part of a taught word;
- Voice Lock found the letter or the next word by encoding a long gap again: these frames do not hold it.

A long recording is read in windows, and each window is judged alone: its first and last word are edges.
The word after the letter may be the last one.

Nothing else changes: the other words keep their letters and times. It runs before the commas are put
back, so the commas around the letter go with it. `ore_session_set_marks(session, 0)` and
`ore-cli --no-marks` switch both passes off for measuring.

## Result

Voice 5.1 Q8 on an Apple silicon Mac, one guess (greedy), as on the Mac, iPhone and Android. A letter
counts as false when the person who typed the text has no such letter there, or typed the start of a
broken word. Letters inside a name spelled out ("c m d") that the typed text writes differently are
counted apart, because they were most likely said.

| Recordings | False letters | Taken out | Said by name, taken out | Wrong words |
|---|---|---|---|---|
| Earnings-22 calls, second half (750 clips) | 26 and 2 in spelled names | 20 | 0 (*) | 1,862 → 1,843 of 13,233 |
| AMI, one far microphone, second half (750) | 22 and 11 | 15 | 0 | 2,264 → 2,256 of 7,519 |
| Mozilla spontaneous speech, people not looked at before (1,911) | 21 | 7 | 0 | 101 → 94 in the 29 clips with a lone letter |
| Together | 69 and 13 | 42 | 0 | |

With a beam of 4, as on Windows, Linux and the server, on those of the same clips that have a lone letter
with one guess:

| Recordings | False letters | Taken out | Said by name, taken out | Wrong words |
|---|---|---|---|---|
| Earnings-22 calls (53 clips) | 22 and 4 | 15 | 0 | 275 → 260 of 1,307 |
| AMI (43) | 20 and 11 | 12 | 0 | 174 → 166 of 752 |
| Mozilla (29) | 15 | 4 | 0 | 91 → 87 of 770 |
| Together | 57 and 15 | 31 | 0 | |

(*) One is typed as a letter in the reference: "a n nice", the start of "nice".

So 61 in 100 of the false letters go, or 51 in 100 with those in spelled names. With a beam of 4 it is
54 and 43 in 100 of the fewer ones that the wider search writes (72 against 82 in the same clips). On the
first halves of the calls and meetings, where the rule was chosen, only 19 of 50 go (22 more are in
spelled names), and none that was said. What stays there is mostly capitals, letters with a mark and
letters heard clearly that the typed text writes another way.

- **Said letters:** 1,296 sentences and joined takes read by ten macOS voices, with letters in them
  ("vitamin c", "plan b", "the x axis", "take the l"). The model writes 1,288 lone letters that belong
  there. 227 of them are small and without a mark, the only kind the pass may touch, and it takes out
  one: "the d drive", which sounds like a word begun twice.
- **Read English:** 0 of 647 FLEURS and 0 of 668 Simple Voice Questions clips change, and 0 of 400 of
  them with a beam of 4.
- **Other languages:** 0 of 1,200 FLEURS clips in 24 languages (447 lone letters in 301 of them) and 0
  of 775 in Russian change.
- **Words:** no word but the letter changes in any clip of any set. In 3 of the 49 clips from calls and
  meetings that lose a letter, a comma, full stop or question mark further on changes too.
- **Time:** 3.8 ms for a take of 10 s and 5.2 ms for one of 60 s with such letters, 0.01 and 0.04 ms without
  (median of 15 runs, Apple silicon, the same with and without Metal). The 10 s take needs about 140 ms
  in all with Metal.
- **Live words:** the 49 clips from calls and meetings that lose a letter, read again after every second
  as they grow. A letter can still show as the newest word and go at the next look, but letters come 51
  times and not 110, and go 26 times and not 30.

## Limits

- The first rule used 2.5 nats and had no condition for "the". It took the "h" out of a read "the h in
  pH", so FLEURS and the computer voices helped to choose the final rule. The Mozilla people and the
  Simple Voice Questions did not.
- Stray capitals ("W we") and letters with a comma of their own stay.
- With a beam of 4, clips where only the wider search writes a letter were not looked for.
