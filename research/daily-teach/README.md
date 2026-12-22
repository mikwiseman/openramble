# Daily teaching

Turns new dictations into lessons for our model. Once a day, on the Mac of the person who dictates; Python's standard library only.

    teach status           minutes waiting, taught and test-only, who still needs what, money spent
    teach run              collect, check, ask the teacher, write lessons
    teach run --dry-run    everything except the rented machine
    teach setup            folders, the program's own copy, the daily job (written, not loaded)

**What it does.** Reads Ramble's History (never writes there) and one folder per person, `~/Documents/Ramble teaching/<Name>`. Puts whole
sessions on the teaching or the test-only list. Checks each take for other voices. When half an hour of new teaching sound is ready, rents
one card, sends pieces of 2 to 20 seconds under codes, gets a spoken and a clean text from a stronger model, deletes everything there,
stops the machine, drops texts it does not believe, and writes `lessons/<date>.jsonl`. **Training on the lessons is not connected yet.**

**What never leaves the Mac.** `rules.may_leave` decides, and only a clear "solo" passes: another voice, perhaps another voice, too short,
check failed or not run all stay. So does everyone without both dates in `people.json` (signed agreement, filed notice about sending
voices abroad), and every test-only take. Takes with a second voice wait on a list of their own; the tool cannot tell yet who the second
voice is, so all of them stay.

**Rules**, each a small function in `rules.py` with its tests:

- A pause of 20 minutes ends a session. One session in five is test-only for good, chosen by its start time, never by what was said.
- A text is dropped when it is empty, over 6 words a second, repeats itself or uses letters other than Russian and English.
- The word list may only respell names. The clean text may only leave words out; otherwise the lesson has the spoken text alone.
- A take deleted in Ramble takes its lesson with it. A History that cannot be read stops the run and deletes nothing.
- At most $2 a run, $30 a month, one run a day. The provider's price is asked before each run; no price, no run.
- A model is never scored against its own teacher alone: two numbers, one of them from an independent text, or "not scored".

**The machine** (`machine.py`, `server/`). Spot first, regular if there is no room. Its own timer switches it off 45 minutes after every
start. Sound and texts are only in its memory, the shared disk is read-only, and the model's server listens to that machine alone.

**Private things** live in `~/.openramble/teach`, never here: `config.json` (project, subnet, disk, key, places of the weights), `people.json`,
`state.json`, `voices/`, `lessons/`, `money.json`, `log.txt`. The tool prints counts, never words or names of files.

**Set up.** Write `config.json` and `people.json` (keys: `DEFAULTS` in `teach.py`, `NEEDED` in `machine.py`, the example in `test_teach.py`), build
the voice check, then `python3 teach.py setup`:

    clang -O2 -I ../../engine/include -o ~/.openramble/teach/bin/voice_check voice_check.c libore.a \
      -framework Accelerate -framework Metal -framework Foundation -lc++

**Tests:** `/usr/bin/python3 -m unittest` in this folder. They use made-up sound, a pretend provider and a pretend machine.
