# Daily teaching

Turns new dictations into lessons for our model. Once a day, on the Mac of the person who dictates; Python's standard library only.

    teach status           minutes waiting, taught and test-only, who still needs what, money spent
    teach run              collect, check, ask the teacher, write lessons
    teach run --dry-run    everything except the rented machine
    teach judge            independent texts for the test-only takes, made on this Mac
    teach import FOLDER    texts the teachers already wrote for these takes elsewhere become lessons (--dry-run only counts)
    teach use CANDIDATE    puts a candidate that passed every rule beside Ramble's own model; Settings in Ramble then has a switch for it
    teach setup            folders, the program's own copy, the daily run (it stays off if it was switched off)
    teach on | teach off   the daily run at 04:30

**The daily run** is a job of this user in `~/Library/LaunchAgents`, so it survives a restart. `teach off` takes it out whole, `teach status` says how
macOS sees it now. If the Mac sleeps at 04:30, the run starts when it wakes; if it is switched off, that night is left out. A home for trials has no daily run.

**What it does.** Reads Ramble's History (never writes there) and one folder per person, `~/Ramble teaching/<Name>` (not in Documents: macOS
hides that from a daily job). Single recordings work there, and so does the whole History folder of another Mac, whose list gives the dates and
languages. Recordings of meetings are left out. Puts whole sessions on the teaching or the test-only list. Checks each take for other voices. When half an hour of new teaching sound is ready, rents
one card, sends pieces of 2 to 20 seconds under codes, gets a spoken and a clean text from a stronger model, deletes everything there,
stops the machine, drops texts it does not believe, and writes `lessons/<date>.jsonl`. On the same machine, before it goes off, the lessons of each
person become a small training, whose result waits on the Mac as a candidate (see "From lessons to one person's model").

**What never leaves the Mac.** `rules.may_leave` decides, and only a clear "solo" passes: another voice, perhaps another voice, too short,
check failed or not run all stay. So does everyone without both dates in `people.json` (signed agreement, filed notice about sending
voices abroad), and every test-only take.

**Rambling together.** A recording with several people (the folder `Together`, or a take of History with a second voice) is cut into parts,
and every part is held against every voice we know. A part counts only if it is clearly one of them and clearly none of the others; it
becomes a take of that person. Overlapping and unclear parts stay on the Mac. If a voice in the recording is none of the people we know, or
one of the people heard lacks a paper, the whole recording stays. The check knows a person after three recordings of that person alone in
the folder with the name, a minute in all. It is asked again when a new voice becomes known.

**Texts from elsewhere.** `teach import` wants `takes.jsonl` (id, half, duration), `learn-cut.jsonl` (id, offset, duration), `key.tsv` (id,
file) and `label/<family>-learn.jsonl` (id, text) of the teacher of each language, the family being `nemotron`, `gigaam` or `cohere`. They pass
the same doors and the same checks as a normal run, and their takes count as taught. A test-only take or a piece that does not fit its take
stops the whole import, and nothing is taken in. Until then the takes can wait: `"elsewhere": "<key.tsv>"` names a list whose takes no run
sends. `status` counts them on a line of their own. A list that is named and cannot be read stops everything.

**Teachers.** One large teacher on the server writes both languages (`server.teacher`, `server.weights`, `server.env`). Two small ones can take
its place, and this line is the switch:

    "teachers": {"ru": {"name": "GigaAM-v4"}, "en": {"name": "cohere-transcribe-2.0"}}

They need their places once, a star standing for the version. Card, limits, timer and deletion stay the same:

    "server": {..., "small": {"env": "<python environment>", "weights": {"GigaAM-v4": "<folder>/*", "cohere-transcribe-2.0": "<folder>/*"}}}

`server/small.py` starts both in one run and serves nobody. Cohere writes the text as spoken and the clean one. GigaAM writes one text, so its
lessons have no clean one. Neither knows a word list, so that stays on the Mac. A language can also have a teacher on this Mac:

    "teachers": {"ru": {"name": "GigaAM-v4", "place": "mac", "run": ["<python>", "<app>/judges/gigaam.py", "<model folder>"]}}

A take goes by the text Ramble wrote for it: Latin letters alone are English; Russian letters or both alphabets are Russian, because GigaAM
also writes English and Cohere no Russian. A take without a text (a recording from a folder) goes to the Russian teacher, and again to the
English one if it comes back in Latin letters alone.

