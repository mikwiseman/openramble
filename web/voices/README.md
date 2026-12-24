# Voices for Ramble

An app in which people who were invited give their voice, so that the speech
model learns to understand people where it is noisy. It is an app of its own and
no part of Ramble: nobody meets it by using Ramble.

A person opens the link they were sent, signs two short papers, reads eight sentences in
quiet, turns music on, reads eight more against it, and talks about something. On
a walk they only talk. That is all there is.

## Trying it

```bash
./scripts/voices-sounds.sh                      # the music, once: needs ffmpeg
node web/voices/lay.mjs web/voices/dist         # a try
python3 -m http.server -d web/voices/dist 8787 --bind 127.0.0.1
```

Then open `http://localhost:8787/`. `./scripts/test-voices.sh` tests the rules,
the tool on the Mac, and a walk through the app in Chromium.

For real people `lay.mjs` takes a second argument, a file with the address of the
play page and, in both languages, who is responsible (name and address), where to
write, and in which country the recordings lie. Without all of that it refuses:
nobody signs a paper with a hole in it. Without the file it lays out a try, whose
papers show their blanks, and the Mac doesn't take in what a try made unless it
is asked to.

What `lay.mjs` made are plain files. Any web server with https can give them out,
and it learns nothing: the page asks nobody for anything after that.

## On a Mac

```bash
./apps/voices-mac/build.sh ~/Desktop         # "Voices for Ramble.app", a try
swift test --package-path apps/voices-mac
```

The app shows these same pages in a window and gives them two things that a
browser doesn't have: the three microphones of a MacBook, and the Mac's own share
menu, with "Save the file" on top. For real people `build.sh` takes the same file
as `lay.mjs`. An app that was built on another Mac opens only when Apple has
notarized it, which needs a Developer ID: `IDENTITY="Developer ID Application: …"`.

macOS gives the three microphones only while its voice processing is on, so the
app switches that on, takes the three raw channels past it, and tells macOS not
to turn the music down. With other microphones, or when the three don't come, it
records the one channel that every app gets.

## From the person to the Mac

At the end the app makes one file, `ramble-voice-3f2a-1.zip`, and the person sends
it any way they like. On an iPhone and in Safari that is the system's own sheet.
Chromium hands on only kinds of files from a list of its own, and ZIP isn't among
them, so there the app saves the file and the person attaches it.

On the Mac the file is saved like any other, and then:

```bash
python3 web/voices/mac/voices.py receive      # takes in what lies in Downloads
python3 web/voices/mac/voices.py list         # numbers, names, minutes, what is missing
python3 web/voices/mac/voices.py forget 017   # after a letter, in place of the note
```

It checks every recording against the sum it had when it left the device, gives
the person a number, sorts everything into `~/Ramble Voices`, and removes the file
from Downloads. A file that a Mac has already unpacked is as good. Each file also
names all recordings that were sent before it, so a file that got lost is noticed
with the next one, and the tool says what to ask for.

There is no second copy unless somebody makes one. A disk that is plugged in now
and then is enough, and this also carries out there what was deleted here:

```bash
rsync -a --delete ~/"Ramble Voices"/ /Volumes/DISK/"Ramble Voices"/
```

## What is recorded

Each sentence and each talk is a WAV of its own: one channel, 16 bits, at the
microphone's own rate, as raw as the browser gives it. The Mac app writes 24 bits
and up to three channels, one for each microphone, side by side and untouched.
Each of the three is about 28 dB quieter than a Mac's usual sound, so 28 dB are
added to what is measured and nothing to what is kept. The browser's removal of
noise and echo and its loudness control are off, because what they take away
can't be put back. Beside it lies a JSON file:

| Field | What it says |
|---|---|
| `person` | a number, never a name: the Mac adds it |
| `kind`, `language`, `name`, `text` | read or talk, what stood on the page |
| `noise` | `kind`: none, song, cafe or talk. `from`: this device or another. `verdict`, `level`, `volume`, and with music from this device `file` and `at`, the place in it |
| `loudness` | in dB: `voice`, `room`; in seconds: `spoken`; `clipped` |
| `part`, `cut` | a talk in several pieces; one that broke off |
| `app`, `device`, `model` | web or mac, and which Mac |
| `rate`, `channels`, `bits`, `seconds` | how the sound is written |
| `time`, `consent` | when, and which version of the papers was signed |
| `guest` | true when nobody invited this person: the Mac adds it |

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
- A device keeps a recording for 30 days after it was sent, or until it needs the
  room. "Send it again" makes a new file, and the Mac takes from it what it hasn't
  got.
- Safari deletes what a page keeps after seven days without a visit. So the app
  says that a recording is only on this device until it is sent.

## Privacy

The device keeps the signed papers, the takes that are not sent yet, and for 30
days those that are. The Mac keeps, under a number, the takes and what is in the
table above, and in another folder the papers with the name and the signature. The
file on its way holds both, and whoever carries it, such as a messenger, holds it
too. The person chooses that way, and the papers say so. The page asks no server
for anything, the tool on the Mac has no network, and
`scripts/check-network-surface.sh` holds both to that.

"Delete all my recordings" empties the device at once. For what was sent it makes
a note, a file like the others. When the Mac takes that in, the recordings of this
person are gone there, and a file of theirs that arrives later is deleted unread.
The tool says what it can't do: delete the files in the chat, on the backup disk,
and in copies that were made for teaching.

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
  after a notice to the authority. For people in Europe any place in
  the EU is fine. A database is any ordered collection on any medium, so a Mac that
  stands in Russia can be the first place, and one that travels can't always. No
  official word about laptops was found, and whether a foreign messenger on the
  way breaks the rule is disputed.
- **The voice does not identify.** It teaches how to tell voices apart, and is not
  used to find out who somebody is. If that ever changes, it needs another consent.

The paper gives 30 days for deleting everything, the backup disk included.

## Somebody whom nobody invited

A game that teaches a person's own Ramble can offer at its end to share what was
read. That is `offer.js`: one page, one tick, one button, and "Keep it to myself"
beside it. Its words are in `texts/offer.json`. The game calls it with its takes
and says what happens afterwards:

```js
offer({ takes, texts, language, place, person, number, before, soundOf, show, shared, kept });
```

`person` is a number made only for sharing and used for nothing else. The file has
`agreed`, the whole page as it was read, in place of `signed`. The Mac takes it in
as "a guest", marks every recording with `guest`, and asks to listen before it
teaches, because anybody can send a file.

- **What may be shared** (`shareable()`): sentences of the app, read in quiet or
  against sounds that this app plays itself. Not a talk, where people tell private
  things, and nothing with a room full of others or with somebody's own music:
  those people didn't agree, and the music isn't ours.
- **No name.** The recording doesn't need one, so nobody asks. Taking it back works
  with the app's note or with a letter that names the file.
- **It has to be free.** A yes that is paid for with points, or a game that stops
  without it, is no consent (GDPR, article 7(4)). So sharing gives nothing in the
  game, and the no is as large as the yes.
- **Adults only.** In Europe the age for a consent of one's own lies between 13 and
  16, by country (GDPR, article 8). One rule for all is simpler.
- **Voiceprint.** Teaching Voice Lock measures what is special about a voice.
  Illinois wants a written notice and a signed release for that (740 ILCS 14), an
  electronic signature is enough, and people there sue by themselves. So the page
  uses the word, says for how long, and leaves out Illinois.
- **Russia** is left out as long as the first copy isn't stored there, see above.
- **Three years**, where the papers for invited people say ten: a guest can't be
  asked again.
- **From outside the EU** a representative in the EU is needed to offer this to
  people there, except for rare processing with little risk (GDPR, article 27).

Mail carries it: 20 MB is what every large service takes, and a file grows by a
third on its way, so `LETTER` is 14 MB, more than two minutes of reading. "Take it
back" has to be where the game is, before the offer is shown to anybody. It isn't
there yet.

## Later

Hebrew and Greek need two files each in `texts/` and a column in `words.json` and
`consent.json`. Hebrew is read from the right, so the page needs `dir` as well.
