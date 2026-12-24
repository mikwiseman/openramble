# The rule for the first test on a real MacBook

Written 24 December 2026, before anybody read a sentence into the app.

One person reads twenty sentences (ten English, ten Russian) in noise, each once with today's sound and once with the MacBook's three
microphones; which comes first changes. Voice Lock is on, with ten seconds of the same voice from the app's first page. Wrong words are counted as everywhere
in this folder.

- **Worth counting** only if today's sound gives at least 8 wrong words of 100. With fewer the noise was too weak and the test says nothing.
- **The row that decides**: three microphones joined with the network's marks, with the stricter check of `../METHOD.md`, as in all tables of `../README.md`.
- **The row that could ship**: the same, but the marks come from Ramble's own Voice Lock and no outside network is needed.
- **Three microphones win** when the deciding row has at least 25% fewer wrong words than today's sound and the interval over sentences lies below zero.
- **No better way must be simpler**: if Apple's own voice processing, or the network on today's sound alone, does as well, the three microphones lose to it.
- A win is one person at one table. It means: go on to a real cafe and to people other than the first one. It doesn't mean: ship.

## Added 24 December, 07:15 UTC, after the reading, before any wrong word was known

The reading stood about 17 dB over the room, because people raise their voice against noise. If today's sound has fewer than 8 wrong words of 100,
the same sentences are counted again with the session's own room made louder: `room-today.wav` and `room-three.wav`, five seconds of the room alone heard by the same
microphones in the same place, are looped and added (`--louder`), three different pieces for each sentence. The first of 6, 9, 12 and 15 dB at which today's sound has
at least 8 wrong words of 100 is the one that is read against the rule. It is a weaker proof than a really louder room: the voice doesn't change, and the microphones' own
hiss gets louder too, which hurts the three quiet channels more than today's sound.

## Corrected 24 December, 07:19 UTC, before any louder count had printed a number

The two room recordings caught different seconds of a song, and one of them a louder passage. Making both louder by the same number of dB would have given today's sound
about 2.4 dB more noise than the three microphones. So the room is now set against the voice, the same for both ways (`--under`): the added room lies 12, 9, 6, 3 and 0 dB
under the middle loudness of the voice in the twenty sentences of that way, between 200 and 4000 Hz. The first of these at which today's sound has at least 8 wrong
words of 100 is read against the rule. The noise was music with singing from one small loudspeaker, which is a kind case for joined microphones. A cafe comes from all sides.

# The rule for the second reading

Written 24 December 2026, 07:40 UTC, after the first result and before anybody read a sentence into version 2 of the app.

The same person reads twenty English and ten Russian sentences in loud noise, each once with today's sound and once with the three microphones. The noise is what stands
in the room; nothing is added on the computer unless this rule says so. In the three-microphone takes Apple's own path is heard at the same moment, with Apple's
cleaning in one half of the sentences and without it in the other half.

- **Worth counting** if today's sound gives at least 8 wrong words of 100. If not, `--under` as in the first reading, now with both silences of the session (`--times 4`).
- **The row that decides** is now the one that could ship: joined with Voice Lock's marks, no outside network, with the check.
- **It wins over today's sound** with at least 25% fewer wrong words, an interval over sentences below zero, and no more wrong words in either language alone.
- **The same noise for both.** The two ways hear different moments, and today's sound has less voice over room in the treble. `why.py` prints it octave by octave. If the two ways
  differ by more than 2 dB in any octave from 500 Hz up, `why.py --even --times 4` gives the better one more room there until both are alike, and both counts are told. The win must hold in both.
- **The simplest way that does it wins.** One of the three microphones alone is held against today's sound by the same rule. The three joined beat it only if they
  have fewer wrong words with the interval below zero. If not, one plain microphone goes on, and joining waits for louder rooms.
- **Apple's own cleaning** is held against the winner in the sentences that have both (about fifteen). If it has as many wrong words or fewer, the winner has not won: Apple's is simpler still.
  If the winner has fewer but the interval touches zero, that stays open and is said.
- **Why today's sound loses** is only explained, not decided, by Apple's path without cleaning: if it hears as badly as today's sound in the same moments in which
  one plain microphone hears well, the loss is in what macOS does to the sound.
- The network's rows (`--net`) are printed for comparison and decide nothing. The camera has its own rule, in its own test.
- A win means: build it into Ramble beside today's sound, as something one can switch on, and try it in a real cafe and with other people. It doesn't mean: switch it on for everybody.

## Added 24 December, before the second reading: the order of the two readings

The first session was read in two rounds, and in the second round the voice was 1.8 dB quieter and the mistakes three times as many, with every microphone. At the level that
counted, the whole win sat in the ten sentences in which today's sound came second (63 wrong words against 7 with one plain microphone; 19 against 25 where it came first).
The order was balanced, so the average is fair, but ten sentences each side are few. So in version 2 the two readings of a sentence follow each other directly, which way comes first
changes within each language, and:

- **A win must stand in both groups**: fewer wrong words than today's sound where today's sound was read first, and where it was read second. A win in only one of them is called open, whatever the average says.

## Added 24 December, 08:21 UTC, before the second reading: a shorter session

Thirteen minutes were too long for the reader. The second session has twenty sentences, twelve English and eight Russian, each read twice directly after each other, and one silence of
twelve seconds each way. Apple's cleaning is on in ten of them and off in ten. Nothing else in the rule changes. With twenty sentences only a large gain can be proven: if the three
have at least 25% fewer wrong words, but the interval touches zero or one order says otherwise, the answer is "not sure", not "no". Fewer than 10% fewer is a no.

## Added 24 December, 08:32 UTC, while the second session was being read, before any count

The reader wasn't sure for a moment if the noise should be on. A sentence counts only if the noise was on in both readings: the room in the 0.8 seconds before the first word may lie
at most 10 dB under the room heard alone in the same way. Pairs that don't reach this are left out whole, and the count names them.

# The rule for the reading without a reader

Written 24 December 2026, 09:33 UTC, after "not sure" and before any of it was played in a real room.

A person reads a sentence differently each time, and the noise is never the same twice. So two phones play instead (`played/make.py`): one in front of the Mac speaks, one
or two others across the room play a cafe that repeats itself every ten seconds. Every sentence comes twice, so both ways hear the very same sound. Six English and six Russian
speakers with four sentences each, all written without a mistake by Voice 5.1 in quiet. Each person's voice sample is played in quiet and heard with today's sound.

- **Counted** with `count.py --hearings 4`, Voice Lock on. Chance is told by drawing people again, not sentences.
- **Worth counting** if at least 8 people and 32 sentences are left and today's sound gives at least 8 wrong words of 100.
- **Left out** (added 24 December, before anything was played): everybody who comes after a phone or the Mac paused, because nobody knows whose words those are.
- **The row that decides** is the one that could ship: three joined with Voice Lock's marks, with the check.
- **Works**: at least 25% fewer wrong words than today's sound, the interval below zero, no more wrong words in either language alone, and fewer than one of the three
  microphones alone with the interval below zero. Together with the second reading, which leans the same way, that is enough to build it into Ramble as something one can switch on.
- **Doesn't work**: less than 10% fewer. Everything between is **not sure**.
- What it can't say: how it is with a real mouth (the first two readings stand for that), in a cafe where noise comes from all sides (one or two phones are a kind case for joined
  microphones), or on another MacBook.

Tried before on a pretend room in the computer (one phone at 50 cm, noise from one place, all three microphones alike, today's sound the same as one of them): 17.1 to 3.9 wrong
words of 100, 48 of 48 sentences found and cut rightly. That shows that the scripts work, and says nothing about the MacBook.