**Judges** write independent texts for the test-only takes, always on this Mac, so no such take leaves it and a score is possible:

    "judges": {"ru": {"name": "...", "run": [...]}, "en": {"name": "...", "run": ["<python>", "<app>/judges/whisper.py", "en", "<model folder>"]}}

`run` is any program that takes a list of WAV files (at most 20 seconds each) as its last argument and prints a line
`{"n" or "file", "text"}` for each. Models on this Mac run without a network. A judge is never the teacher of its language. A language can name several in a list, and
the first that is not the teacher is taken, so a new teacher needs no other change.
`judges/gigaam.py` runs GigaAM v4 (10 minutes of speech in 13 seconds with 2 GB of memory on an M4 Pro). On 10 public
minutes it had 5.9 wrong words of 100. `judges/whisper.py` runs a Whisper model for either language; it was written for TheStageAI/thewhisper-large-v3-turbo
(CC BY 4.0, 39 languages, 3.2 GB as published), which has not been downloaded yet, so it has never run. Apple's recognizer was the English judge until 23 December 2026.
It neither teaches nor judges any more, and texts of it that are still in `judged/` are passed over: Apple's developer licence, section 3.2, speaks against using them.

**Rules**, each a small function in `rules.py` with its tests:

- A pause of 20 minutes ends a session. One session in five is test-only for good, chosen by its start time, never by what was said.
- A text is dropped when it is empty, over 6 words a second, repeats itself or uses letters other than Russian and English.
- Every lesson carries the code of its sitting (takes with less than 20 minutes between them), so a training can hold whole sittings back.
- A training gets one person's newest hour of lessons (`hand_over`: `learn.jsonl` and `wav/`), with codes for the person, the take and the
  sitting. Under 15 minutes it gets nothing. Whether each take may leave is asked again at that door, and no sitting that holds a test-only take teaches.
- The word list may only respell names. The clean text may only leave words out; otherwise the lesson has the spoken text alone.
- A take deleted in Ramble takes its lesson with it. A History that cannot be read stops the run and deletes nothing.
- With less than 5 GB free on the Mac's disk nothing starts, neither a run nor a check, and one line says so.
- At most $2 a run, $30 a month, one run a day. The provider's price is asked before each run; no price, no run.
- A model is never scored against its own teacher alone: without an independent text there is no number. `status` shows how Ramble's own text
  of the day compares with the judge's.

**The machine** (`machine.py`, `server/`). Spot first, then at once regular if there is no room, but only where the worst case stays under the
limit of a run. The provider can have neither; then nothing is sent and the takes wait for the next night. The machine's own timer switches it
off 45 minutes after every start (`"minutes"` in `config.json`; a shorter time makes a dearer card fit the limit). Sound and texts are only in
its memory, caches only on its own disk. The provider cannot attach a shared disk for reading only, so `run.sh` mounts it that way and stops if
any place on it could be written to. The model's server listens to that machine alone.

Measured on 23 December 2026 with 36 public minutes (71 takes, 179 pieces) on one L40S at $0.75 an hour, texts against what people wrote:

| teacher | machine on | cost | English, wrong of 100 | Russian, wrong of 100 |
|---|---|---|---|---|
| Nemotron 3.5 Transcribe | 10.3 min, 7 of them starting | $0.13 | 5.2 | 6.8 |
| Cohere Transcribe 2.0 and GigaAM v4 | 4.5 min | $0.06 | 5.8 | 5.6 |

42 English takes (1,799 words) and 27 Russian ones (2,057 words): enough to see that nothing is wired wrongly, not enough to rank teachers.
GigaAM writes no clean text, so its lessons hold the spoken text alone.

## From lessons to one person's model

**What is trained** is very small: for each of the 32 blocks of the encoder a scale and a shift for the 1,024 values that enter it, 65,536
numbers in all. The big model does not change.

**The night.** The teacher's texts come back, the Mac makes and saves the lessons, and only then the training starts (`trainings` in `teach.py`, `train` in
`machine.py`, `server/train.sh`, `server/learn.py`): three trainings with different seeds, rate 0.001, 3 passes, and the texts their average
writes for 820 public clips. Lessons and numbers lie in the machine's memory and are deleted with the rest. If a training breaks or no time is
left for it, the lessons stay and the machine goes off as always. The limits of a run and a month hold for both together. The training code lies on the shared disk,
and beside its folder `full-e/` with the program that knows Voice Lock (`small.py`) and the public clips (`draws/lessons`):

    "server": {..., "training": {"env": "<python environment>", "scripts": "<folder with voice_addon.py>", "settings": "<its env.sh>"}}

