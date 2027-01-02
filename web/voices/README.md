# Voices for Ramble

A game that is played with the voice, called "Reed aloud" on the page. A person
reads a silly story aloud, and after every second page somebody noisier joins in:
a radio, a café, the neighbours, a brass band, a goose. In the end they see how
many of twelve pages came through, and can keep a picture of it. What they read
teaches a speech model to understand people where it is noisy, if they give it.
Those who like it calmer just talk about something.

It is an app of its own and no part of Ramble. Everybody can play; nobody has to
give anything. Whoever was invited to give their voice opens the link with
`#invited` at its end: then "My voice" sends everything they said, after two short
papers were signed. Anybody else is asked once, after a story, whether they want
to share what they just read: see "Somebody whom nobody invited".

## Trying it

```bash
./scripts/voices-sounds.sh                      # the music, once: needs ffmpeg
node web/voices/lay.mjs web/voices/dist         # a try
python3 -m http.server -d web/voices/dist 8787 --bind 127.0.0.1
```

Then open `http://localhost:8787/`. `./scripts/test-voices.sh` tests the rules,
the tool on the Mac, and a walk through the app in Chromium.

For real people `lay.mjs` takes a second argument, a file that says in both
languages which company is responsible (full name and address, and its short name),
where to write, and in which country the recordings lie. Without all of that it
refuses: nobody signs a paper with a hole in it. Without the file it lays out a try, whose
papers show their blanks, and the Mac doesn't take in what a try made unless it
is asked to.

What `lay.mjs` made are plain files. Any web server with https can give them out,
and it learns nothing: the page asks nobody for anything after that.

## The game

- **Nobody turns anything on or off.** The page plays every noise itself, and knows
  at every moment what it plays (`game/crowd.js`). The small face beside the words
  does what the person should do: a finger on its lips, or an open mouth that moves
  with their voice.
- **It hears whether the noise is there.** Before somebody joins in, the app listens
  for two seconds and makes them just loud enough for this person, this room and
  this computer. Sound that is off, or that goes into headphones, is noticed at once,
  also in the middle of a page, and it goes on by itself when it is back.
- **A page turns itself.** Words become black as the voice comes through. When enough
  of them have, and it is quiet for a second, the next page comes. Half a page is
  asked for once more, and then the story goes on: nobody gets stuck.
- **What "came through" means.** The app compares how loud the microphone is with what
  the noise alone would be there (`game/rules.js`). It counts how long a voice stands
  over it. It doesn't know which words were said; that takes a speech model, which
  the game would have inside Ramble.
- **The stories** are in `game/stories-*.json`, twelve pages each, written the way
  people dictate. `This and that` puts single sentences of `texts/sentences-*.json`
  together, those that were read the fewest times.
- **The guests** are drawn in `game/folk.js` and stand in the field of `game/stage.js`.
  They move only with the sound that they make, and the reeds only with the voice.
- **Nothing is won by sharing**, and nothing is counted against anybody. The best
  result is the only number that is kept, on this device.

## On a Mac

```bash
./apps/voices-mac/build.sh ~/Desktop         # "Voices for Ramble.app", a try
swift test --package-path apps/voices-mac
```

The app shows these same pages in a window and gives them two things that a
browser doesn't have: the three microphones of a MacBook, and the Mac's own share
menu, with "Save the file" on top.

For real people `build.sh` takes the same file as `lay.mjs`, on the Mac that makes
Ramble's own versions: `./apps/voices-mac/build.sh OUT PLACE.json`. Other Macs open
only what Apple has notarized, so it signs with the same Developer ID, sends the app
to Apple, waits, and leaves a ZIP in `OUT`. That ZIP is what people get.

macOS gives the three microphones only to somebody who asked for its voice
processing, so the app asks, takes the three raw channels past it, and tells macOS
not to turn the music down. The voice processing itself never runs. With other
microphones, or when the three don't come, it records the one channel that every
app gets.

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
| `noise` | `kind`: none, song, cafe, talk, band or goose, whoever came last. `from`: this device. `volume` and `level` of all together. `all` names everybody who played: `file`, `at`, the place in it, and `share`, their part of the loudness |
| `game` | which story and page, and who was there |
| `loudness` | in dB: `voice`, `room`; in seconds: `spoken`; `clipped` |
| `part`, `cut` | a talk in several pieces; one that broke off |
| `app`, `device`, `model` | web or mac, and which Mac |
| `rate`, `channels`, `bits`, `seconds` | how the sound is written |
| `time`, `consent` | when, and which version of the papers was signed |
| `guest` | true when nobody invited this person: the Mac adds it |

Singing is also a voice, so every recording says what was on. For a talk `text` is
the topic and not what was said.

## How loud the noise is

With nobody but the radio, the noise stands 14 dB under the person's own quiet
voice, and with the goose 2 dB. People raise their voice against noise by 8 to 10
dB without knowing it, so what is left in the recording is about 10 dB in the end.

