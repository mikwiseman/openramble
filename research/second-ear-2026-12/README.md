# The iPhone as a second ear

Night of 23 to 24 December 2026. The question: a person dictates into a Mac in a cafe and their iPhone lies on the table.
Does Ramble write fewer wrong words when it hears both, and by enough to ask people to put a phone there?

**Answer: remove.** Joining the phone's sound with the Mac's gives 16 to 23% fewer wrong words. The limit written down before the first
result was 25%, and it is missed on the real table and in the simulated cafes. The same cleaning step without any phone gives as much:
in none of the three tests is the difference between the two larger than chance. And the phone needs a person who puts it down, near
enough and not in a pocket.

Two things found on the way are worth more than the phone, and neither asks anything of the person:

1. **The three microphones that a MacBook already has.** Joined in the same way they take 22.1 wrong words of 100 to 8.4 on the real table, 24.9 to 19.9 in
   simulated cafes with a MacBook's spacing, and 16.6 to 13.5 with real people. Unclear until a real MacBook has been recorded.
2. **Cleaning with the owner's voice, on one microphone.** A small open network that knows ten seconds of the
   owner's voice cleans the sound, and Ramble keeps the result only if a check agrees. Strangers talking over the owner, Voice Lock on:
   English 13.2 to 6.9, Russian 23.6 to 17.6. In the cafe 12% fewer wrong words in English and 15% in Russian, quiet as good as unharmed.
   On fresh recordings of real people talking over each other 19.0 to 15.5.
   Unclear: the network's weights may not be shipped, and it is slow.

## What was compared

The rule is in [BAR.md](BAR.md), the method in [METHOD.md](METHOD.md), every count in [results](results), without any text or sound.

Voice 5.1 Q8 in Ramble's own engine (main at 8a060112), greedy. Every line below hears the same takes. "Fewer" is counted in wrong words
(replaced, left out, added). The range behind it is a paired 95% interval over people: if it does not cross zero, chance does not explain
the difference. The method was fixed on half of the speakers (METHOD.md); the numbers here are the other half, read once.

**Joined well** is: find how late the phone's sound is and how fast its clock runs, and undo both; let a small open network that knows
ten seconds of the owner's voice mark which moments and pitches are the owner's; from these marks and the differences between the two
microphones, add the sounds so that the room cancels (mask-based MVDR). **The check**: Ramble reads the joined sound and the Mac's own,
and keeps the joined text only if the owner's voice is at least as clear there and the text isn't empty.

The Mac's stand-in is one microphone of a small recorder, not a MacBook, and the phones are Android phones. Every take has late sound and
two clocks that run apart, by 5 to 123 millionths.

## Results: wrong words of 100, and how much that is against the Mac alone

### Cafe on the real table

140 takes, 17 people, 3,078 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 22.1 | 22.3 |
| Phone alone | 24.5 (+11%, -9 to +36) | 24.5 (+10%, -7 to +27) |
| Added simply | 23.5 (+6%, -4 to +21) | 25.8 (+15%, +3 to +29) |
| The better of the two, chosen by the app | 18.8 (-15%, -25 to -8) | 18.2 (-18%, -29 to -12) |
| The better of the two, chosen by somebody who knows the text | 17.3 (-21%, -32 to -15) | 16.9 (-24%, -34 to -18) |
| Joined well, no check | 20.2 (-8%, -25 to +8) | 20.2 (-9%, -25 to +1) |
| **Joined well, with the check** | 18.0 (-19%, -35 to -5) | 17.9 (-20%, -35 to -8) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 17.2 (-22%, -28 to -17) | 16.7 (-25%, -32 to -20) |
| Owner's-voice network on the Mac alone, no check | 17.2 (-22%, -28 to -16) | 16.8 (-25%, -32 to -19) |
| Ceiling: joined by somebody who knows the owner's sound | 7.4 (-67%, -73 to -59) |  |
| Three microphones of one device, with the check, **no phone** | 8.4 (-62%, -72 to -53) |  |
| Three microphones and the phone, with the check | 8.2 (-63%, -75 to -53) |  |
| Ceiling of three microphones of one device | 4.3 (-81%, -87 to -72) |  |
| Joined, phone far away | 18.9 (-15%, -27 to -6) | 18.9 (-15%, -26 to -6) |
| Phone alone, far away | 52.7 (+138%, +90 to +208) |  |

