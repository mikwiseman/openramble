# The iPhone as a second ear: the rule, written before the first result

23 December 2026, 23:58 Moscow. Free, cloud processor, no training, nothing released.

## The question
A person dictates into a Mac in a cafe. Their iPhone lies on the table. Does joining the two microphones make Ramble write fewer wrong words, and by enough to ask people to put a phone on the table?

## Five ways of listening, same words, same model (Voice 5.1 Q8, our engine at 8a060112, greedy)
1. Mac alone. This is the yardstick.
2. Phone alone.
3. The better of the two, chosen by a rule that could ship. A second line shows the perfect choice, made by somebody who knows the right text.
4. Joined simply: line the two recordings up once and add them.
5. Joined well: correct the clock, then combine so that the owner stays and the room goes.
A ceiling is shown beside them: the same joining with the owner's clean sound known. Nothing that could ship can beat it by much.

## Recordings
- **Real phones on a real table.** LibriWASN (CC BY 4.0): five Android phones and other recorders on one table, each with its own clock, two rooms, eight loudspeakers around the table. Cafe made from the room's own recordings: four other places at the table talk at the same time, together 5 dB or 0 dB under the owner. Also its own overlapped sessions, untouched.
- **Simulated cafes** for what the real table lacks: the mouth half a metre from the Mac, talkers at other tables, hum from everywhere, English and Russian.
- **Real people.** NOTSOFAR-1 development meetings (CC BY 4.0), several devices on one table.
The sealed clips of our own board are not touched. LibriWASN plays the same LibriSpeech sentences as one sealed row, but in other recordings, and no model is chosen here.
Half of the speakers are for choosing the method, the other half decide, read once.

## Keep: all of these, with Voice Lock on and with it off
1. In the cafe, on the real table and in the simulation, the joined sound has at least **25% fewer wrong words** than the Mac alone, and the paired 95% interval stays below zero. This is what the English cafe training had to reach (12.65 to 9.6).
2. With real people it is also better, interval below zero.
3. In a quiet room it is at most 0.3 wrong words of 100 worse.
4. With the phone in a bad place (far end of the table, face down under a napkin, in a pocket or bag, beside a neighbour) it is at most 0.5 worse than the Mac alone.
5. Clocks that drift and sound that arrives late are in every number above.
6. Joining must beat just choosing the better microphone by at least 10%. If not, the join isn't worth building.

## Remove: any of these
- The gain in the cafe is under 15%, on the real table or in the simulation.
- Even the ceiling misses 25%.
- The badly placed phone does harm that a simple check cannot stop.

## Unclear
Everything between. Then the next test is named.

Limits are not moved afterwards.
