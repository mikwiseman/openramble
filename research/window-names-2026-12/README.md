# Names from the window in front

Does Ramble spell names right by itself when it knows the names that stand in the window it writes into? Counts only: no words of any person's own texts or
dictations are here, and no real window was read. The recordings are public ones (company calls, read sentences, Earnings-21, RESON), the windows are made up.
All counts are Voice 5.1 in our own engine with the app's own text steps, today's app beside the same app with the names of the window.

**How a window is made for a recording.** The names somebody says in it, right in spelling, and names nobody says, mixed until the window holds 100 (or 20, 300, 1,000).
The app's own picker (`WindowNames`) then takes from it what it would take in life: about 95 of 100 English names and about 42 of 100 Russian ones, because "Mark"
and "Надежда" are ordinary words too and stay off.

## The rule, written before the first exam was read

Keep, only if with 100 names in the window:

1. More names come right in English and in Russian, the lower end of the 95% interval above zero in both (2,000 draws, by clip).
2. Wrong words of 100 are not higher in any half.
3. Names nobody said: at most 3 for every 100 names that come right anew, in each language.
4. Sentences without a name: at most 1 of 100 comes out worse.
5. Made-up windows with ordinary words that are names too ("mark", "grace", "will"): not one gets a capital or another word.
6. Reading a window on GitHub's Intel Mac takes at most 0.3 seconds beside the recording, and nothing of a password field or a private window is read.

If 1 fails: remove. If 1 holds and another fails: unclear, and what fails is the next work.

## First exam, 23 December 2026

699 recordings with names and 200 without, kept aside while choosing, read once.

| 100 names in the window | names right, today | with the window | wrong words of 100, today | with the window |
| --- | --- | --- | --- | --- |
| English calls | 93 of 169 | 130 | 20.70 | 19.26 |
| English, read aloud | 286 of 362 | 307 | 6.03 | 5.37 |
| Russian calls | 202 of 353 | 236 | 32.65 | 31.36 |
| Russian, read aloud | 206 of 272 | 229 | 7.20 | 6.25 |

English +58 (95% interval 41 to 75), Russian +57 (42 to 74). None of the 200 sentences without a name changed. Names nobody said: 4 in English and 7 in Russian, where the rule
allows one or two. **Line 3 failed, so the first version was "unclear".**

By the length of the list (names right, and names nobody said):

| names in the window | English, of 531 | Russian, of 625 |
| --- | --- | --- |
| 0, today | 379 | 408 |
| 20 | 442, 1 | 471, 8 |
| 100 | 437, 4 | 465, 7 |
| 300 | 433, 4 | 460, 14 |
| 1,000 | 429, 14 | 457, 12 |

With 1,000 names two of the 200 sentences without a name got one. The app takes 100 at most.

## What failed, and the repairs

- **The right name in the wrong case.** All 7 Russian ones: the window shows "Росбанк", the person says "от Росбанка", and the list took the ending away. `RussianNameForms` puts the
  other cases on the recognizer's list. On the same 260 calls: 240 of 353 right and none nobody said, before 236 and 6.
- **Ramble's own mistakes.** An earlier dictation stands in the window with a name misheard, and the misspelling wins: 89 of 220 names right in place of 135 (English calls). `WindowNames`
  leaves out a word that has the same neighbours in Ramble's last texts. Of 253 own misspellings in 320 windows none stays, and no name that somebody else wrote is lost.
- **Names made of ordinary words** ("SessionStore") go to the text steps alone. On 52 sentences about code 37 of 46 names are right with them in the recognizer and without, and one ordinary word fewer is lost.

## Second exam, the same evening

599 new recordings that no test had seen: 300 Russian calls (397 names) and 299 pieces of the 44 Earnings-21 calls (475 names). With these three repairs, 100 names in the window, read once.