### Simulated cafes

120 takes, 61 people, 1,640 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 24.9 | 25.0 |
| Phone alone | 25.9 (+4%, -5 to +16) | 25.7 (+3%, -6 to +14) |
| Added simply | 16.6 (-33%, -41 to -27) | 18.2 (-27%, -37 to -19) |
| The better of the two, chosen by the app | 23.0 (-8%, -14 to -2) | 22.7 (-9%, -15 to -4) |
| The better of the two, chosen by somebody who knows the text | 21.2 (-15%, -19 to -10) | 20.7 (-17%, -22 to -13) |
| Joined well, no check | 19.2 (-23%, -33 to -14) | 19.7 (-21%, -34 to -10) |
| **Joined well, with the check** | 19.3 (-23%, -33 to -14) | 19.5 (-22%, -33 to -14) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 21.3 (-14%, -23 to -8) | 20.8 (-17%, -28 to -9) |
| Owner's-voice network on the Mac alone, no check | 21.3 (-14%, -24 to -7) | 21.2 (-15%, -29 to -5) |
| Ceiling: joined by somebody who knows the owner's sound | 12.6 (-49%, -56 to -44) |  |
| Three microphones of one device, with the check, **no phone** | 19.9 (-20%, -30 to -13) |  |
| Three microphones and the phone, with the check | 15.1 (-39%, -49 to -32) |  |
| Ceiling of three microphones of one device | 11.3 (-55%, -63 to -47) |  |
| Joined, phone at the far end | 22.7 (-9%, -15 to -3) | 22.4 (-10%, -16 to -5) |
| Joined, phone under a napkin | 21.1 (-15%, -25 to -8) | 22.0 (-12%, -20 to -6) |
| Joined, phone in a pocket | 24.7 (-1%, -5 to +3) | 24.2 (-3%, -7 to +1) |
| Joined, phone beside a neighbour | 24.0 (-4%, -9 to +1) | 23.2 (-7%, -13 to -2) |
| Joined, phone between the person and the Mac | 16.9 (-32%, -43 to -25) |  |
| Phone alone, held 25 cm from the mouth | 7.6 (-70%, -77 to -64) |  |
| Phone alone, beside a neighbour | 94.8 (+281%, +206 to +426) |  |

### Real people in real meetings

250 takes, 20 people, 3,346 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 16.6 | 17.2 |
| Phone alone | 15.7 (-5%, -20 to +13) | 18.7 (+9%, -7 to +29) |
| Added simply | 16.3 (-1%, -10 to +10) |  |
| The better of the two, chosen by the app | 14.1 (-15%, -21 to -9) | 15.7 (-9%, -15 to -1) |
| The better of the two, chosen by somebody who knows the text | 11.7 (-29%, -37 to -22) | 13.0 (-25%, -33 to -18) |
| Joined well, no check | 13.4 (-19%, -28 to -11) | 14.3 (-17%, -26 to -9) |
| **Joined well, with the check** | 13.8 (-17%, -25 to -8) | 14.4 (-16%, -24 to -10) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 14.1 (-15%, -21 to -9) | 14.5 (-16%, -23 to -10) |
| Owner's-voice network on the Mac alone, no check | 13.6 (-18%, -28 to -8) | 14.8 (-14%, -23 to -5) |
| Three microphones of one device, with the check, **no phone** | 13.5 (-19%, -27 to -11) |  |
| Three microphones and the phone, with the check | 12.8 (-23%, -34 to -13) |  |
| Joined, phone far away | 14.3 (-14%, -20 to -8) |  |
| Phone alone, far away | 18.4 (+11%, -4 to +28) |  |