A phone that records can hardly play. With a raw microphone an iPhone sends what it
plays to the earpiece. Then the app says that it can't hear the radio, and the story
goes on in quiet.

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
- Some windows may keep nothing: a preview, or a page inside another in a private
  window. There the takes live as long as the page, the first page says so, and
  nothing can be shared or sent, because nobody could take it back from there.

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
- **Not from Russia, not from Illinois.** Both kinds of givers say that they live in
  neither, as long as no first copy lies in Russia, and because of Illinois' law on
  voiceprints, see below.
- **Rented computers stand in the EU.** Data that shows somebody's voiceprint may
  leave it only with more papers, in some countries after telling the authority
  (GDPR, articles 9 and 44 to 49).
- **Nothing else.** Another use of a voiceprint needs another consent, so the papers
  name every use.
- **The voice does not identify.** It teaches how to tell voices apart, and is not
  used to find out who somebody is. If that ever changes, it needs another consent.

The paper gives 30 days for deleting everything, the backup disk included.

## Somebody whom nobody invited

After a story the game offers to share what was just read. That is `offer.js`: one page, one tick, one button, and "Keep it to myself"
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
- **Three years**, where the papers for invited people say ten: a guest can't be
  asked again.
- **From outside the EU** a representative in the EU is needed to offer this to
  people there, except for rare processing with little risk (GDPR, article 27). A
  company from elsewhere whose recordings are looked after by somebody who works in
  the EU for good counts as being there (EDPB, guidelines 3/2018), and needs none.

Mail carries it: 20 MB is what every large service takes, and a file grows by a
third on its way, so `LETTER` is 14 MB, more than two minutes of reading. "Take it
back" is on "My voice", as large as everything else there.

## The whisper round

`whisper/` is a small round beside the game: somebody reads half a minute aloud and half a
minute in a whisper, whispers ten sentences to their MacBook, first alone and then beside
two voices from a phone, is silent for half a minute, and sends one file. It takes about
ten minutes. What becomes of the files, and what counts, stands in
[research/whisper-round-2026-12](../../research/whisper-round-2026-12/README.md).

It is for something else than the game. These recordings are played to dictation apps,
Ramble among them, to count which one understands a whisper, and **they may teach
nothing**, except that Ramble listens to the first two of them, as it does for everybody
who shows it their voice, and forgets them after the count. So everything of theirs is kept apart: one paper of their own (in
`whisper/words.json`, with a second tick for publishing the sound that is free to leave
out), a store of their own, files that are called `ramble-whisper-…`, a folder of their
own on the Mac, and an app of their own:

```bash
ROUND=whisper ./apps/voices-mac/build.sh OUT PLACE.json    # Whisper-Round.zip
python3 web/voices/mac/voices.py --whispers receive        # into ~/Ramble Whispers
python3 web/voices/mac/voices.py --whispers list           # who is complete, and how many
```

Complete are both samples, all ten sentences and the silence, each with three
microphones, and at least four of the sentences beside the two voices as loud as they
should be. The app makes no file before everything is said, so whoever lacks a recording
lost it on the way.

**What to send people.** The ZIP with the app, and `web/voices/sounds/colleagues.mp3`,
named `two-voices.mp3`. The app can send that sound to a phone as well, but only by
AirDrop or through a messenger on the Mac, and somebody with an Android phone may have
neither. What comes back is about 100 MB: three microphones make 26 MB a minute, the
film 19. Mail doesn't carry that. Telegram, WhatsApp and AirDrop do.

**The film of the face.** Ramble reads lips as well, so this round films the face. Every take has a film of 640 by 480 without sound, which is what
Ramble itself sees. The person watches themselves in a circle the whole time, and its rim
is red while something is recorded. The film leaves the Mac only inside the file that the
person sends. The paper says what may happen to it: it is shown to Ramble alone, goes to
no online service, is never published, teaches nothing, and is deleted as soon as the
comparison is counted, within a year in any case. `voices.py --whispers forget-films`
does that, and `list` says how old the oldest film is. The game never opens a camera:
its app has no right to, and `scripts/check-network-surface.sh` keeps it so.

- **The two samples** last 20 seconds at least. Ramble judges a sample in pieces of 3.5
  seconds and needs four good ones. Any take ends after 110 seconds, as a break, and the
  page says so 15 seconds before: whoever is silent so long has gone away, and nobody
  films an empty chair.
- **A take is whole, or it isn't kept.** The words appear only once the sound and the film
  run. When a piece of the sound is missing, the microphone gives nothing, or the film
  fails, the page names the sentence, and it is read again. Half a take would be of no use,
  and a copy of somebody's voice that they don't know of.
- **Taking it back** works before and after sending. The page keeps the note until the
  person has given it away, or says that no file ever left. If the note reaches the Mac
  before the file does, `withdrawn.json` remembers it and `voices.py` refuses the file.
- **What the app keeps.** Everything lies in the page's own store until the person deletes
  it, which they can from the moment they signed. The files that it hands to the share
  menu go when they do that, and whenever the app is closed. A copy in Downloads is the
  person's own, and the app says so.