Without this line the night writes lessons only. A candidate is `candidates/<date>-<person>/`: `s1.f16 s2.f16 s3.f16`, `known.jsonl` and
`candidate.json` (person, teachers, minutes, lessons).

**Public clips hold the model in place** (`learn.py`). Teaching one person alone breaks Voice Lock: the first two add-ons made the model write 34 to 61 words
a minute of strangers' speech with the lock on, where Voice 5.1 writes 14 to 16. So beside every batch of lessons goes a batch of public clips from the
training sound (cafe, music, distant rooms, an owner and strangers with the lock on, other languages), as many minutes as there are lessons, and there the
encoder's output is held to what Voice 5.1 gives: the squared distance as a share of its size, times 3 (`HOLD`). No text is needed. In the clips where only strangers
speak with the lock on, any word costs as well, with the loss of the Voice Lock training (`QUIET` 1, see "A gentler cost"; it was 10 in the first night). The numbers sit where the folded file has them, before
the layers of the lock, so what is learned with the lock on is what the app does.

How the 3 and the 10 were chosen, 23 December 2026, on the machine: one person's lessons, 18.5 minutes taught and 23.2 held back by sitting (3,502 words; the judge is a model
that taught none of it), and 657 clips of the half that chooses. Three trainings each, their average at strength 1:

| | own takes held back, English | Russian | strangers, words in 171 clips | cafe, en and ru | cafe with the lock, en and ru |
|---|---|---|---|---|---|
| Voice 5.1 | 9.5 | 8.5 | 170 | 14.2, 19.8 | 13.8, 26.3 |
| nothing held | 6.7 | 7.6 | 444 | 14.3, 20.2 | 14.0, 25.6 |
| times 1 | 7.5 | 8.0 | 207 | 14.2, 19.8 | 14.0, 24.2 |
| times 3 | 7.5 | 8.7 | 181 | 14.0, 20.0 | 14.0, 24.2 |
| times 3, strangers' words times 1 | 7.7 | 8.6 | 181 | 14.2, 20.1 | 13.7, 24.1 |
| **times 3, strangers' words times 10** | 7.4 | 8.6 | 166 | 13.9, 19.7 | 13.9, 25.4 |
| times 3, every public clip a different one | 7.7 | 8.3 | 204 | 14.2, 20.0 | 13.6, 24.5 |
| times 10, every public clip a different one | 7.7 | 9.0 | 181 | 14.5, 19.9 | 13.8, 25.3 |

With one training, times 30 gave 8.2 and 9.6 and 194 words, times 300 gave 9.6 and 8.8 and 170: the model no longer learns. The plan was to choose on clips drawn for the
other training; single clips that ran away decided everything there, so the choice moved to our own half that chooses. One Russian piece of ten words ran away
in the training code with five of these eight; it is left out of the table, and the app's engine wrote it correctly. Holding costs a part of the gain: English
keeps three quarters of it, and on these Russian pieces nothing is left.

What came of it, 23 December 2026. All 41.7 minutes of the same person's lessons (texts by Cohere and GigaAM), three trainings each, their average, read by the
app's own engine. "First" and "last" are the half that chooses and the half with the last word; for the first row both halves were read before this rule existed.
Limits and versions were written down before each reading; two versions with the holding were read, and the last half only for the second one.

| changes against Voice 5.1 | public talk | cafe, first and last | cafe with the lock, first and last | strangers with the lock, words a minute (5.1: 14.4 and 15.8) |
|---|---|---|---|---|
| nothing held, full strength | -0.10 | +0.33, **+0.58** | **+0.45**, **+1.11** | **51.4**, **33.9** |
| nothing held, three quarters | -0.24 | +0.04 | +0.12 | **38.4** |
| nothing held, half | -0.30 | -0.06 | -0.08 | **30.4** |
| held, full strength | -0.22 | +0.02 | -0.20 | **15.9** |
| held, and strangers' words cost, full strength | -0.20 | -0.06, -0.08 | +0.16, **+0.40** | 11.7, 8.0 |