### Readers who really talk over each other

132 takes, 14 people, 3,021 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 5.1 | 30.8 |
| Phone alone | 6.5 (+27%, +1 to +55) | 25.2 (-18%, -28 to -7) |
| Added simply | 6.0 (+18%, -4 to +55) |  |
| The better of the two, chosen by the app | 4.8 (-5%, -19 to +11) | 23.9 (-22%, -31 to -12) |
| The better of the two, chosen by somebody who knows the text | 4.2 (-18%, -32 to -10) | 20.1 (-35%, -43 to -25) |
| Joined well, no check | 5.9 (+16%, -18 to +48) | 11.9 (-62%, -80 to -39) |
| **Joined well, with the check** | 4.5 (-11%, -23 to +2) | 11.7 (-62%, -80 to -41) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 4.8 (-6%, -36 to +16) | 9.7 (-69%, -80 to -54) |
| Owner's-voice network on the Mac alone, no check | 6.1 (+20%, -26 to +78) | 8.8 (-71%, -84 to -50) |
| Three microphones of one device, with the check, **no phone** | 3.2 (-37%, -47 to -30) |  |
| Joined, phone far away | 5.2 (+3%, -28 to +22) |  |

### Quiet, real table

140 takes, 17 people, 3,078 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 2.11 | 1.92 |
| Phone alone | 1.82 (-0.29, -0.66 to +0.06) | 1.95 (+0.03, -0.27 to +0.36) |
| The better of the two, chosen by the app | 1.82 (-0.29, -0.64 to -0.05) | 1.85 (-0.06, -0.30 to +0.20) |
| The better of the two, chosen by somebody who knows the text | 1.69 (-0.42, -0.73 to -0.16) | 1.69 (-0.23, -0.38 to -0.07) |
| Joined well, no check | 1.98 (-0.13, -0.37 to +0.10) | 1.85 (-0.06, -0.28 to +0.17) |
| **Joined well, with the check** | 2.05 (-0.06, -0.20 to +0.06) | 1.88 (-0.03, -0.16 to +0.07) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 2.05 (-0.06, -0.17 to +0.00) | 2.01 (+0.10, -0.06 to +0.32) |
| Owner's-voice network on the Mac alone, no check | 2.01 (-0.10, -0.22 to +0.00) | 2.05 (+0.13, -0.11 to +0.42) |
| Three microphones of one device, with the check, **no phone** | 1.92 (-0.19, -0.54 to +0.09) |  |

### Quiet, simulated

120 takes, 61 people, 1,640 words

| | Voice Lock on | Voice Lock off |
|---|---|---|
| Mac alone | 5.24 | 5.49 |
| Phone alone | 5.61 (+0.37, -0.27 to +1.06) | 5.24 (-0.24, -1.36 to +0.62) |
| The better of the two, chosen by the app | 5.00 (-0.24, -0.73 to +0.13) | 4.76 (-0.73, -2.16 to +0.06) |
| The better of the two, chosen by somebody who knows the text | 4.57 (-0.67, -1.15 to -0.29) | 4.39 (-1.10, -2.56 to -0.25) |
| Joined well, no check | 6.65 (+1.40, +0.16 to +2.81) | 6.10 (+0.61, -0.44 to +1.48) |
| **Joined well, with the check** | 5.24 (+0.00, -0.34 to +0.30) | 5.49 (+0.00, -0.36 to +0.33) |
| Owner's-voice network on the Mac alone, with the check, **no phone** | 5.49 (+0.24, +0.00 to +0.47) | 5.79 (+0.30, +0.07 to +0.56) |
| Owner's-voice network on the Mac alone, no check | 5.55 (+0.30, +0.00 to +0.58) | 5.55 (+0.06, -0.64 to +0.51) |
| Three microphones of one device, with the check, **no phone** | 5.24 (+0.00, -0.28 to +0.42) |  |