- **Where the sound goes.** Three of the other apps work online, in the USA. The paper names
  their makers, says that a contract holds each of them to Europe's rules, and asks for the
  voiceprint by its name. Before the app goes out these contracts have to be in hand, or
  the name goes out of the paper. Nobody from Washington State takes part, besides
  Russia and Illinois: its law counts a voice and a face as health data, wants papers of
  its own for them, and spares no small company (RCW 19.373).
- **Three microphones and one clock.** The round needs the three microphones of a
  MacBook side by side, so it runs in its app and a browser is told so. In `film.began`
  each take says where its first picture lies in the sound, in seconds.
- **Which sentences.** Four sets of ten, by chance, and each person begins with another
  one of the ten, so every sentence is whispered in every room by somebody
  (`whisper/rooms.js`). No model may be tried on them before the count.
- **The two who talk** are twelve minutes of an old free recording. The person sends them
  to their phone with the share menu, puts it two steps away, and turns its volume until
  a dot stands in the middle: 4 to 12 dB under their own whisper, later within 4 dB of it.
  People move, and phones lock, ring and end. So after every sentence the two are measured
  alone for a second and a half, and each take keeps in `noise` how loud they were
  (`talkers`) and how far that lies under the middle one of the person's quiet whispers
  (`under`), in dB. When they are gone the person is told, and the sentence comes again.
- **Is it a whisper?** `whisper/pitch.js` looks for a pitch, never for words. A take
  with a voice in it, an empty one, one shorter than anybody can whisper, or one in which
  the camera saw no face is asked for again, twice at most. Then it stays, with `trouble`
  in its letter: some people keep a little voice in every whisper. Beside the talkers
  nobody looks for a pitch, because there it would be theirs.

## Later

Hebrew and Greek need two files each in `texts/` and a column in `words.json` and
`consent.json`. Hebrew is read from the right, so the page needs `dir` as well.

## The talk round

Talk Round is a separate Mac app for the [three-person trial](../../research/smile-round-2027-01/PLAN.md).
It starts in the Mac’s language, with a choice of English or Russian before signing.
The single tick covers teaching and testing with sound and film. The paper in
`talk/words.json` names the uses, who may see the pictures and who can take part.
For a local try leave out `PLACE.json`. As with Whisper, use the complete company
details for a build that goes to people.

```bash
ROUND=talk ./apps/voices-mac/build.sh OUT PLACE.json
python3 web/voices/mac/voices.py --talks receive
python3 web/voices/mac/voices.py --talks list
python3 web/voices/mac/voices.py --talks forget 017
```

The camera opens after consent. Once it sees a face in the circle, the person
can start. A ring replaces the mirror for the rest of the round, including after
a pause or restart. It fills over 40 seconds of microphone time. The next quiet
third of a second ends the take, with a hard stop at 50 seconds. After nine
talks come four sentences, each in four ways. Next or Space ends a sentence.
Pausing discards the current take. A missing part or a face seen in fewer than
half the checks means another try. Completed takes stay in `ramble-talks` on the
person’s Mac until they delete them.

Each `ramble-talk-…zip` holds one signed paper and 25 pairs of mono 24-bit WAV
and silent 640 × 480 MP4 files. At 48 kHz and the 1.9 Mbit/s video target,
seven minutes is about 160 MB. Long sentences or a higher microphone rate can
bring it over 200 MB. The send screen shows the actual size. Each take has a
unique `id`, a `prompt`, `time`, `language`, and either `kind: talk` with `tone`
(`plain` or `light`) or `kind: face` with `face` (`usual`, `smile`, `pressed` or
`nose`). The three rounds refuse one another’s files and withdrawal notes.

Only the talk round goes into `~/Ramble Talks`. A complete person has all 25
different takes with both files. The name stays apart in `signed/`. A withdrawal
note or `forget` deletes the recordings and every label for that number. Remove
copies in the chat and on the backup disk too, within 30 days. Recordings and
labels can stay at most three years, the signed paper three more.

### Labelling

With Python 3 and ffmpeg on the receiving Mac, run the first command and open
the local address it prints. Use a different name for each person labelling.

```bash
python3 research/smile-round-2027-01/label.py A
python3 research/smile-round-2027-01/label.py --agree A B
```

The page binds only to `127.0.0.1`. It shows six pictures from each full
five-second stretch of a talk (a shorter tail is skipped), or from a whole face
sentence, in hash order. It gives no sound, name or prompt. Pictures stay in
memory. Press **1** for a clear smile, **2** for faint or short, **3** for none,
**4** if you can’t tell. **Backspace** takes the last answer back. Each choice
goes straight to `labels/A.tsv` as person number, take id, start in seconds and
answer. Run it again to continue. Stop the local page with Ctrl-C.

Agreement counts identical keys on pieces both people labelled. Each person’s
clear smiles per 100 labelled pieces are shown separately for light and plain
talks. Face sentences only enter agreement. Both tools accept `--folder DIR`
to use a test folder.
