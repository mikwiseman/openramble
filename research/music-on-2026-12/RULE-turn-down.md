# Rule: idea 113, turn the computer's own sound down while the person dictates

Written 2026-12-24 08:09 UTC, before anything was read by the engine.

**Recordings.** Microsoft AEC Challenge, real/shard_0000.tar (CC BY 4.0, copy richiejp/aec-challenge-16k). 362 real devices with one recording
of the loudspeaker alone (it plays a voice, not music) and one of the person alone, about 11 s each. Turned down = the first one times a number, laid over the second one.

**Treatments:** 0, -10, -15, -20 dB, and nothing playing. Lock off and Lock on (voice sample = the person-only recording, the only one there is; the kindest case for the Lock, the same at every level).
Read as the desktop app reads: v51-q8, four guesses, `quiet::raised`.

**Reference:** the text that the same engine writes from the person-only recording with the Lock off. No person typed it. A device counts if this text has 5 words or more.
**Counts.** Wrong words = replaced + left out + added over the words of the reference. Extra = wrong words at a level minus wrong words with nothing playing (same Lock).
Loudspeaker's words = words of 4 letters and more that are in the text, are not lined up with the reference, and are in what the engine reads from the loudspeaker's own signal.

**Two sets.** Choosing: 40 of the 160 devices that last night's test had already read. Deciding: 120 devices that nobody has read, drawn by chance.
**Choosing the level** (choosing set only): the gentlest of -10, -15, -20 dB that leaves at most 10 points more of the extra wrong words than -20 dB does, Lock off and Lock on.
**Worth building** if, on the deciding set, that level removes at least half of the extra wrong words with the Lock off and at least half with the Lock on, and the 95 % interval (devices drawn again, pairs) of both stays above zero;
and if there is a problem at all: at 0 dB at least 1.0 extra wrong word of 100, Lock off and on.
The other levels are shown on the deciding set too, but do not change the choice.

**The device's own noise is in both recordings,** so at 0 dB it is counted twice. Control: the pauses of the loudspeaker recording (its played signal silent for 0.5 s) laid over the person at full level, without the loudspeaker.
It matters if this alone brings more than a tenth of the extra wrong words. Then the removed share is also counted with that part taken away, and that share has to hold as well.

**Can't be settled here:** music in real rooms (only a voice was played), how fast a real Mac turns down, people speaking louder over loud sound.

Added 08:16 UTC, after two devices were read to check the scripts, before any total: one reading takes 5 s on this shared machine, so the choosing set is its first 16 devices
and the deciding set its first 100, read at 0 dB, at the chosen level and with nothing playing; the other levels and more devices only if time is left. Lines are read device by device.
The noise control exists only for the devices whose loudspeaker recording has such a pause (23 of 160); it is read at the end.
The loudspeaker's own signal is read only for devices whose text holds a word of 4 letters or more that is not lined up with the reference; for the others the count is 0 by its definition.

08:33 UTC, the choosing set is read (16 devices, 367 words). Extra wrong words of 100, Lock off / Lock on: 0 dB 50.7 / 14.4; -10 dB 17.4 / 5.4; -15 dB 13.6 / 3.8; -20 dB 10.1 / 2.5.
Left of the extra: -20 dB 20 % / 17 %, -15 dB 27 % / 26 % (within 10 points of -20), -10 dB 34 % / 38 % (not). **Chosen: -15 dB.** The deciding set has not been touched. It starts now.

09:43 UTC, the deciding set is read (100 devices, 2,421 words, all English). -15 dB removes 73 % (62 to 82) of the extra wrong words with the Lock off and 79 % (64 to 91) with it on. **Passed.**
The noise counted twice matters: on the 13 deciding devices with a pause it alone brings 43 % and 32 % of the extra. With that part taken away -15 dB still removes 62 % and 90 % there (13 devices, so only a rough number),
and if the noise adds as many wrong words on all 100 devices, 66 % and 71 %; if it brings the same share there, 52 % and 68 %. The rule asks for half: it holds, with the Lock off only just in the worst way of counting.
Devices drawn again, the 13 say nothing firm: 62 % (below 0 to 89) and 90 % (below 0 to over 100).