### The owner's-voice network on one microphone, on the board's development clips

No phone, Voice Lock on. **Stricter check**: when Voice Lock itself hears nobody, nothing is typed. It was added after the first check
let a lone stranger through; the next table tries it on fresh recordings.

| | Today | Network, first check | Network, stricter check |
|---|---|---|---|
| Strangers over the owner, English, 160 takes | 13.2 | 4.4 (-66%, -75 to -57) | 6.9 (-47%, -59 to -36) |
| Strangers over the owner, Russian, 160 takes | 23.6 | 13.9 (-41%, -50 to -29) | 17.6 (-25%, -33 to -12) |
| Cafe, English, 160 takes | 12.3 | 10.9 (-12%, -22 to -1) | 10.9 (-12%, -22 to -1) |
| Cafe, Russian, 160 takes | 24.0 | 20.2 (-16%, -24 to -8) | 20.3 (-15%, -24 to -7) |
| Quiet, English, 80 takes | 2.46 | 2.46 | 2.46 |
| Quiet, Russian, 80 takes | 6.02 | 6.15 | 6.15 |
| Owner pauses while others talk, English, 40 takes | 7.6 | 6.2 (-19%, -39 to +3) | the same |
| Owner pauses while others talk, Russian, 40 takes | 13.6 | 14.3 (+5%, -14 to +32) | the same |
| One stranger, owner silent, English, 80 takes: words a minute | 17.3 | **25.8** | 15.4 |
| One stranger, owner silent, Russian, 80 takes: words a minute | 12.9 | 13.6 | 12.9 |
| A crowd, owner silent, English, 50 takes: words a minute | 4.9 | **8.5** | 4.9 |
| A crowd, owner silent, Russian, 50 takes: words a minute | 0.6 | 1.6 | 0.6 |

The rule for this row (METHOD.md) asked for 15% in the cafe in both languages and for at most one more word a minute with the owner
silent. English cafe misses it at 12%, and the first check misses the second part. The talk-over clips are dry recordings added together,
which is what such networks are taught on. Where readers really talk over each other in a room the gain is small and not proven
(5.1 to 4.8), and with real people in meetings it is 13 to 15%.

### The stricter check on fresh real meetings, read once

Rule first (METHOD.md): at least 15% fewer, and at most one more word a minute when only others talk. NOTSOFAR-1's evaluation meetings, 23 of
them, people this work hadn't heard, Voice Lock on.

| | Today | Network on one microphone | Three microphones of one device |
|---|---|---|---|
| Others talk over the owner half of the time, 195 takes, 11 people | 19.0 | 15.5 (-19%, -29 to -12) | 13.3 (-30%, -39 to -15) |
| Only others talk, 171 takes: words a minute | 118 | 115 | 115 |

Both hold. The 118 is Voice Lock's own open question, a stranger alone near the microphone, and neither method closes it.

A minus is fewer wrong words. In quiet the brackets show the difference in wrong words of 100, because a percentage of two words says little.

### Three microphones without anybody else's network

Added 24 December, 06:50 UTC. Until here the marks that say which moments are the owner's came from the outside network. Ramble's own Voice
Lock gives such marks too, one for every 80 ms, and they cost next to nothing. The shape of the marks was set once on 40 choosing takes; these are the deciding
ones. Voice Lock on, stricter check.

| | Today | Marks from the network | Marks from Voice Lock, no network |
|---|---|---|---|
| Simulated cafes, 120 takes | 24.9 | 19.9 (-20%, -30 to -13) | 19.9 (-20%, -34 to -12) |
| Real people in real meetings, 250 takes | 16.6 | 13.9 (-16%, -24 to -10) | 14.8 (-11%, -15 to -7) |
| Quiet, simulated, 120 takes | 5.24 | 5.24 | 5.24 |

