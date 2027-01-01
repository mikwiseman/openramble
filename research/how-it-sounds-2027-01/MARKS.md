# Pass marks, written 1 January 2027, 22:40 Moscow, before any recording was fetched or counted here

Marks name what can be heard or seen, never a feeling. Each is measured against the same person's own usual.

| mark | counted as true when |
|---|---|
| raised voice | the person was told to speak loud or very loud and the calibrated level is at least 6 dB above their own normal (AVID); in acted sets with an even recording level, speech at least 6 dB above their own neutral |
| soft voice | told to speak soft, calibrated level at least 6 dB below their own normal, and not whispered |
| lively | acted joy, anger, surprise or fear, and most listeners did not call it neutral or sad |
| sharp | acted anger, and most listeners called it anger |
| whispered | the existing C code of 1 January; its numbers stand, only re-run |
| with a smile | camera: most people who saw the face without sound chose joy |
| laughing | only if a free set with laughing people on several microphones is found; otherwise not built |

## Passing
A mark passes only if, on people AND recordings that taught nothing:
1. right when given: at least 95 of 100;
2. false on ordinary sentences: at most 1 of 100, in English and in Russian apart, and on the owner's own dictations;
3. found: at least 40 of 100 true clips (softer is allowed here only, a silent engine is no harm);
4. 1 and 2 still hold with the level moved by 10 dB either way, a telephone band, room echo and compressed sound.
With fewer than 60 marks given, 95 of 100 can't be shown: the mark is "not proven", not passed.

Reported beside it, always: how many marks would be right in daily use if 1 dictation in 20 really sounded so.
1 false in 100 is then too many, so this number decides what we recommend, the four rules decide what passes.

## Keeping lessons and tests apart
- By person: first hex digit of sha256(set + person) 0 to 7 teaches and chooses, 8 to f decides. The deciding half is read once, by a frozen version.
- At least one whole set per language teaches nothing at all.
- Teaching: CC0, CC BY, MIT, BSD, Apache only. CREMA-D (ODbL) only tests here; the release session's helper learned lines on its practice half, those lines may not ship.
- "Usual" = median of the person's other ordinary clips, never the clip that is judged.

## Addition, 1 January 2027, 23:12 Moscow: sets found later, rules written before their numbers were read
- ProsodyEmoji (CC BY 4.0, 124 British people at home, own laptops, phones, headsets). Plain = the take without an emoji.
  "lively" is true when the person's own word for the emoji AND at least one listener's word are in this list:
  excited, excitement, happy, happiness, joy, joyful, angry, anger, mad, furious, rage, shocked, shock, surprised, surprise,
  hilarious, celebrating, celebratory, celebration, party, wow, amazed, thrilled, ecstatic, enthusiastic, scared, terrified, hysterical.
  "sharp" is true when both are in: angry, anger, mad, furious, rage, pissed, annoyed, irritated. All other emoji takes count for nothing.
  Split by person like every set: 0 to 7 teaches, 8 to f decides.
- AVID is the whole set of 5,971 clips, not the first 1,581; its level is the calibrated one from its table (L_eqAS).
- Extra rule: plain takes of the acted sets (AVID normal, Emozionalmente neutral, ProsodyEmoji plain) are ordinary sentences, too: at most 1 of 100 of all of them together.
- Whole sets that teach nothing: CREMA-D, EmoDB, RESD.

## Addition, 1 January 2027, 23:25 Moscow: with a smile, written before any number of a face was opened
- The measures are the helper's (`tone/together/face/face.swift`): per frame, in eye distances, the mouth's width and how far its corners stand above its middle (Apple Vision's lip points; nothing to ship).
- A clip's two numbers: the 75th percentile over its frames of width and of lift, minus the median of the same over the person's other ordinary clips.
- score = width / sd_w + lift / sd_l, both spreads taken from AMI close-ups (CC BY 4.0, people in ordinary meetings). Smile line = the score that 0.5 of 100 AMI clips reach. No label of a smile is used anywhere, so CREMA-D teaches nothing.
- "No smile" = score below the middle (50th percentile) of AMI, with a face seen in at least 80 of 100 frames. Between the two nothing is said.
- Decided on all of CREMA-D, read once. True smile: most people who saw the face without sound chose joy. Right when given at least 95, CREMA-D neutral at most 1 of 100, found at least 40.
- "No smile" is right where fewer than 1 in 5 of those people chose joy: at least 95 of 100.

## Addition, 1 January 2027, 23:45 Moscow: the bold idea, "the camera teaches the ear", and what kills it
- Recordings: CREMA-D, clean sound, 91 actors. Test only: every head is thrown away.
- Teacher: the frozen smile line of `smile-line.json` on the clip's own face. Judge: most people who saw the face without sound chose joy.
- Own head: for each actor, folds by sentence (12 sentences, 4 folds). Input: the recognizer's four inner layers (mean and spread), minus the actor's usual over neutral clips of the other folds, brought down to 40 directions found without labels on other actors. Ridge line. It hears only sound.
- Strangers' head: the same, taught on other actors only (5 folds by actor).
- The line of each head: the highest score that 1 of 100 non-smiling clips of its teaching part reach.
- It lives only if, on unseen sentences, the own head finds at least 40 of 100 smiles with at most 1 of 100 non-smiling clips marked (angry ones too), AND finds at least 5 more of 100 than the strangers' head.

## Addition, 1 January 2027, 23:55 Moscow: teacher of the "camera teaches the ear" test, before any number of it was seen
The frozen smile line never fires (0 of 7,441), so it can't teach. The teacher is now the viewers of the silent face themselves, a perfect camera. So this is the best case: if the idea dies here it is dead, if it lives it still needs a working smile. Line of each head: scores of teaching clips from heads that did not learn their sentence (`LINE='cross'`). The rest of the rule stands.
Frozen net for the raised voice: e48772d462b49e9b153286191a4b4418cfdbb845a37422e91a63f42d412fac46

## Addition, 2 January 2027, 01:10 Moscow: a smile heard in the voice, taught by free recordings only
Why: in the ear test a head taught on other actors found 47 of 100 smiles by sound (0.8 of 100 false), but CREMA-D may not teach.
- Teaches (teaching halves only): Emozionalmente (1 = acted happiness that most listeners called happiness; 0 = every other acted clip and neutral), ProsodyEmoji (1 = the person's AND a listener's word is happy, happiness, joy, joyful, excited, excitement, hilarious, celebrating, celebration, party or ecstatic; 0 = the take without an emoji and takes where none of the words is), AVID (0), Common Voice English and Russian (0).
- Input: the recognizer's four inner layers, mean and spread, minus the person's usual over their other ordinary clips, 80 directions found without labels; one straight line; microphones all five kinds where measured.
- Line: folds by person. The higher of two scores: what 0.2 of 100 crowd clips reach, and what 1 of 100 acted clips without joy reach.
- Read once: all of CREMA-D (1 = viewers of the silent face mostly chose joy), the deciding halves of Emozionalmente, ProsodyEmoji and Common Voice. Passes with right when given at least 95 of 100 on CREMA-D and on Emozionalmente, ordinary at most 1 of 100 everywhere, found at least 40 of 100 on CREMA-D. CREMA-D was seen in the ear test, so even a pass would only mean "worth new people".