Bold is over the limit. The last row was read once on 268 test-only takes of that person that taught nothing: **16.1% fewer wrong words** [11.2, 21.3], 17.1 to 14.3 of 100
(English against Apple's text, Russian against Whisper's); on the 122 English takes that also have Whisper's text 23.9% [19.5, 30.2]. English -2.96 and Russian
-1.64 wrong words of 100. The verdict by the rules is "good enough with Voice Lock off": 0.40 where 0.30 is allowed, on 154 clips, with an interval of -0.18 to
+1.11. Both halves together give +0.27 [-0.34, +1.02], so this test is too small to say more.

**The larger test** (`lock_cafe.py`), written down before anything was read with it: 1,600 new clips, 800 English and 800 Russian, mixed by the code of the small
set, with new people and new sentences. It decides the rule "cafe with Voice Lock" for the version in the last row, once, with the same limit: at most 0.3 more
wrong words of 100 than Voice 5.1, whatever comes out. 400 more clips, where another person speaks and the owner is silent, are counted and told beside it; they
decide nothing.

Read once, 05:53 of the same day, engine 583c83df: **+0.10** [-0.08, +0.30], 12.24 to 12.34 of 100 (22,778 words), so the rule is passed and the version is good
enough with the lock on, too. English -0.02 [-0.18, +0.14], Russian alone +0.37 [-0.10, +0.90]. Strangers 18.9 to 10.9 words a minute, clips with a stranger's
words 84 to 50 of 400. The price: 33 of the owner's 1,600 clips are left empty, with 5.1 it is 23. No runaway.

**Where the empty clips come from.** A diagnosis, read at 06:29 of the same day on the same 2,000 clips, strength 1: the version without the cost for strangers'
words (`QUIET` 0), otherwise the same recipe. It changes no verdict and chooses nothing, because this set has already had its one say.

| lock on | 5.1 | held only | held, strangers' words cost 10 |
|---|---|---|---|
| owner's clips left empty, of 1,600 | 23 | 21 | **33** |
| English, Russian (800 each) | 3, 20 | 3, 18 | 5, 28 |
| crowd 5 dB under the owner, just as loud (800 each) | 2, 21 | 2, 19 | 4, 29 |
| empty clips of 100 more than 5.1 | | -0.12 [-0.39, +0.11] | +0.62 [+0.26, +1.04] |
| wrong words of 100 | 12.24 | 12.10, -0.13 [-0.33, +0.04] | 12.34, +0.10 [-0.08, +0.30] |
| strangers, words a minute | 18.9 | 20.2 | 10.9 |
| clips with a stranger's words, of 400 | 84 | 90 | 50 |

20 clips are empty in all three. The last version leaves 12 empty that the held one does not, and none the other way round. So the cost for strangers' words is what
silences the owner, mostly in Russian (10 of the 12) and where the crowd is as loud as the owner (10 of the 12). Without it strangers get 1.3 words a minute more than with 5.1, over the
limit of 0.5.

**A gentler cost.** Written down on 23 December 2026, 09:28, before anything of it was trained or read. Two versions: `QUIET` 1 and 3, everything else as above,
the same 41.7 minutes of lessons, three trainings each, their average at strength 1.

1. *Choosing.* All 2,000 clips of `sets/lock-large`, read by the training code on the rented card. This set has had its say twice and showed the cause, so it is no
   fresh judge any more; from now on it only chooses. Of the versions that leave at most 0.5 of 100 owner's clips more empty than 5.1 does, and write at most 0.5 words
   a minute more of strangers, the one with fewer wrong words in the owner's clips is taken. If neither does both, that is the answer, and it stops there.
2. *The last word.* `check.py` in the app's own engine, with the rules below. With the lock on, a new set decides, `sets/lock-fresh` (`lock_cafe.py`): the same kind
   of clips from people who are in no other test of ours, read once by 5.1 and once by the chosen version. It has 800 English and 669 Russian clips of 410 owners
   (12,203 words; no more unused Russian people were to be had) and 400 clips of strangers.
3. *The person's own 268 test-only takes*, once for this version. They were read for one version before, on 23 December at 05:07 and 05:28, and choose nothing.