So the three microphones need no foreign weights. Without the check the quiet gets worse (6.4), so the check stays.

### On a real MacBook

A MacBook Pro (M4 Pro, macOS 27.0.1) gives one channel normally and three separate microphones while Apple's voice processing is on: 0.8 to 1.8
samples apart at 48 kHz, 0.986 to 0.993 alike. Each is about 28 dB quieter than today's channel. Switching on took 572 ms. `macbook/` holds a test app that shows
sentences and records them both ways, the rule for it (`RULE.md`, written before anybody read a sentence) and the count.

**First reading, 24 December.** One person, one table, music with singing from one small loudspeaker. Twenty sentences, ten English and ten Russian, each
read once each way. As recorded the noise was too weak for the rule (5.8 wrong words of 100 with today's sound, voice about 17 dB over the room), so the session's own room was
added again, equally far under the voice in both ways, as `RULE.md` says. Twelve dB under is the level that counts, 822 words, Voice Lock on.

| Wrong words of 100 | 12 dB under | 9 | 6 | 3 | 0 |
|---|---|---|---|---|---|
| Today's sound | 10.0 | 14.0 | 17.3 | 24.3 | 39.7 |
| Today's sound, owner's-voice network, with the check | 9.1 (-9%, -24 to +13) | | | | |
| One of the three microphones alone | 3.9 (-61%, -84 to -11) | 4.5 | 6.0 | 10.8 | 17.3 |
| **Three microphones, marks from the network, with the check** | **3.4 (-66%, -89 to -12)** | | | | |
| Three microphones, marks from Voice Lock, with the check | 3.8 (-62%, -85 to -4) | 3.8 | 4.1 | 8.4 | 11.3 |

By the rule written before, that is a win. A second look the same morning took it back to **open**:

- **The order of the readings is as strong as the microphone.** Every sentence was read twice, in two rounds. In the second round the voice was 1.8 dB quieter and there were three times as many
  mistakes with every microphone. At 12 dB the whole win sits in the ten sentences in which today's sound came second (63 wrong words against 7 with one plain microphone);
  where it came first it is 19 against 25.
- **Part of it was an unequal room.** Today's sound has 1.5 to 4 dB less voice over room from 1 to 4 kHz and 7 to 12 dB less above. With the added room made equal at every pitch
  for every way (`macbook/why.py`):

| Wrong words of 100, equal room | as recorded | 6 dB under | 3 | 0 |
|---|---|---|---|---|
| Today's sound | 5.9 | 13.5 | 16.3 | 25.8 |
| Today's sound with an equalizer, in the colour of a plain microphone | +2% | -3% | 0% | 0% |
| One of the three microphones alone | -20% (-68 to +154) | -50% (-75 to 0) | -35% (-63 to +15) | -8% (-34 to +33) |
| Three microphones, marks from Voice Lock, with the check | -20% (-72 to +179) | -63% (-82 to -24) | -60% (-78 to -24) | -43% (-68 to -6) |
| ... only sentences in which today's sound was read first | 44 words against 12 | -18% (-60 to +125) | -20% (-51 to +52) | -3% (-42 to +62) |
| Three joined against one of them, the same take | 0% (-29 to +37) | -25% (-48 to -2) | -38% (-57 to -20) | -38% (-55 to -22) |

- **Firm is only the last row, and only in loud rooms**: joining three microphones beats one of them, because both come from the same moment. One plain microphone alone is not proven better than today's sound.
- An equalizer on today's sound changes nothing, so there is no cheap repair of that kind.
- macOS gives today's sound or the three microphones, never both at once: the built-in microphone offers one channel in all its formats (AVCapture too, stereo and ambisonics are
  not supported), and three only while voice processing is on. So the ways can't all be recorded in one reading. In version 2 of the app the two readings follow each other directly.
- Apple's own voice processing could not be counted with the added room: 11 wrong words against 10 as recorded.

