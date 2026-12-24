# Numbers, addresses, code words and full stops (24 Dec 2026)

Voice 5.1 hears "twenty five", "anna underscore lee at gmail dot com" and "cube control" rightly and
writes them as words. The text steps now write them the way a person types them. No model was trained.
Rust (`core/ramble-text`) and Swift (`Packages/DictationCore`) hold the same rules, and
`core/conformance` keeps them the same.

| Step | Files | What it does |
| --- | --- | --- |
| False stops | `false_stops.rs`, `FalseStops.swift` | takes away a full stop that a thinking pause put before a small word, and a comma before it in Russian |
| Spelled letters | `spelled.rs`, `SpelledLetters.swift` | "p. d. f." is PDF, "the c. e. o. spoke" is "the CEO spoke" |
| Said marks | `spoken_marks.rs`, `SpokenMarks.swift` | "main dot py", "user underscore id", "dash dash dry run", "company.co. Uk" |
| English numbers | `en_numbers.rs`, `EnglishNumbers.swift` | whole numbers, money, percent, dates, times, versions, phones; up to nine stays a word |
| Russian numbers | `ru_numbers.rs`, `RussianNumbers.swift` | phone numbers with pauses, "17.04.26", "подъезд 3" |
| Addresses | `written.rs`, `WrittenForms.swift` | plus, dash and country endings in an email address, dashes in a link |
| Paragraphs | `paragraphs.rs`, `ParagraphBreaks.swift` | a pause of about 1.5 seconds starts a paragraph in prose, now on Windows and Linux too |
| Dictionary | `StarterDictionary.swift` | 37 spellings the model gets wrong: kubectl, OAuth, CI/CD, SQLite, webhook, … |

## Two blind tests

Sentences and a pattern for the right form were written before the rules were read, spoken by computer
voices (Kokoro in English, Piper in Russian) and recognized by Voice 5.1. A sentence counts as right
when its special part is written as a careful person would write it; ordinary sentences count as right
when the words that look like a number or a mark stay words.

| Test | | Sentences | Model alone | Before | After | Got worse |
| --- | --- | --- | --- | --- | --- | --- |
| First, 480 | English, special | 150 | 30 | 37 | 116 | 0 |
| | English, ordinary | 90 | 86 | 85 | 85 | 0 |
| | Russian, special | 150 | 66 | 93 | 94 | 0 |
| | Russian, ordinary | 90 | 74 | 71 | 71 | 0 |
| Second, 300 | English, special | 120 | 18 | 23 | 89 | 0 |
| | English, ordinary | 60 | 56 | 56 | 56 | 0 |
| | Russian, special | 80 | 35 | 66 | 66 | 0 |
| | Russian, ordinary | 40 | 33 | 32 | 32 | 0 |

Each test was read once with rules it had not seen. After that its mistakes were read and repaired, so
today's rules score higher on both (first 220 and 171 of 240, second 161 of 180 and 104 of 120); those
numbers are not blind.

What is left is heard wrongly, and no text step can repair it: email addresses and links said in
Russian (1 of 12 and 4 of 12 right), names inside addresses, "A P I" and "C I" said letter by letter,
"sudo", "Vite", "Redis".

## Ordinary text

- 2,043,615 English sentences of Tatoeba: 13,175 change. About 200 of them and every rare shape were
  read, and the faults found were repaired.
- 1,269 recordings of FLEURS, English and Russian, real voices: 22 change, all rightly.
- 817 stretches of free talk and company calls: 132 change, most of them numbers in digits. All were read, the values are right.
- Swift and Rust write the same on 54,000 lines, 35,000 of them random mixes of the words the rules know.
- The text steps take as long as before: 20,000 English lines in 1.6 to 2.2 seconds.

## Pauses

Open recordings with a pause put into the middle of a sentence, counted as a wrong full stop:

| Pause | English, 46 clips | Russian, 33 clips |
| --- | --- | --- |
| 0.8 s | 3, still 3 | 4, still 4 |
| 1.5 s | 4, still 4 | 6, now 5 |
| 3 s | 11, now 5 | 15, now 9 |

A stop before a small letter also stands before a spoken command or a correction: "Tuesday. scratch that.",
"Tuesday. no, Wednesday". The first version of the rule took those stops away and the commands were no
longer obeyed. The desktop app's own test found it; now the stop stays there, and the table is unchanged.

No real end of a sentence was joined in 470 clips. A take longer than 15 seconds that is cut at the
pause gets a wrong stop far more often (English 3 of 7, Russian 17 of 20) than one that is not cut
(1 of 36, 1 of 26). Making a long pause shorter before the model hears it helped where the pause was
put in by hand (English 7 to 2, Russian 10 to 4) and did nothing on 100 real clips.

## Long takes of real talk

The app cuts a take longer than 15 seconds at a pause and reads the pieces one by one. 114 takes of 35
to 75 seconds with such cuts, company calls in English and podcasts in Russian, 208 cuts:

| | English, 92 takes, 699 real ends | Russian, 22 takes, 250 real ends |
| --- | --- | --- |
| Wrong stops, before | 157 | 23 |
| with the text step that takes false stops back | 117 | 17 |
| that, and 4 seconds on each side of every cut read once more | 111 | 12 |
| that, and every piece read from 4 seconds before its cut | 99 | 13 |
| Real ends without a stop, in the same order | 146, 149, 158, 177 | 75, 78, 77, 75 |
| Wrong words, in the same order | 1689, 1679, 1683, 1638 of 12,671 | 220, 220, 226, 221 of 3,151 |

Reading again takes away some wrong stops and loses as many real ones. The words don't change beyond
chance (English from 5.4 fewer to 0.6 more of 100 wrong ones for the longer pieces). Not built like this.

Built instead on 24 December (`ThinkingPauses.swift`): only a full stop before a capital Russian word is
looked at, at a quiet stretch of 0.7 seconds or more, and the quiet is shortened to half a second before
it is heard again. Only the mark and the size of the next letter are taken from that, never a word. On
314 public Russian recordings with every short pause made two seconds long:

| Full stops | Before | Gone or softer after |
| --- | --- | --- |
| Wrong, at a cut | 50 | 36 |
| Wrong, inside a piece | 95 | 39 |
| Real ones | 123 | 17 became a comma, none was lost |

The rule was chosen on half of the recordings and held on the other half. The long pauses are made, not
spoken. In English the same step took real ends away and repaired next to nothing, so English stays as
it was.

The Mac and the iPhone run `ThinkingPauses.swift`; Windows, Linux and Android run its port in
`core/ramble-text/src/thinking_pauses.rs`. The recordings were measured with the Mac's code. The server
and the browser version cut and write without it.

## Not done

A Mac, a phone and a person's own voice: all of this ran on Linux.
