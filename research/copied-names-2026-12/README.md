# Names from the message you copied

Somebody copies a message and answers it by voice. Does Ramble hear the names in it better if it knows them from the clipboard? Counts only. No text of any person using Ramble is here: the recordings and the messages are public.

**Decision, 31 December 2026: it helps, and it is not in the app.** Two reviews found ways in which a name can reach a dictation it doesn't belong to. What has to be true first stands [at the end](#before-it-comes-back).

All counts are Voice 5.1 in our own engine with the app's own text steps, on Linux (`OreAdapter`, `TextPipeline`), today's app beside the same app with the names of the message.

## How a message is made for a recording

- **English:** [Earnings-21](https://huggingface.co/datasets/Revai/earnings21), 44 company calls. The recording is a piece of 5 to 14 seconds in which somebody says a name. The message is another place of the same call, up to 45 words by one speaker, that holds the same name.
- **Russian:** [RESON](https://huggingface.co/datasets/MTSAIR/mws-reson-asr-osd), telephone calls. The message is what another person says in another recording with the same name, as the set writes it.
- **Without a name:** the same sets, with any message, and with a made-up one that lists the 15 names of the set which sound most like the words that are said.

The picker (`NamesInText`) then takes from the message what it would take in life. In the first exam 397 of 977 messages gave it any: one or two in English, about four in Russian with the other cases of the name. The rest gave none, because the model knows "Craig" and "Билайн" already or the word is ordinary.

## The rule, written before any answer with names was read

Keep, only if in English and in Russian:

1. More names come right, the lower end of the 95% interval (2,000 draws by recording) above zero.
2. Wrong words of 100 are not higher.
3. Names nobody said: at most 3 for every 100 that come right anew, one is allowed in any case.
4. Sentences without a name, with a copied message: at most 1 of 100 comes out worse.

A name is right if it stands there letter for letter, with its capitals. For Russian the written and the spoken form of the set both count.

After a third of the first exam it was clear that most of its names are ones the model knows. So a second exam was added before any of its recordings was read: only recordings that the first did not hold, in which somebody says a name that the picker takes from the message.

## What came out

Every recording was read twice on the same machine, with an empty list and with the names of the message.

| | names right, today | with the names | gained (95%) | wrong words of 100 | names nobody said |
| --- | --- | --- | --- | --- | --- |
| First exam, English, 177 | 210 of 298 | 218 | 8 (3 to 14) | 9.29 to 9.10 | 0 |
| First exam, Russian, 450 | 489 of 786 | 511 | 22 (14 to 31) | 16.31 to 15.92 | 1 |
| Second exam, rare names, English, 95 | 121 of 181 | 138 | 17 (9 to 24) | 13.55 to 12.01 | 0 |
| Second exam, rare names, Russian, 242 | 430 of 667 | 482 | 52 (39 to 65) | 17.69 to 16.10 | 1 |

In the first exam no name was lost that had been right. In the second three were: one got a hyphen too many, one ran together with the word after it, and one surname took the spelling it had in the message, which was that of another person. What is gained are the rare ones: "Nextstar" became "Nexstar", "Софонбанк" became "Совкомбанк", "WildBase" became "Wildberries". The two that nobody said are "от Райффайзен" for "от Райффайзена" and that surname. More than half of the fall in the English second exam comes from one recording: today's app wrote a Greek line of subtitles there, with the list it wrote what was said. Without that recording it is 12.61 to 12.01.

**Ordinary words.** The first exam holds 12,937 of them in the readings where the recognizer had a list, 397 with a copied message and 329 with the sound-alikes. 11,986 stood right without the list and 11,984 with it. One of 100 sentences without a name came out worse in English (2 of 200, both at the edge of a cut-off recording: a surname at its beginning was dropped, a half word at its end came out differently) and none of 150 in Russian. No ordinary word turned into a name.

**The hardest case.** A review showed with invented scores that a copied "Waite" can win against a better "wait". So 400 recordings were read with a message that names people who sound exactly like words that are said in it: surnames with the pronunciation of an ordinary word (CMU dictionary) in English, with the same letters after reduced vowels and hardened endings in Russian. Of 780 such words that stood right without the list, **one** became the name: "plant" turned into "Plante". It happens, and it is rare: 1 of 455 in English, 0 of 325 in Russian.

By the rule the names would stay. The counts say nothing about when the list is made, and that is where the faults are.

## Before it comes back

Nothing of this is in the app. The code waits in [pull request 407](https://github.com/mikwiseman/openramble/pull/407). Four things have to be true first:

1. **A copied name never wins against an ordinary word that was heard better.** The recognizer has to know which names came from the clipboard, and keep its own word where the name scores worse.
2. **The list belongs to one dictation.** Today a queued dictation is read with the names of the one before, and a slow read can hand its names to the next.
3. **The clipboard is read only when macOS says "always allow".** The read never counts as a paste of Ramble's own either.
4. **Recognizing an old dictation again never uses today's clipboard.** It keeps the list of its own words from the first piece to the last.

Smaller ones: a value beside "key" or "API_KEY" can get on the list, and so can a row of a table. A text longer than 20,000 characters is cut before the look for "password". The other cases of a Russian name have to pass the same filter as the name. An entry of the dictionary that is meant for the text alone must stay off the list. A short French message counts as English.