**Second reading, 24 December: not sure.** The same person, twenty sentences (twelve English, eight Russian), real loud music and talk, both readings of a sentence directly after each other,
rule written before (`macbook/RULE.md`). Wrong words of 100, Voice Lock on, the change against today's sound with the range chance leaves:

| | Both languages | English | Russian |
|---|---|---|---|
| Today's sound | 15.9 (45 of 283) | 13.0 | 21.2 |
| One of the three microphones alone | 15.2, -4% (-46 to +47) | 8.2 | 28.3 |
| **Three joined, marks from Voice Lock, with the check** | **11.0, -31% (-68 to +17)** | 4.3 | 23.2 |
| Three joined, marks from the network | 10.6, -33% (-69 to +17) | 5.4 | 20.2 |
| Today's sound, cleaned by the network | 12.0, -24% (-45 to 0) | 10.9 | 14.1 |
| Apple's own voice processing, 9 sentences | 25.4, against 13.8 of the three joined | | |
| Three joined, the room made equal | 11.3 against 19.1, -41% (-73 to +3) | 4.8 against 16.2 | 23.5 against 24.5 |
| Three joined against one of them, the same take | -28% (-55 to -3) | -47% | -18% |

- The rule asks for 25% with the range below zero in both languages. That isn't met, so it is "not sure" and nothing goes into the app.
- It holds in both orders (-26 and -36%), and joining beats one plain microphone for the second time.
- An extra thought of after the count, so it decides nothing: every take heard eight times, each time up to 70 ms later. That takes out the luck of one hearing: today's sound 17.0, three joined 8.4
  (-50%, -78 to -15), Russian 20.6 to 17.8. The counted hearing was the worst of the eight for the three. Both readings together: 10.8 to 6.3 (-42%, -67 to -7).
- Russian: in three of the eight sentences the noise happened to be 2 to 8 dB stronger in the microphones' reading. In the first reading Russian gained most. So this is more likely chance than language.
- With its cleaning off Apple's path is the first raw microphone, sample for sample. It says nothing about today's sound.
- What would settle it: the very same sound for both ways. `macbook/played/make.py` makes it for two phones, one that speaks and one that plays a cafe, and `macbook/Played.swift`
  listens to it in 24 minutes without anybody reading. Rule: the last part of `macbook/RULE.md`. Not played in a real room yet.
- **If it ever goes into Ramble, the start is the hard part.** Changing to the three microphones took 0.6 to 1.15 seconds in the test app, 0.3 of it a fixed wait that isn't needed. An idea, not tried: begin
  at once with today's sound, start the three beside it, and go on with them as soon as they come, best in the silence before the first word. Open: today's sound is about 27 dB louder and has another
  colour, and nobody knows if it runs on without a hole while macOS changes. One minute with a microphone would tell.

## Against the rule written before the first result

| Keep needs | Found |
|---|---|
| 25% fewer in the cafe, real table and simulation | **No.** 19 to 20% on the real table, 22 to 23% simulated |
| Better with real people, range below zero | Yes, 16 to 17% fewer |
| At most 0.3 worse in quiet | Yes, 0.0 to 0.1 better |
| At most 0.5 worse with the phone in a bad place | Yes, thanks to the check. In a pocket the gain is gone, beside a neighbour nearly |
| 10% better than just choosing the better microphone | **No** on the real table (2 to 4%) and with real people (2 to 8%), yes simulated (14 to 16%) |

By these limits alone the phone lands between "keep" and "remove". Two things decide it. The rule says that a joining which doesn't beat
choosing isn't worth building. And the board's own rule removes what needs the person's attention, while the same gain comes without the phone.

## What was learned

- **A phone lying on the table isn't nearer to the mouth.** Beside the Mac it is 60 cm away, the Mac 62: the height of the head decides.
  Simulated, the phone alone hears no better than the Mac there. Held 25 cm from the mouth it does: 24.9 to 7.6 wrong words, with nothing joined.
  Whoever picks up the phone in the noise and dictates into it gets that today.
