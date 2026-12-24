# Voices for Ramble

An app in which people who were invited give their voice, so that the speech
model learns to understand people where it is noisy. It is an app of its own and
no part of Ramble: nobody meets it by using Ramble.

A person opens a personal link, signs two short papers, reads eight sentences in
quiet, turns music on, reads eight more against it, and talks about something. On
a walk they only talk. That is all there is.

## Trying it

```bash
./scripts/voices-sounds.sh                      # the music, once: needs ffmpeg
node web/voices/lay.mjs web/voices/dist         # a try: it sends nothing
python3 web/voices/server/voices.py serve /tmp/box --free 1 --pages web/voices/dist
```

Then open `http://localhost:8787/`. `./scripts/test-voices.sh` tests the rules,
the mailbox, and a walk through the app in Chromium.

For real people `lay.mjs` takes a second argument, a file with the address of the
play page and, in both languages, who is responsible (name and address), where to
write, and in which country the server stands. Without all of that it refuses:
nobody signs a paper with a hole in it.

## What is recorded

Each sentence and each talk is a WAV of its own: one channel, 16 bits, at the
microphone's own rate, as raw as the browser gives it. The browser's removal of
noise and echo and its loudness control are off, because what they take away
can't be put back. Beside it lies a JSON file:

| Field | What it says |
|---|---|
| `person` | a number, never a name |
| `kind`, `language`, `name`, `text` | read or talk, what stood on the page |
| `noise` | `kind`: none, song, cafe or talk. `from`: this device or another. `verdict`, `level`, `volume`, and with music from this device `file` and `at`, the place in it |
| `loudness` | in dB: `voice`, `room`; in seconds: `spoken`; `clipped` |
| `part`, `cut` | a talk in several pieces; one that broke off |
| `device`, `rate`, `seconds`, `time`, `consent` | which version of the papers was signed |

Singing is also a voice, so every recording says what was on. For a talk `text` is
the topic and not what was said.

## Where the music comes from

A computer can play it itself, and finds the right loudness alone. Better is a
phone a metre or two away, because a laptop's loudspeakers sit beside its
microphones: that is one word on the page, "on a phone nearby", and the phone
opens the play page.

A phone that records can't also play. With a raw microphone an iPhone sends what
it plays to the earpiece, hardly to be heard. So on a phone the music comes from
another device or not at all.

"Loud enough" means level with the person's own quiet voice, 9 dB less at most.
People raise their voice against music, so what is left in the recording is about
10 to 15 dB between voice and music.

## Nothing is lost

- A take goes to the device's own store (IndexedDB) every second while it is
  spoken. If the page dies, a talk is there up to its last second. A sentence is
  read again, because half of one has the wrong text.
- A call, another app or a locked screen closes an iPhone's microphone. The app
  notices, keeps what there is and waits.
- A take leaves the device when the server has said the same SHA-256. Without the
  internet it waits, and the app says how many do.
- Safari deletes what a page keeps after seven days without a visit. So takes are
  sent at once and not in the evening.

## Privacy

The device keeps the signed papers and the takes that are not sent yet. The
server keeps, under a number, the takes and what is in the table above, and in
another folder the papers with the name and the signature. Whoever has the
personal link can add recordings and take all of them back, and can't listen to
any. Recordings are not sealed: who can enter the server can listen, and the
consent says who that is. The log holds numbers and sizes. The page asks no
server but its own, and `scripts/check-network-surface.sh` holds it to that.

## The papers, and why they read as they do

This is what was read in the laws in December 2026, not a lawyer's advice.

- **Consent can be taken back, always.** Article 7(3) of the GDPR and article 9(2)
  of the Russian law 152-FZ both say so, and a paper that says otherwise is void
  in that point. What holds is: recordings are deleted and nothing more is taught
  with them, and a model that has already learned stays as it is.
- **Two papers.** Since 1 September 2025 Russia wants the consent to personal data
  apart from everything else a person signs (152-FZ, article 9(1)). The second
  paper is the permission to teach with the recordings.
- **People who work for whoever asks.** European authorities doubt that an
  employee is free to say no. So the paper says that a no changes nothing, and
  that has to be true.
- **Which country.** Since 1 July 2025 recordings of Russian citizens may not first
  be stored outside Russia (152-FZ, article 18(5)). That holds for foreigners who
  collect them with consent as well (article 1(1.1)). A copy may go abroad later,
  after a notice to the authority. For people in Europe a server in the EU is the
  plain answer. `voices.py` is one file and runs in either place.
- **The voice does not identify.** It teaches how to tell voices apart, and is not
  used to find out who somebody is. If that ever changes, it needs another consent.

If a server keeps backups, what a person deletes lives on in them for some days.
The paper gives 30 days, and the backups have to be shorter than that.

## The server

`server/voices.py` is one file for Python 3.11 with nothing to install. It listens
on 127.0.0.1 behind a web server with https, which also gives out the folder that
`lay.mjs` made and keeps no log of visitors. It needs a user of its own that may
write only to its folder, stops while 10 GB of the disk are still free, and takes
8 GB from one link at most.

```bash
voices.py invite /srv/voices https://voices.example   # one personal link
voices.py list /srv/voices                            # numbers and minutes
rsync -a server:/srv/voices/recordings/ recordings/   # fetch them for teaching
```

Nothing runs anywhere yet.

## Later

Hebrew and Greek need two files each in `texts/` and a column in `words.json` and
`consent.json`; the pages already lay themselves out from the right.
