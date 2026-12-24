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