- **The simulation flatters simple adding** (24.9 to 16.6). On the real table it makes things worse (22.1 to 23.5) and with real people it
  does nothing (16.6 to 16.3). A joining judged only by simulated rooms would have been wrong.
- **There is much more to win than these methods win.** Somebody who knows the owner's sound apart from the room's gets 22.1 to 7.4 with the
  phone and to 4.3 with three microphones of one device.
- **The Mac lets an app have its three microphones, most likely.** Ramble meets them already: while a call has Apple's voice processing on,
  the built-in microphone becomes three channels, and Ramble records the first (0.33.1, `CaptureInput.swift`). A developer turns this on
  from an own program ([jefftk, 20 December 2026](https://www.jefftk.com/p/my-macbook-can-tell-where-my-head-is)). Apple doesn't document it.
  Not known: whether the three are raw, and whether the single channel that Ramble hears today is already their sum. If it is, the gain on
  a MacBook is smaller than here.

## The next tests

1. **Three microphones of a MacBook.** First one minute: `swiftc -O three-mics.swift && ./three-mics` says how many channels there are,
   and whether they are three microphones or one sound three times (done on 24 December: three microphones). Then ten minutes in a cafe: the same twenty sentences
   with today's microphone and with the three channels. Also to watch: voice processing takes longer to start than Ramble's own way (48 ms),
   and it lowers other sound.
2. **The owner's-voice network.** A network that may ship. The makers publish this one's weights on ModelScope (wenet/wesep_pretrained_models) as Apache 2.0, though their docs say that
   models follow the licence of their data, CC BY 4.0 for VoxCeleb; a second one of the same shape taught on real rooms (TaurenMountain/PS4, Apache 2.0) does as well. What is left is speed: it needs 4.6 seconds for
   ten seconds of speech on four cores of a cloud machine. A small one, taught on open voices, is a training job. The independent judge reads the sealed clips last.

If the phone ever comes back, the way without a tap is Apple's Continuity: a locked iPhone lying near the Mac is offered to it as a
microphone, and Apple asks for Wi-Fi and Bluetooth to be on, not for one shared network ([Apple](https://support.apple.com/102546)). Ramble's own sync can't do it, because it only runs while
the app is on the phone's screen, and its protocol leaves sound out on purpose.

## Recordings and their licences

| What | Licence | Used for |
|---|---|---|
| [LibriWASN](https://zenodo.org/records/10952434), rooms 200 and 800, sessions 0L and OV40 | CC BY 4.0 | the real table: five phones and three small recorders that heard eight loudspeakers at once; cafes added up from the room's own recordings, four voices, together as loud as the owner or 5 dB under |
| LibriSpeech | CC BY 4.0 | what LibriWASN plays, and ten seconds of each owner's voice |
| [NOTSOFAR-1](https://huggingface.co/datasets/microsoft/NOTSOFAR), sets 240825.1 | CC BY 4.0 | real people: 20 meetings, several devices on one table; and 23 of its evaluation meetings for the last table. Voice 5.1 heard far recordings of this set while it was trained, as background voices |
| The board's development clips (LibriSpeech, Common Voice, RuLS) | CC BY 4.0, CC0, public domain | the simulated cafes, English and Russian |
| [WeSep BSRNN with ECAPA](https://huggingface.co/yaleh/wesep-bsrnn-ecapa-onnx), 115 MB | code Apache 2.0, weights Apache 2.0 by the makers' field on ModelScope, see above | the network that knows the owner's voice. For tests only, it can't ship as it is |

No person's own dictations were used. Nothing was trained, nothing was paid.

## What this can't say

The Mac was never a MacBook, the phones were never iPhones, and on the real table loudspeakers spoke, not people. The cafes were added up from
recordings, so nobody raised their voice against the noise. The network and the second reading cost time that was not made small: about
1.3 seconds of one processor core for each second of speech, and every take is recognized twice.
