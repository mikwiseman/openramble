# The method, fixed before the deciding numbers were read

Written 23 December 2026, 21:56 UTC, after the choosing half (88 takes on the real table, 80 in simulated cafes)
and before a single word of the deciding half was written down.

**Joined well** means all of this, for each take:

1. Find how late the phone's sound is and how fast its clock runs, from the two sounds alone, and undo both.
2. A small open network (WeSep, BSRNN with ECAPA) gets ten seconds of the owner's voice and marks, in the Mac's sound,
   which moments and pitches belong to the owner.
3. Those marks and the differences between the two microphones say where the owner is and where the room is;
   the two sounds are added so that the room cancels (mask-based MVDR, 2048-sample windows).
4. Ramble reads the joined sound and the Mac's own sound. The joined text counts only if the owner's voice is at least as clear
   in the joined sound as in the Mac's own (Ramble's own voice print), and the text isn't empty. Otherwise the Mac's text stays.

**Better of the two** means: Ramble reads both sounds and keeps the text it is surer of.

Rows that are read but don't decide: added simply, the network on the Mac alone without a phone, three microphones inside one device
joined the same way, and the ceiling (joined by somebody who knows the owner's and the room's sound apart).

Changed between choosing and deciding: in the simulated cafes the Mac's three microphones stand one inch in a row, pointing at the
person, as a developer reports for a MacBook (12 cm across while choosing), and every microphone has its own hiss, 35 dB under the room.

## Added 23 December, 23:54 UTC, after the first deciding numbers, before the board's own clips were read

A row that was not meant to decide did as well as the phone: step 2 and the check of step 4 on the Mac's sound alone,
with no phone. It gets one more test, on clips it has not touched: the board's development clips (real room echoes; 160 cafe takes
in English and 160 in Russian, 80 + 80 in quiet, 80 + 80 with strangers talking over the owner).
Called a direction worth building when all hold: at least 15% fewer wrong words in the cafe in both languages, intervals below zero;
at most 0.3 worse in quiet; at most 0.5 worse with strangers talking over, Voice Lock on. Otherwise it is an observation about read
English only. The sealed clips stay closed either way.

## Added 24 December, 02:10 UTC

Read by then, with Voice Lock on: cafe English 12% fewer (under its 15%), cafe Russian 16%, quiet 0.0 and 0.1 worse, strangers talking
over the owner 65% fewer in English and 44% in Russian. The last is larger than expected, so it is checked harder before anybody trusts it:
the 160 talk-over takes not read before must show at least 15% fewer in both languages, intervals below zero; and in takes where the owner
is silent (one stranger, a crowd, a pause in the owner's own talk) it may type at most one word a minute more than Voice Lock does today.

## Added 24 December, 02:50 UTC: the stricter check on fresh recordings, rule before the number

**Stricter check**: when Voice Lock hears nobody in the Mac's own sound, nothing is typed. Written after the first check let a lone stranger
through, so it is read once on recordings this work hasn't touched: NOTSOFAR-1's evaluation meetings (CC BY 4.0), other people, real talk.
Voice Lock on. It holds when: takes of the owner with others really talking over them have at least 15% fewer wrong words, interval
below zero; and takes in which only somebody else talks give at most one word a minute more than Voice Lock does today.
Three microphones of one device are read on the same takes, with the same rule.