| | names right, today | with the window | wrong words of 100, today | with the window | names nobody said | allowed |
| --- | --- | --- | --- | --- | --- | --- |
| English calls | 308 of 475 | 380 | 7.39 | 6.44 | 5 for 72 newly right | 2 |
| Russian calls | 216 of 397 | 257 | 30.59 | 29.07 | 3 for 42 newly right | 1 |

English +72 (95% interval 56 to 89), Russian +41 (29 to 54). 115 recordings got better, 4 got worse. **Line 3 failed again: still "unclear".**

- **Two of the five English ones** ("seven quarters" became "Sven quarters", "course" became "CORS") are the text steps' and happen with a person's own dictionary too. Pull request 302
  keeps ordinary English words.
- **First names that everybody knows.** "Ильдар" stands in the window, the person says "Эльдар", which the model writes right by itself, and the list turns it into "Ильдар". Over all 1,761 recordings
  used until then such names brought 21 of 304 new right names and 8 of 14 wrong ones. How surely the sound preferred the name does not tell the wrong ones from the right ones. So these names stay off the list:
  the 1,000 most frequent ones of each year in the United States since 1880, and 7,700 in Russian letters.

## Third exam, 24 December 2026

1,063 new recordings: 600 Russian calls (838 names) and 463 pieces of the same 44 Earnings-21 calls, minutes 5.5 to 16.5 (680 names). The version with all four repairs, today's app with the text steps of
pull request 302 on both sides, 100 names in the window, read once. This was announced as the last try on line 3.

| | names right, today | with the window | wrong words of 100, today | with the window | names nobody said | allowed |
| --- | --- | --- | --- | --- | --- | --- |
| English calls | 529 of 680 | 574 | 7.56 | 7.18 | 1 for 45 newly right | 1 |
| Russian calls | 505 of 838 | 562 | 30.73 | 29.41 | 4 for 58 newly right | 1 |

English +45 (95% interval 33 to 58), 46 recordings better, none worse. Russian +57 (42 to 73), 62 better, 2 worse. With a list that is full (100 names on it, not only in the window) English is the same
and Russian 557 instead of 562.

**English passes lines 1 to 3. Russian fails line 3, so by the rule the idea stays "unclear".** The four Russian ones: "Pfizer" and "Postgres" where today's app writes nonsense or a wrong company as well, "Жданов" in a piece nobody
can understand, and "Сомовая" for "Сомова", which was right today.

The 200 sentences without a name were read again with this version: none changed, with 100 names in the window or 100 on the list.

## Made-up windows

15 windows (mail, chat, code, document, in both languages), each sentence read by two computer voices, 404 recordings, the final version. The picker takes 3 to 22 names from a window.

| rare names | names right, today | with the window | wrong words of 100, today | with the window |
| --- | --- | --- | --- | --- |
| English | 90 of 202 | 163 | 9.62 | 4.06 |
| Russian | 50 of 176 | 90 | 22.67 | 19.05 |

No name that nobody said, and "will", "mark" and "grace" as ordinary words stay small. Line 5 is met.

## What is not known yet

- Line 6: how long reading a window takes on a Mac, and whether private windows of the real browsers are told apart. `scripts/probe-window` measures both on GitHub's Macs.
- Real windows of real people. All windows here are made up or put together from names.

## The neighbours of the idea

- **Names from contacts: remove.** An address book of 300 people brings 107 of 202 and 62 of 176, less than the window alone, and nothing on top of it (159 and 87). Taken as it is, it puts 64 wrong
  capitals. It would also cost a question for permission.
- **An agent teaches a name: unclear.** Twenty messages with 12 misheard names, a skill of one page, the command line tool: all 12 taught, nothing false. Afterwards 19 of 28 names right in other voices, before 6.
  Next: some days inside the real plugin, counting what is added and what is added wrongly.
- **A thousand names.** See the table: still better than today, but with 12 to 14 names nobody said. Not needed: a window rarely has more than 100.
