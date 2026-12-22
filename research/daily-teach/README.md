# Daily teaching

Turns new dictations into lessons for our model. Once a day, on the Mac of the person who dictates; Python's standard library only.

    teach status           minutes waiting, taught and test-only, who still needs what, money spent
    teach run              collect, check, ask the teacher, write lessons
    teach run --dry-run    everything except the rented machine
    teach judge            independent texts for the test-only takes, made on this Mac
    teach import FOLDER    texts the teachers already wrote for these takes elsewhere become lessons (--dry-run only counts)
    teach setup            folders, the program's own copy, the daily job (written, not loaded)

**What it does.** Reads Ramble's History (never writes there) and one folder per person, `~/Ramble teaching/<Name>` (not in Documents: macOS
hides that from a daily job). Single recordings work there, and so does the whole History folder of another Mac, whose list gives the dates and
languages. Recordings of meetings are left out. Puts whole sessions on the teaching or the test-only list. Checks each take for other voices. When half an hour of new teaching sound is ready, rents
one card, sends pieces of 2 to 20 seconds under codes, gets a spoken and a clean text from a stronger model, deletes everything there,
stops the machine, drops texts it does not believe, and writes `lessons/<date>.jsonl`. **Training on the lessons is not connected yet.**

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

    "judges": {"ru": {"name": "...", "run": [...]}, "en": {"name": "...", "run": ["<apple-transcribe>", "run", "en-US"]}}

`run` is any program that takes a list of WAV files (at most 20 seconds each) as its last argument and prints a line
`{"n" or "file", "text"}` for each. Models on this Mac run without a network. A judge is never the teacher of its language. A language can name several in a list, and
the first that is not the teacher is taken, so a new teacher needs no other change.
`judges/gigaam.py` runs GigaAM v4 (10 minutes of speech in 13 seconds with 2 GB of memory on an M4 Pro). Apple's own recognizer needs no
download: `research/voice-2026-11/teachers/apple/main.swift` for English, the same program with `DictationTranscriber` for Russian. On 10 public
minutes of each language they had 5.9 (GigaAM, Russian), 5.6 (Apple, English) and 18.2 (Apple, Russian) wrong words of 100.

**Rules**, each a small function in `rules.py` with its tests:

- A pause of 20 minutes ends a session. One session in five is test-only for good, chosen by its start time, never by what was said.
- A text is dropped when it is empty, over 6 words a second, repeats itself or uses letters other than Russian and English.
- Every lesson carries the code of its sitting (takes with less than 20 minutes between them), so a training can hold whole sittings back.
- A training gets one person's newest hour of lessons (`hand_over`: `learn.jsonl` and `wav/`), with codes for the person, the take and the
  sitting. Under 15 minutes it gets nothing. Whether each take may leave is asked again at that door.
- The word list may only respell names. The clean text may only leave words out; otherwise the lesson has the spoken text alone.
- A take deleted in Ramble takes its lesson with it. A History that cannot be read stops the run and deletes nothing.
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

**Private things** live in `~/.openramble/teach`, never here: `config.json` (project, subnet, disk, key, places of the weights), `people.json`,
`state.json`, `voices/`, `lessons/`, `money.json`, `log.txt`. The tool prints counts, never words or names of files.

**Set up.** Write `config.json` and `people.json` (keys: `DEFAULTS` in `teach.py`, `NEEDED` in `machine.py`, the example in `test_teach.py`), build
the voice check, then `python3 teach.py setup`:

    clang -O2 -I ../../engine/include -o ~/.openramble/teach/bin/voice_check voice_check.c libore.a \
      -framework Accelerate -framework Metal -framework Foundation -lc++

**A trial** has a home of its own: `TEACH_HOME=<folder>` with its own `config.json` and `people.json`. There the history, the folder and the old
lists must be named, so a missing line cannot lead to the real recordings, and the word list of the app is not read.

**Tests:** `/usr/bin/python3 -m unittest` in this folder. They use made-up sound, a pretend provider and a pretend machine.
