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

## On a Mac

Made-up windows in real applications on GitHub's machines, 24 December 2026: macOS 15.8 and 26.7 on an M1, and macOS 26.7 on an Intel i7 of 2018 that is slow and shared. Milliseconds, without the first look.

| reading one window | macOS 15 | macOS 26 | macOS 26, Intel | names found |
| --- | --- | --- | --- | --- |
| a mail in Safari | 8 to 19 | 14 to 58 | 25 to 98 | 16 |
| a chat in Safari | 8 to 25 | 10 to 20 | 27 to 41 | 9 |
| a Russian mail in Safari | 9 to 18 | 16 to 38 | 30 to 74 | 8 |
| a page of 1,500 elements | 112 to 211 | 126 to 192 | ends at the limit | 41 to 56 |
| TextEdit, Terminal, Preview | 4 to 38 | 3 to 21 | no answer in time | 20, 8, 10 |

Repeat it with `probe/`, which opens the windows and reads them with the reader of the app.

The first look at an application takes longer, 25 to 270 ms. The limit was 300 ms, but it is looked at between two answers and one answer may take 100 ms, so the very long page took up to 344 ms on the Intel Mac and
the first look at Finder 403 ms on macOS 15. The limit is 200 ms now: the long page ends after 201 to 210 ms there, with the same 56 names. An application that is busy gives no names, and nothing waits for it.

**Private windows: Safari's were read, and are not any more.** The sign this work trusted, "IsSecure" in the identifier of the window, says false on private windows too. The word "Private" in the toolbar is no
sign either: it moves away when the sidebar is open. What holds is the title. A private window is called like its page and two words more ("…, Private Browsing", "…, частный доступ"), any other window exactly like its
page. 20 of 20 private windows stay closed: empty, with a page, with the sidebar, with two tabs and in full screen, on both systems, in English and Russian. Chrome and Edge were right from the start, in both languages.
Firefox is not read. While a password is typed nothing is read.

A window of Safari whose page has no title, or whose profile adds a name to it, is not read either. Unsure means no.

**Chrome, Edge and Electron keep their page to themselves.** They show the Accessibility interface their title and tabs, and the page only to someone who asks. So Ramble asks when a dictation starts, reads the page once
and takes the wish back, at the latest when the dictation ends. Where VoiceOver or another program has asked already, nothing is changed. A private window is never asked.

| the app's own reader | names at once | names with the page | after, macOS 15 | after, macOS 26, Intel |
| --- | --- | --- | --- | --- |
| a mail in Chrome | 1 | 16 | 2.4 s | 2.8 s |
| a page of 1,500 lines in Chrome, 24 of them visible | 1 | 54 | 2.5 s | 3.0 s |
| a mail in Edge | 2 | 17 | 2.3 s | Edge stood still |
| VS Code | 0 | its page is read | 2.3 s | not opened |

A dictation shorter than that goes with the names of the title. The page is hidden again within 2 to 3 seconds, and a dictation of one second leaves nothing behind. It costs Chrome 0.2 to 0.35 seconds of processor time for
each dictation, and no memory that could be told apart.

**Only what is on the screen counts.** Chrome puts the lines below the edge of the window on the edge, one point thin, so at first the names of the whole long page filled the list and pushed out those a person sees.
What is thinner than four points is left out now.

## With 0.69

0.69 hears a dictation three times when it is unsure, leaves out what was not meant, and writes more forms. So the 1,063 recordings of the third exam were read again on 24 December, today's app of 0.69 beside the same app with
the names of the window. They are used up, so this shows only whether the gain is still there. The rule was written before: more names right in both languages, no more wrong words, and not more names nobody said than before.

| 100 names in the window | names right, 0.69 | with the window | 95% interval of the gain | wrong words of 100 | names nobody said, before | now |
| --- | --- | --- | --- | --- | --- | --- |
| English, 463 | 532 of 680 | 575 | 31 to 55 | 7.27 to 6.92 | 1 | 2 |
| Russian, 600 | 515 of 838 | 569 | 39 to 70 | 29.66 to 28.19 | 4 | 3 |

The gain is still there: 97 names more, before 102, and 0.69 alone already writes 13 more. The last line of the rule holds in Russian and not in English. The new one is "Garden Denver", which became "Jurgen Denver": the first
hearing keeps "Garden", and one of the two later ones takes the name from the window. Each hearing is one more chance for a wrong name. Five in all, as before.

A stricter limit for lists of more than 64 entries was tried the same day (a listed name may lie 5.5 below what the engine hears without the list, not 7.5). On these recordings it takes away three of the five and costs two of
the 97: English 574 with 1 name nobody said, Russian 568 with 1, and that one is the right bank in another case ("Росбанк" for "Росбанка"). But the limit was chosen on recordings of this very set. On fresh Russian calls it took
away 7 of 17, not enough. So it is no part of this change yet.

## What is not known yet

- Real windows of real people. All windows here are made up or put together from names.
- Slack, Notion and other apps built with Electron with their real pages.
- A dictation begun while the one before is still written gets its names later, when its turn comes. The recognizer has heard its beginning without them, and only the text steps can use them there.

## The neighbours of the idea

- **Names from contacts: remove.** An address book of 300 people brings 107 of 202 and 62 of 176, less than the window alone, and nothing on top of it (159 and 87). Taken as it is, it puts 64 wrong
  capitals. It would also cost a question for permission.
- **An agent teaches a name: unclear.** Twenty messages with 12 misheard names, a skill of one page, the command line tool: all 12 taught, nothing false. Afterwards 19 of 28 names right in other voices, before 6.
  Next: some days inside the real plugin, counting what is added and what is added wrongly.
- **A thousand names.** See the table: still better than today, but with 12 to 14 names nobody said. Not needed: a window rarely has more than 100.