What the choosing gave, 09:44, all on the card and by the training code. That code leaves about twice as many clips empty as the app's engine does (47 against 23 for 5.1),
so only the changes count here:

| lock on, `sets/lock-large` | owner's clips left empty, of 1,600 | of 100 more than 5.1 | wrong words of 100 | strangers, words a minute |
|---|---|---|---|---|
| Voice 5.1 | 47 | | 12.78 | 11.6 |
| `QUIET` 0 | 44 | -0.19 | 12.78, -0.00 [-0.22, +0.20] | **12.8** |
| **`QUIET` 1** | 53 | +0.38 | 12.90, +0.12 [-0.06, +0.32] | 11.5 |
| `QUIET` 3 | 58 | **+0.69** | 13.04, +0.26 [+0.07, +0.49] | 10.0 |
| `QUIET` 10 | 70 | **+1.44** | 13.34, +0.56 [+0.29, +0.89] | 8.3 |

Bold is over a limit. The more a stranger's word costs, the more often the owner is silenced, step by step, so `QUIET` 1 is taken. A training takes 54 to 62 seconds on
an L40S and 16 GB at its peak, 5.5 GB of them the models; the public clips beside the lessons are 42 minutes of sound, 114 MB as features.

`QUIET` 1 in the app's own engine, on the half that chooses, strength 1, read at 10:17:

| against Voice 5.1 | wrong words of 100 |
|---|---|
| public talk (500 clips) | -0.24 [-0.44, -0.03] |
| cafe, lock off (1,000) | -0.03 [-0.25, +0.19] |
| cafe with the lock on (1,600) | -0.06 [-0.25, +0.12], English -0.02, Russian -0.14 |

With the lock on 22 of the owner's 1,600 clips are left empty, with 5.1 it is 23 and with `QUIET` 10 it was 33. Strangers: 18.9 words a minute, the same as 5.1.

The last word, 11:21, on clips that chose nothing, every rule passed:

| against Voice 5.1 | wrong words of 100 |
|---|---|
| cafe, lock off (1,058 clips) | -0.18 [-0.43, +0.05] |
| cafe with the lock on (`sets/lock-fresh`, 1,469) | +0.17 [-0.11, +0.46], English +0.11, Russian +0.25 |

With the lock on 76 of these 1,469 clips are left empty, with 5.1 it is 73. Strangers: 18.7 words a minute against 19.2. So `QUIET` is 1 from here on.

On the person's own 268 test-only takes, read once, 11:28: 16.1% fewer wrong words [11.1, 21.0], 17.1 to 14.3 of 100, English -2.97, Russian -1.49 (judges Apple and
Whisper large-v3). The three trainings one by one: 16.9, 16.3 and 15.6%. The version with `QUIET` 10 had gained as much there, so the gentler cost gave nothing away.
Every rule passed.

**Open question.** Russian keeps less of its gain than English when the encoder is held. Two things to try another night: more Russian lessons, or fewer Russian
clips among those that hold.

**After the night** the newest candidate of each person is checked with `check.py`, at strength 1, then 0.75, then 0.5, until one passes all
public rules. This happens only on mains power and when nobody has touched the Mac for ten minutes; otherwise the check stops at once and goes
on another night with what it has read so far. A person's own takes are read for at most one candidate a week. `teach status` has one line
about the newest candidate.

**`fold.py MODEL.gguf OUT.gguf STRENGTH s1.f16 s2.f16 s3.f16`** writes the average of three trainings into a copy of the app's model file, so
the engine needs no change and the machine sends back 128 KB a training. Strength 0 to 1 is a factor on the numbers; 0 gives the original file
bit for bit. Inside the engine a block hears the scaled and shifted values to within 0.00003 (the first block, whose 8-bit weights are
rounded, to within 1 part in 300 of the typical value). Over 820 public clips the engine's words differ from the training code's in 1.32 of 100
for plain Voice 5.1, and in 1.03 to 1.29 with an add-on, while an add-on itself changes about 4.5.

**`check.py CANDIDATE STRENGTH [--choose | --public]`** decides with the app's own engine, prints PASS or FAIL for each rule and one plain line at the end.
It goes in three steps and stops at the first one that is not good enough:

1. The public clips: public talk, one fixed half of the cafe clips, divided by sentence, and with Voice Lock on `sets/lock-large`. Versions and strengths are chosen
   here (`--choose` stops here). The strength is the largest one that passes.
