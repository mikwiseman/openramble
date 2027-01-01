# Ramble hears how something was said

1 January 2027. **"Raised voice" works and is in the engine. The smile is not ready, and the smile decides. Nothing of this is in the app: a raised voice goes in together with a smile that works, or not at all.**

Every mark names what can be heard or seen, next to the person's own usual. None names a feeling. The pass marks were written and hashed before the counting: [MARKS.md](MARKS.md).

| Mark | Right when given | False on ordinary sentences | Found | Verdict |
|---|---|---|---|---|
| raised voice | 602 of 606 (99.3%) | English 0.22%, Russian 0.16% | 52 of 100 | **passes** |
| whispered | counted before, in the whisper note | | | passes |
| no smile (camera) | 1,922 of 1,967 (97.7%) | given to 6 of 1,266 smiles | | passes on actors only |
| with a smile (camera) | never given | 0 of 1,087 | 0 of 1,266 | **fails** |
| soft voice | | | 46 of 100 at best, 32 with echo | left out |
| lively, sharp | | no honest line for ordinary people | 1 to 3 of 100 | fails with these numbers |
| laughing | | | | not built: no free recordings of people who laugh while they talk |

## Raised voice

- 693 people who taught it nothing, 16,823 takes, read once. It holds on a phone line (found 39 of 100), with echo (40), with compressed sound (51) and at any loudness. Right when given stays above 99%.
- CREMA-D, 91 actors who taught it nothing: 1,043 of 1,043 right, 0 of 1,087 plain sentences marked, 47 of 100 found.
- The owner's 1,970 real dictations: 10 marked (0.51%), all counted as wrong. Nobody listened to them, so some may be right.
- If 1 dictation in 20 really is raised, 93 of 100 marks are right; with the owner's own false rate about 84.
- **It is not anger.** On German actors it marks 79 of 100 angry and 49 of 100 happy sentences. That is why the line says "raised voice" and nothing more.

## What an AI does with it

48 messages that can be meant either way ("Look what you did to my slides!"), 24 English and 24 Russian, answered by three models. Each message came once: 12 without a note, 12 "with a smile", 12 "no smile", 12 with "raised voice" alone. The reply that fits is being glad for a smile and saying sorry for none. The rule was written first.

| | Without a note | Fitting reply with "with a smile" or "no smile" |
|---|---|---|
| Opus | 8 ask, 4 sorry, 0 glad | 24 of 24 |
| Sonnet | 7 ask, 4 sorry, 1 glad | 23 of 24 |
| Haiku | 2 ask, 10 sorry, 0 glad | 13 of 24 |

All 8 plain questions with a note and all 8 without one were answered right by all three. **"Raised voice" alone changed almost nothing.** The note gets its worth from the face.

A second test, with another method, other messages and GPT models, says the same: words alone 20 of 40 right, "raised voice" 20 to 21, with the smile added 40 of 40. Its raised voice was right 98 of 100 times and found 59 of 100 on actors. Of the raised sentences without a smile only 82 of 100 were acted as angry, so **"no smile" must not be read as anger**.

## The engine

`engine/src/ore_tone.c` measures 23 numbers that don't depend on how loud the microphone is. `engine/src/ore_manner.c` compares them with the middle of the person's last 30 takes and asks a net of 32 cells. Plain C, no new dependency, nothing stored. A 5-second take costs 8.5 ms on a busy M4 Pro, 20 seconds 34 ms. If it listens while the person speaks, 0.1 ms is left after the key. An M1 was not at hand.

Taught by AVID, Emozionalmente, ProsodyEmoji (CC BY 4.0) and Common Voice (CC0). CREMA-D and EmoDB only tested.

## Why the smile failed

The line came from ordinary meetings alone, since no free set of smiles may teach. There people turn their heads, and the mouth seems to move 4 to 6 times more than in a studio. A line that is strict enough there never fires on an actor. Next: count only frames that look at the camera, and test on new people. Its mistakes in the second test were grimaces: disgust and crying look like smiles to lip points. CREMA-D has been read and can't decide again.

## What we take from the world

[WORLD.md](WORLD.md) is the map, [CHOICE.md](CHOICE.md) the decision: Apple's lip points are adapted, the voice marks are our own. The bold idea is "the camera teaches the ear".

## Do it again

`code/extract.py` measures, `code/last.py fit` teaches and freezes, `code/last.py read` decides once, `code/smile.py` does the face, `code/ai_make.py` and `code/ai_score.py` the question to the AI.