2. The other half of the cafe clips and, with the lock on, `sets/lock-fresh`, whose people are in no other set, for the one candidate and strength that was chosen.
   This has the last word (`--public` stops here).
3. The person's own test-only takes, once for a candidate; `own-scored.jsonl` keeps every time. They never choose anything.

The verdict is "good enough" or "good enough with Voice Lock off". The second one means that only the rules with the lock on fail: the app would
have to open the original model file while the lock is on. `verdict.json` keeps it, with the commit of the engine that read everything. The tool of
23 December 2026 is the engine of 583c83df, the same as main's, which puts lost marks and capitals back. Before and after are always read with one build.

| rule | limit |
|---|---|
| the engine writes what the training wrote, always at strength 1 | at most 0.5 words of 100 more apart than for 5.1 itself |
| public speech (500 Mozilla clips), cafe (2,058 clips), cafe with Voice Lock (1,600, then 1,469 others) | at most 0.3 more wrong words of 100, each |
| the owner's clips left empty with Voice Lock (the same clips) | at most 0.5 of 100 clips more |
| strangers with Voice Lock (400, then 400 others) | at most 0.5 more words a minute |
| no runaway, with the lock on and off, the three trainings one by one | not one clip with far more words than were said |
| own takes | at least 8% fewer wrong words, the 95% interval over sittings clear of zero |
| neither language worse on the own takes | at most 0.3 more wrong words of 100, each |
| each of the three trainings helps on the own takes | any gain |

The limit for the owner's empty clips was set on 23 December 2026 after the version above had been read. That version, 33 against 23, is 0.6 of 100 and would fail
it: it did not pass this rule, the rule did not exist yet.

The small set `sets/lock` (640 clips) that both halves used until then is no longer read: 154 clips cannot show how often the owner is silenced.

The own takes are judged by the first text in `judged/` whose model did not teach these lessons (`en.json`, `en-2.json`, ...); the others are told beside it. Since
GigaAM teaches Russian, Whisper's texts are the judge there (42 takes) and since 23 December in English, too (122 takes). The model that wrote them is not on this Mac, so
`judges` in `config.json` names nobody for now, and nobody hears new test-only takes. `config.json` needs
`"check": {"engine", "model", "lock", "first"}`: the engine's command line tool, the app's model file, the Voice Lock weights, and words to
put before the command (a queue for heavy work). The file `<engine>.commit` beside the tool names what it was built from. With `"public only": true` nobody's own takes are read.

**`blind.py`** lets the person judge themself, without knowing which version is which: `blind.py make FOLDER 2026-12-23 OTHER.gguf` reads their dictations from that day on that were neither
lessons nor tests, once with the app's model and once with the other, and keeps the first 20 places where words differ, at most two from one dictation. `blind.py open FOLDER` shows them one by
one on a page that only this Mac can open (127.0.0.1, with a secret in the address), with the sound of the place; `blind.py count FOLDER` says how often each version was chosen. Judges that are
models can like a version because it writes as they do; the person cannot. With 20 places only a clear lead means anything: 15 of 20, when none is the same.

**`fair.py`: four ways, one pair of ears.** Written on 24 December 2026, 10:00 Moscow, before any of the four texts of the person's dictations was made or read. The 16.1% above has two weak
points: the texts that judged were written by another model, and the engine was that of 22 December. So the person decides, by ear, with today's engine. Two questions: does the version taught on
this voice hear it better, and does it still add anything once a second model helps?

- *Four ways:* `alone` is Voice 5.1. `lessons` is the version installed on this Mac (`QUIET` 1, three passes). `helper` is 5.1 with the second check of pull request 286: GigaAM Multilingual v2 may
  respell a Russian word that the main model is unsure of (under 98%) and that sounds alike; English stays as it is. `both` is that check over the taught version.
- *Which dictations:* only those that taught nobody. First all that were made more than 20 minutes after the last lesson, then the test-only ones, newest first, three hours at most. None where the
  voice check heard somebody else. The installed version was not chosen by any of them: it was read on the test-only ones after it had been chosen on public clips. 5.1 and the helper were chosen
  without them too.
- *A place* is words that differ between any two of the four. Marks, capitals, um, ё and е, and the same letters parted in another way are no difference. Places with fewer than three equal words
  between them are one.
- *40 places,* by lot, at most two from a dictation: 14 Russian and 14 English ones where a lesson changed a word, 12 where only the helper did. If one kind has too few, the others fill up.
- *The page* plays the moment with three words before and after, and shows every text once, in an order drawn for each place, all in small letters without marks, because the ways write those
  differently. The person picks the words they said, or "None, or all the same". Nothing is said about the ways before the last answer.
- *What counts.* A way is right where it wrote the chosen words. Two ways are compared only at places where they differ: `lessons` against `alone`, `both` against `helper`, `helper` against
  `alone`, `both` against `alone`. One is better if it is right more often and chance (two-sided sign test) is below 5%. Anything else is told as "not decided", with the numbers.
- *What it can show.* If one way is right in three of four decided places, 40 of them show it nine times in ten, 25 of them seven times in ten. At 62%, what lessons reach for public speakers,
  40 would show it only three times in ten; that needs 150. So a clear answer here means a gain one would notice, and no clear answer means that it is small.
- *Beside it,* deciding nothing: how many places of 100 words differ at all, which is the most that any of this can change, and wrong words of all four by the independent model's texts, as before.
- *What it leaves out:* the person's dictionary, which works on all four alike, and Voice Lock, which is off.
- *Added at 10:35, before the first answer:* the taught version wrote 2% fewer words than 5.1, so some places may only be words said twice in a row ("I I think"), which one way writes and the other
  leaves out. That is a habit of writing and not of hearing. `fair.py kinds` sorts the places into words said twice, other words left out or added, and other words, and the answers are told for each
  kind beside the whole. The verdict stays with all 40.

**`cafe.py`** makes the large cafe test on the Mac from public sound: 1,029 clips of the FLEURS test (CC BY 4.0) with four other people behind the
speaker, each once in the cafeteria and once in the restaurant of DEMAND (zenodo.org/records/1227121; its data field says CC BY 4.0, its text
CC BY-SA 3.0). Our training scripts refuse DEMAND, and FLEURS' test part is a test for all our models. For testing only: no sound of it is shared.

Nothing of this reaches the app: that needs the person's yes and a change in the app.

**Private things** live in `~/.openramble/teach`, never here: `config.json` (project, subnet, disk, key, places of the weights), `people.json`,
`state.json`, `voices/`, `lessons/`, `money.json`, `log.txt`. The tool prints counts, never words or names of files.

**Set up.** Write `config.json` and `people.json` (keys: `DEFAULTS` in `teach.py`, `NEEDED` in `machine.py`, the example in `test_teach.py`), build
the voice check, then `python3 teach.py setup`:

    clang -O2 -I ../../engine/include -o ~/.openramble/teach/bin/voice_check voice_check.c libore.a \
      -framework Accelerate -framework Metal -framework Foundation -lc++

**A trial** has a home of its own: `TEACH_HOME=<folder>` with its own `config.json` and `people.json`. There the history, the folder and the old
lists must be named, so a missing line cannot lead to the real recordings, and the word list of the app is not read.

**Tests:** `/usr/bin/python3 -m unittest` in this folder. They use made-up sound, a pretend provider and a pretend machine. `test_learn.py` checks the holding with a tiny
model and needs torch; without it those three are skipped.

## Into the app

`teach use 2026-12-23-P1` folds the numbers into a copy of the app's model file and puts it where Ramble looks (`PersonalModel` in `Packages/LocalASR`):

    ~/Library/Application Support/OpenRamble/Models/Personal/voice.json                     base, sha256, byteCount
    ~/Library/Application Support/OpenRamble/Models/Personal/<12 characters of its sum>/voice.gguf

It takes only a candidate of this Mac's owner that passed every rule, those with Voice Lock on and those on the person's own takes, compared with the very model file it is
made from. On an APFS disk the copy shares its unchanged parts with the app's file. A version that another one replaced stays for a week, because a running Ramble may
still use it.

In Ramble it changes nothing by itself. Settings, About, Speech model gets one more row, "Your voice", with a switch that is off at first. A Mac without such a
version has no such row. The app reads the whole file once and compares its sum. It goes back to the standard model by itself, and the row says why, when the
version is damaged, when the engine can't open it, or when it was made from an older standard model than the app ships. A take, a recording or an imported file that is
under way then still gets its words. To take it out for good, delete the folder `Personal`.
