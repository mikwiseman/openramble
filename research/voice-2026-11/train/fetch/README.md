# Fetching the data, test sets and models

`fetch.py` downloads everything the training needs onto the rented server: the speech
data, the noise and rooms, the test sets and the models. Every source is pinned to an
exact version, and every file is checked. `sources.py` lists the sources and says where
each number in it comes from. `lock.json` holds every chosen file with its size and
checksum, so the server downloads exactly the files chosen on this Mac.

```
cd research/voice-2026-11/train && source env.sh
export DATA_ROOT=/data            # on the server: the big volume
export HF_TOKEN=...               # from the environment only; needed for ivrit.ai

$TRAIN_PY fetch/fetch.py plan                 # hours, files, GB and license of every source, and the disk
$TRAIN_PY fetch/fetch.py manual               # what Mik downloads or accepts by hand
$TRAIN_PY fetch/fetch.py get all              # everything, about 2.9 TB
$TRAIN_PY fetch/fetch.py get yodas-granary-ru # one source; `yodas-granary` is all 23 languages
$TRAIN_PY fetch/fetch.py get fleurs --hours 2 # only the lock's first files, up to 2 hours (a spread sample)
$TRAIN_PY fetch/fetch.py get realman-noise --only Laundry   # only the files whose path matches
$TRAIN_PY fetch/fetch.py get all --dry-run    # ask every server for its sizes, download nothing
$TRAIN_PY fetch/fetch.py verify               # hash everything on disk again
$TRAIN_PY fetch/fetch.py prune <source> --labelled M --keep K   # after labelling a batch (below)
```

On this Mac the token sits in Hugging Face's default store, which env.sh hides by moving
`HF_HOME`; huggingface_hub's own lookup reads it into the environment without showing it:

```
export HF_TOKEN="$(env -u HF_HOME $TRAIN_PY -c 'from huggingface_hub import get_token; print(get_token() or "")')"
```

`--workers` sets how many files download at once (8 by default). `get all` fetches the models
and test sets first, then the noise, then the training data.

## Where things land

Everything lands under `$DATA_ROOT`, which is `$TRAIN_ROOT/data` when it is not set
(`~/.openramble/voice/train/data` on this Mac). Three sources stay where the program's own
scripts already put them, so the code that reads them finds them unchanged:

- Parakeet Ultra in `$HF_HOME`, through `train/fetch.py`, at the revision the pilot used
  (73175eb7).
- The teachers through `label/teachers.py`: the two GigaAM-v3 files and the Hebrew Parakeet
  in `~/.openramble/voice/teachers` and `~/.openramble/hebrew/model`, and ivrit.ai's
  Whisper in `$HF_HOME`.
- The Russian board through `boards/fetch_ru.py --limit 600` in
  `~/.openramble/voice/boards/ru`, the same 600 clips per set the board was measured on.
  That script converts audio with `afconvert`, which only macOS has, so on the server the
  board arrives from the Mac with `train/server/send_sets.py`, as before.

Each folder keeps the layout that `data/build.py` reads:

| Source | Folder under `$DATA_ROOT` | Builder |
|---|---|---|
| yodas-granary-* | `yodas-granary/data/<shard>/{asr_only,ast}/NNNNNNNN.parquet` | `yodas-granary --parquet ...` |
| librispeech | `librispeech/LibriSpeech/<split>/...` | `librispeech --root $DATA_ROOT/librispeech` |
| librispeech-pc | `librispeech/LibriSpeech-PC/<split>.json` | its `--pc-manifest` |
| sova | `sova/RuDevices`, `sova/RuAudiobooksDevices` | `sova --root ...` |
| commonvoice | `commonvoice/cv-corpus-27.0-2026-09-11/<locale>/` | `commonvoice --root ...` |
| ivrit-crowd-*, ivrit-eval | `ivrit/<dataset>/data/*.parquet` | `ivrit --parquet ...` |
| peoples-speech, ami | the repository's own parquet layout | none yet |
| icsi | `icsi/audio/<meeting>.interaction.wav`, `icsi/annotations/` | none yet |
| ruls | `ruls/{train,dev,test}/manifest.json` and `audio/` | none yet |
| ivrit-knesset-plenums | `ivrit/knesset-plenums/<session>/audio.m4a` and transcripts | none yet |
| musan, rirs-noises, fsd50k, but-reverb | as each archive unpacks | `corrupt.py` reads any folder of audio |
| realman-noise | `places/realman/<split>/ma_noise/<Scene>/<recording>_CH0.flac` | place noise, see below |
| eigenscape | `places/eigenscape/<Class>/<Class>.<n>-<piece>.flac` | place noise, see below |
| fsd50k, its crowd clips | `places/fsd50k-crowd/<clip>.wav`, links to the clips in `fsd50k/` | place noise, see below |
| dipco | `far/dipco/Dipco/audio/{dev,eval}/S<nn>_U<nn>.CH1.wav`, `far/dipco/Dipco/transcriptions/` | far voices, see below |
| notsofar | `far/notsofar/benchmark-datasets/<set>/MTG/MTG_<n>/<device>/ch0.wav` | far voices, see below |
| icsi-far | `far/icsi/<meeting>.chan<c>.flac` | far voices, see below |
| fleurs-train | `fleurs/data/<lang>/train.tsv` and `fleurs/data/<lang>/audio/train/<id>.wav` (see below) | none yet |
| leaderboard, fleurs | each repository's own layout; FLEURS test unpacks to `fleurs/data/<lang>/audio/test/` | none yet |
| svq | `svq/2.0.0/utts_<locale>_<condition>.parquet` | `boards/svq.py build` |
| ears-whispered | `ears/<speaker>/*.wav`, `ears/transcripts.json` | `boards/whispered.py build` |
| models | `models/<org>/<name>/` | |

A FLEURS train builder reads, for each of the 25 languages, `train.tsv`: no header, seven
columns (id, file name, raw transcription, normalized transcription, characters, num_samples,
gender), with the audio at `audio/train/<file name>`, 16 kHz 32-bit float WAV. The raw
transcription keeps case and punctuation. FLEURS test lies beside it in `audio/test/` and is
the scorecard's, so a builder must read `train` only and never glob the language folder.

## Place noise and far voices

The crowd trial ([CROWD.md](../../CROWD.md)) mixes two things under the speaker: the sound of a
place, and other people talking farther away. Each has its own folders.

**Place noise, the trainer's `noise_dir`.** `data/corrupt.py` takes one folder, uses every audio
file under it, and reads the chosen file whole. The three new sets land under one folder, so
`"noise_dir": "$DATA_ROOT/places"` uses all of them:

| Folder | What is in it | Hours |
|---|---|---:|
| `places/realman` | RealMAN's noise in 31 scenes: cafeterias, a market, a shopping mall, streets, a park, offices, classrooms, living rooms, a bus, a subway, two cars and others. Microphone 0 of the 32, in 48 kHz FLAC files of 60 seconds | 144.4 |
| `places/eigenscape` | EigenScape's 64 recordings in eight kinds of place, the omnidirectional channel as 16 kHz mono FLAC in pieces of 60 seconds | 10.7 |
| `places/fsd50k-crowd` | FSD50K's crowd clips under CC0 and CC BY: 1,273 clips labelled Human_group_actions (Crowd, Chatter, Cheering, Applause) or Conversation. `clips.json` there has each clip's labels, license and uploader | not known before the download |

MUSAN's noise is at `musan/noise` (929 files, about 6 hours), outside `places`. The trials set
`"noise_dir": "$DATA_ROOT/musan"` today, which also holds MUSAN's music and speech. Using MUSAN's
noise together with `places` needs corrupt.py to take a list of folders. It takes one now, and the
same holds for `voice_dir` and MUSAN's speech.

**Far voices, the trainer's `voice_dir`.** These are recordings of people talking at a distance
from the microphone, in a real room. `data/corrupt.py` takes the far pool as one folder,
`voice_dir`, and as manifests, `voice_manifest`. It takes a window of a file with an offset and a
length, so the whole sessions here, 6 to 103 minutes long, are read cheaply. The three new sets
land under one folder, so `"voice_dir": "$DATA_ROOT/far"` uses all of them. AMI's distant
microphone is inside parquet files and comes in through `voice_manifest`, once a builder has
exported it. MUSAN's speech is at `musan/speech`, outside `far`. Do not put any of these in
`noise_dir`, which reads a file whole.

| Folder | What is in it | Hours of recordings | Hours of distinct speech |
|---|---|---:|---:|
| `ami/sdm/train-*.parquet` | AMI's one distant microphone, cut into utterances inside parquet files, so a builder has to export them. The hours are the train files. Leave out the test files, because the leaderboard tests on the same meetings | 80.1 | 80.1 |
| `far/icsi/<meeting>.chan<c>.flac` | one table microphone of each of the 75 ICSI meetings, 16 kHz | 71.7 | 71.7 |
| `far/dipco/Dipco/audio/{dev,eval}/S<nn>_U<nn>.CH1.wav` | ten dinner sessions of four people, each heard by five devices around the room, microphone 1 of each, 16 kHz. Music plays in the room from a marked time in every session, and `Dipco/README.md` lists the times | 26.7 | 5.3 |
| `far/notsofar/benchmark-datasets/{train_set/240825.1_train,dev_set/240825.1_dev1}/MTG/MTG_<n>/<device>/ch0.wav` | 108 meetings of 6 to 8 minutes with 4 to 8 people, each heard by 6 to 8 devices, one channel of each, 16 kHz | 87.1 | 11.1 |
| `musan/speech` | read books in 12 languages and US government hearings, recorded close to the microphone. It becomes a far voice only when it is played through a room response | 60.4 | 60.4 |

The four recorded sets are 266 hours of recordings and 168 hours of distinct speech. The
transcripts of DiPCo and NOTSOFAR-1 are kept beside the audio. They are not needed to mix a voice
under the speaker, and they let a test count which background words reached the output.

## How it pins and checks

A Hugging Face file is pinned by the repository's revision, which `sources.py` names, and
checked against the sha256 that the tree API reports. A small file that is not stored in
LFS is checked against git's own blob hash. A gated dataset shows its sha256 only to a
token whose account accepted its terms. `plan` and `get` fill those in once `HF_TOKEN` is
set, and refuse to download before. All are filled now except `crowd-recital-whisper-training`,
whose terms are not accepted yet: its files answer 403. Accept them on its page (`manual`
lists it) and run `plan` again.

A URL file is pinned by its URL and the size its server states for the file's own bytes
(`Accept-Encoding: identity`, because a server may otherwise count a compressed copy). Its sha256 is written to
the lock the first time it is downloaded and checked every time after. Some sources state a
checksum of their own, and those are checked from the first download: Zenodo's md5 for
FSD50K, Yandex Disk's sha256 for SOVA, and Common Voice's sha256 from its release notes.
After a run on the server, copy `lock.json` back and commit it, so the URL checksums are kept.

A download resumes from its `.part` file, rotates through the mirrors, and retries eight
times with growing waits; a server that says it is busy is waited for. A checked file is
noted in `$DATA_ROOT/.fetch/done.jsonl` with its size and time, so a second run does nothing
and takes no time. Archives are unpacked where the builders look and then deleted; the size
of every unpacked file is kept in `$DATA_ROOT/.fetch/unpacked/`, so `verify` checks those too.
FSD50K's audio comes only in large split zips, so its filter runs after unpacking: every
clip whose license is not CC0 or CC BY is deleted, and `fsd50k/kept_clips.json` keeps each
remaining clip's license and uploader for the attribution. Joining the split zip needs `zip`
(`sudo apt-get install zip`).

Some sources keep only part of what they download. A source with `keep` unpacks only the
archive members whose name matches it: microphone 0 of RealMAN's 32, microphone 1 of each DiPCo
device, the whispered files of an EARS speaker. An archive in which nothing matches is left in
place and reported, so a wrong pattern costs no second download. Three steps run after
unpacking:

- RealMAN's archives are RAR, which Python cannot read, so `bsdtar` unpacks them
  (`sudo apt-get install libarchive-tools`; macOS has it).
- ICSI's channel files are NIST Sphere with Shorten compression, which soundfile cannot read.
  `ffmpeg` writes the same samples as FLAC and the Sphere file is deleted
  (`sudo apt-get install ffmpeg`).
- EigenScape's recordings are ten minutes of four channels. Channel 0 is written as 16 kHz mono
  FLAC in pieces of 60 seconds, and the four-channel file is deleted.

Each is noted the way an unpacked archive is, so a second `get` fetches nothing and `verify`
checks the files that stayed. A Zenodo source can name the files it wants with `only`; the
record's other files are not pinned.

Two runs at once are safe when they fetch different sources. Never run the same source
twice at once.

## How files are chosen

A source with a target in hours (each YODAS-Granary language, People's Speech and the
Knesset plenums) is listed whole and put in an order whose every beginning is spread out:
across shards in proportion to their size, and inside a shard at file numbers 0, n/2, n/4,
3n/4 and so on, never the first files of one shard. The shortest beginning with the target
hours is written to the lock. Hours come from the file size and a rate measured on real files
(`sources.py` gives each). A larger target only adds files to the end, so `--hours` on `get`
takes a smaller sample of the same spread.

The defaults are 80 hours for each replay language, 4,700 for English, 8,000 for Russian,
1,500 for People's Speech, and 5,650 for the Knesset plenums, so that Hebrew comes to about
6,000 hours with the two crowd sets.

## The plan

`plan` on 30 November 2026:

```
source                       use       hours  files        GB   GB FLAC  license
yodas-granary-bg             train        19     22       2.1       1.2  CC-BY-3.0
yodas-granary-cs             train        70     48       8.0       4.5  CC-BY-3.0
yodas-granary-da             train        17     12       2.0       1.1  CC-BY-3.0
yodas-granary-de             train        83     32       9.4       5.3  CC-BY-3.0
yodas-granary-el             train        15     36       1.7       0.9  CC-BY-3.0
yodas-granary-en             train     4,701    889     534.6     300.0  CC-BY-3.0
yodas-granary-es             train        80     28       9.1       5.1  CC-BY-3.0
yodas-granary-et             train         8      4       1.0       0.5  CC-BY-3.0
yodas-granary-fi             train        85     28       9.7       5.4  CC-BY-3.0
yodas-granary-fr             train        82     30       9.3       5.2  CC-BY-3.0
yodas-granary-hr             train        10     10       1.1       0.6  CC-BY-3.0
yodas-granary-hu             train        83     36       9.4       5.3  CC-BY-3.0
yodas-granary-it             train        82     30       9.3       5.2  CC-BY-3.0
yodas-granary-lt             train         6      8       0.6       0.4  CC-BY-3.0
yodas-granary-lv             train         1      4       0.1       0.0  CC-BY-3.0
yodas-granary-nl             train        81     36       9.2       5.2  CC-BY-3.0
yodas-granary-pl             train        81     32       9.2       5.2  CC-BY-3.0
yodas-granary-pt             train        82     24       9.3       5.2  CC-BY-3.0
yodas-granary-ro             train        39     36       4.4       2.5  CC-BY-3.0
yodas-granary-ru             train     8,002   3348     909.8     510.5  CC-BY-3.0
yodas-granary-sk             train         9     12       1.0       0.6  CC-BY-3.0
yodas-granary-sv             train        83     30       9.4       5.3  CC-BY-3.0
yodas-granary-uk             train        84     32       9.6       5.4  CC-BY-3.0
librispeech                  train       961      3      60.0      60.0  CC-BY-4.0
librispeech-pc               train         0      1       0.0       0.0  CC-BY-4.0
peoples-speech               train     1,503    209     101.7     101.7  CC-BY (2.0 to 4.0 per item)
ami                          train       196     88      29.0      12.5  CC-BY-4.0
icsi                         train        72     77       8.3       4.6  CC-BY-4.0
fleurs-train                 train       220     50      38.6      14.1  CC-BY-4.0
ruls                         train        98      1       9.1       6.3  public domain in the USA
sova                         train       399      2      43.7      25.5  CC-BY-4.0
commonvoice                  train     4,096      3     102.2     102.2  CC0-1.0 and the Mozilla Data Collective terms
ivrit-crowd-transcribe-v5    train       234     51      20.0      20.0  ivrit.ai license
ivrit-crowd-recital          train        50     10       2.4       2.4  ivrit.ai license
ivrit-knesset-plenums        train     5,657   6777     288.3     288.3  ivrit.ai license
musan                        noise       109      1      11.1      11.1  CC-BY-4.0
rirs-noises                  noise         -      1       1.3       1.3  Apache-2.0
fsd50k                       noise        92     11      24.7      24.7  CC0-1.0 and CC-BY clips only
but-reverb                   noise         -      1       9.3       9.3  CC-BY-4.0
realman-noise                noise       144     52     478.6      15.0  CC-BY-4.0
eigenscape                   noise        11      2      12.6       0.6  CC-BY-4.0
dipco                        noise        27      1      13.4       3.1  CDLA-Permissive-1.0
notsofar                     noise        87   1168      10.1       5.6  CC-BY-4.0
icsi-far                     noise        72     75       3.2       3.2  CC-BY-4.0
leaderboard                  test        249    450      29.0      29.0  mixed, test only
fleurs                       test         67     52      11.9       4.3  CC-BY-4.0
ivrit-eval                   test          3      5       0.1       0.1  ivrit.ai license
ru-board                     test          ?      5       2.3       2.3  mixed, test only
svq                          test         55     26       5.6       5.6  CC-BY-4.0
ears-whispered               test          ?     11       5.8       0.6  CC-BY-NC-4.0, test only
parakeet-ultra               model         -      4       1.3       1.3  CC-BY-4.0
thewhisper-large-v3-turbo    model         -     11       3.2       3.2  CC-BY-4.0
fluid-speech-pro             model         -      3       2.5       2.5  CC-BY-4.0
canary-1b-v2                 model         -      2       6.4       6.4  CC-BY-4.0
teachers                     model         -     13       9.1       9.1  MIT, Apache-2.0 and the Hebrew model's own

total train                           27,288  12039    2272.7    1518.1
total test                               373    549      54.7      41.8
total noise                              541   1312     564.3      73.8
total model                                -     33      22.5      22.5
total all                             28,203  13933    2914.1    1656.2

As downloaded: 2.91 TB. With the plain 16-bit audio as FLAC: 1.66 TB.
Unpacking needs room for the largest archive once more: 95 GB.
realman-noise, eigenscape, dipco, ears-whispered: only part of each archive is unpacked, and GB FLAC is what stays on disk.
Hours: '?' is not known without a token or a download; '-' is not speech.
```

## The disk

About 19,900 of these hours are only there to be labelled by our teachers, and their audio can
go once a batch is labelled:

| Labelled, then pruned | Hours | GB as downloaded |
|---|---:|---:|
| yodas-granary-ru | 8,002 | 910 |
| yodas-granary-en | 4,701 | 535 |
| peoples-speech | 1,503 | 102 |
| ivrit-knesset-plenums | 5,657 | 288 |
| **together** | **19,863** | **1,834** |

Four sources keep only part of what they download, and the rest goes when each archive is
unpacked:

| Part kept | GB downloaded | GB that stay |
|---|---:|---:|
| realman-noise, microphone 0 of 32 | 479 | 15 |
| dipco, one microphone of each far device | 13 | 3 |
| eigenscape, one channel in 16 kHz pieces | 13 | 1 |
| ears-whispered, the whispered and regular files | 6 | 1 |
| **together** | **510** | **19** |

Everything else stays whole: 569 GB as downloaded (training data with human transcripts,
FLEURS train, test sets, noise, far voices, models). With the 19 GB above that is 589 GB, and
about 604 GB unpacked because FLEURS is 32-bit. The crowd sources and SVQ are 38 GB of it.

Keeping the agreeing half of the labelled hours as FLAC takes 9,932 hours at 63.8 MB an hour,
**634 GB**. The kept share measured so far is higher, on clean test speech: Russian's label rule
kept 72% of the board's 2,400 clips (55% to 87% a set, `label/results/rule-ru.json`), and the
Hebrew check kept 87% of FLEURS (`label/results/agree-he-fleurs.json`). YouTube and parliament
speech will keep less, and TRAINING.md trains on the best 3,000 to 4,000 Russian hours. At the
measured shares for Russian and Hebrew, and half of the English, the kept FLAC would be about
880 GB.

A batch in flight is its download plus the clips `data.build` exports for the teachers: for
1,000 hours of YODAS-Granary that is 114 GB and 114 GB again. Add 95 GB to unpack the largest
archive (Common Voice English) and 150 GB for labels, manifests, checkpoints and logs.

| How it runs | Peak | Disk to rent |
|---|---:|---:|
| Batch by batch: download 1,000 hours, label them, prune, repeat | 604 + 634 + 227 + 95 + 150 = **1.7 TB** (1.96 TB at the measured shares) | **2 TB**, with almost nothing spare at the measured shares |
| Everything downloaded first, then labelled | 2,423 + 15 + 95 + 227 + 150 = **2.9 TB** | **3 TB** |

The second row counts RealMAN and the three other part-kept sources at what stays, because
`get all` fetches and unpacks them before the training data. RealMAN alone needs 479 GB free
while it arrives. At the measured shares the batch-by-batch run leaves about 45 GB of a 2 TB
disk free. English went from 2,500 to 4,700 hours since the first plan, which added 70 GB of
kept FLAC, and the crowd sources and SVQ added 38 GB. Batches of 500 hours lower the
batch-by-batch peak by 115 GB. Converting the whole sets'
plain 16-bit audio to FLAC saves about 135 GB more.

## Pruning a labelled batch

```
$TRAIN_PY fetch/fetch.py get yodas-granary-ru --hours 1000          # the lock's first 1,000 hours
$TRAIN_PY -m data.build yodas-granary --parquet $DATA_ROOT/yodas-granary/data/ru*/*/*.parquet \
    --export-dir $TRAIN_ROOT/audio --out $M/ru-batch
# label_ru.py and merge_ru.py on that manifest write train.jsonl, the clips to keep
$TRAIN_PY fetch/fetch.py prune yodas-granary-ru --labelled $M/ru-batch --keep $L/train.jsonl --dry-run
$TRAIN_PY fetch/fetch.py prune yodas-granary-ru --labelled $M/ru-batch --keep $L/train.jsonl
$TRAIN_PY fetch/fetch.py get yodas-granary-ru --hours 2000          # the next batch; pruned files count as done
```

`prune` writes every kept clip as 16 kHz FLAC under `$DATA_ROOT/kept/<source>/` (16-bit audio
is copied sample for sample) and lists them in `train.flac.jsonl`, the training manifest, with
the teachers' text. Then it deletes every file the labelled manifest names (the exports) and
every downloaded file the batch covers: a parquet whose clip ids were all labelled, or a
recording the manifest names, directly or as a converted copy beside it with the same name.
Those downloads are noted as pruned, so `get` never fetches them again and `verify` counts them
apart. It never edits lock.json, and it refuses, before writing anything, a row marked
`use: test`, a source that is not training data, or any path in a test set, the Russian board,
a private recording, or outside `$DATA_ROOT` and `$TRAIN_ROOT`. Knesset sessions are M4A, which
soundfile cannot read, so their builder must convert each `audio.m4a` to `audio.wav` beside it
first; prune then removes both.

## What differs from the brief

- **YODAS-Granary keeps most of its non-English hours in `ast/`, not `asr_only/`.** Each
  shard has both folders with the same file numbers: the same videos cut into utterances
  without and with an English translation. Both hold the transcript in `text`. Russian has
  about 1,700 hours in `asr_only/` and 18,500 in `ast/`, so the 8,000 hours can only come
  from both. `sources.py` uses both folders (English has only `asr_only/`), and a file number
  is taken in both folders together, because those are the same videos.
- **Ten replay languages have less than 80 hours in YODAS-Granary**, so all of theirs is
  taken: Bulgarian 19, Czech 70, Danish 17, Greek 15, Estonian 8, Croatian 10,
  Lithuanian 6, Latvian 1, Romanian 39, Slovak 9. There are no Maltese or Slovenian shards,
  so YODAS-Granary covers 23 of Parakeet's 25 languages, English and Russian included.
- **The shards are uneven.** A folder holds at most 500 files; `ru000/asr_only` holds 171
  hours and `en000/asr_only` about 2,400.
- **People's Speech `clean` train is about 5,800 hours**, not the 8,593 the license notes
  give: 1,501,271 rows of 13.9 seconds on average.
- **ivrit.ai crowd-transcribe-v5 is about 234 hours**, not 300: its test split is 30.3 hours
  in 2.59 GB. Its text column is `sentence`, and the eval sets' is `text`; the `ivrit`
  builder's default, `transcript`, fits none of them, so pass `--text-column`. The Knesset
  selection's 5,657 estimated hours are 5,641 by the set's own manifest.
- **The leaderboard's test sets are not gated**, checked with the token as well; they
  downloaded without one.
- **`hf-audio/esb-datasets-test-only-sorted` now redirects to `hf-audio/open-asr-leaderboard`**,
  which is not gated. Its `tedlium` config has no files at this revision. The leaderboard's
  default sets also use `ArtificialAnalysis/Earnings22-Cleaned-AA-chunked` and
  `VoiceArena/MonsoonASR-Open-ASR-leaderboard-en-IN`, so those are fetched too.
- **ICSI needs no form.** The download page's chooser only builds a list of plain links;
  the headset mix of each meeting is at `groups.inf.ed.ac.uk/ami/ICSIsignals/NXT/`, the
  link lhotse's ICSI recipe uses. Its server sent about 70 KB a second to this Mac, so the
  8.3 GB could take more than a day.
- **The SOVA archive for RuAudiobooksDevices is named `RuDevicesAudiobooks.tar`** on Yandex
  Disk. It unpacks to `sova/RuAudiobooksDevices`.
- **`boards/fetch_ru.py` reads the parquet conversion branch, not a revision.** Its files are
  pinned here by that branch's commit and checked by sha256; SOVA's test split sits there
  under `default/partial-test/`.
- **No builder yet** for People's Speech, AMI, ICSI, Russian LibriSpeech, the Knesset
  plenums (session folders of `audio.m4a` and aligned transcripts, while the `ivrit` builder
  reads parquet), or the test sets other than FLEURS's Hebrew copy and the Russian board.

## What the crowd sources turned out to be

Read on 30 November 2026, when the sources of [CROWD.md](../../CROWD.md) were pinned.

- **RealMAN's noise is 479 GB to download for 144.4 hours.** Every recording is stored once per
  microphone, 32 times, and each scene of each split is one RAR. Only microphone 0 is unpacked.
  `get` downloads a source's archives before it unpacks any, so RealMAN needs 479 GB free while
  it arrives. `get all` fetches noise before the training data, when the disk is still empty.
- **EigenScape is taken from its own Lite zip, all 64 recordings, one channel.** The full set is
  126 GB of 25-channel audio. The Lite zip in the same record is 12.6 GB and holds the same 64
  recordings in four channels. Channel 0 of first-order Ambisonics is the omnidirectional one,
  which is what a single microphone at that spot would hear, so nothing we can use is lost.
  All eight kinds of place are kept, because the zip comes whole either way.
- **NOTSOFAR-1's open release has 237 recorded meetings, not 315**, and they are on Hugging Face
  (`microsoft/NOTSOFAR`), not behind the challenge's Azure links. The repository's README asks
  for a token, and the files downloaded without one. Train (72 meetings) and dev (36) are
  pinned, and the two evaluation sets (129 meetings) are left as a test. The array
  `mc_rockfall_1` is left out, because its own README calls it suspected of being faulty.
- **DiPCo is one archive of 13.4 GB**, so it cannot be sampled. Its ten sessions are 5.33 hours,
  and music plays in the room for part of each.
- **ICSI's distant microphones are separate files in an old format.** The `icsi` source holds the
  headset mix. The table microphones are `chan6`, `chan7`, `chanE` and `chanF` in 72 meetings,
  and each meeting's transcript says so in its preamble. One per meeting is pinned as `icsi-far`.
- **FSD50K has no Hubbub class.** Its crowd clips are the ones labelled Human_group_actions, which
  every Crowd, Chatter, Cheering and Applause clip carries, or Conversation: 591 under CC0 and
  682 under CC BY. Clapping is left out, because most of its clips are single hand claps.
- **The trainer's `noise_dir` is one folder, read whole file by whole file.** That is why the new
  place noise shares the parent `places/` and why EigenScape is cut into pieces.

## Tested on this Mac

About 1.3 GB was downloaded in all on 26 November, and 7.2 GB more on 30 November for the crowd
sources and test sets: 5.6 GB of SVQ and 1.5 GB for the rest. Each `get` below was run twice,
and the second run did nothing (`had`). `verify` passed on everything on disk, and it failed as it should after one
byte of a downloaded file was changed.

| Source | How it was tested |
|---|---|
| yodas-granary-ru | The sample `ru000/asr_only/00000000.parquet` put in place; `get --hours 0.1` checked it against the API's sha256 without downloading. |
| yodas-granary-lv | Two files downloaded (`asr_only` and `ast`, 63 MB). Both, with the Russian sample, went through `$TRAIN_PY -m data.build yodas-granary`: 393 and 277 rows, 0.40 and 0.55 hours. That builder reads `ast/` files too. |
| librispeech-pc | Downloaded, unpacked into `librispeech/LibriSpeech-PC/`, archive deleted, sha256 written to the lock. |
| icsi | `--hours 0.5`: both transcript zips unpacked and one meeting. The meeting's download was stopped and went on from 17 MB in its `.part` file. |
| fsd50k | `--hours 0`: the doc, ground truth and metadata zips, checked against Zenodo's md5 and unpacked. By that metadata 43,379 of 51,197 clips are CC0 or CC BY; the filter itself ran in a unit test. |
| fleurs | `--hours 1`: Bulgarian, 340 MB, unpacked to 658 WAV files, one per row of `test.tsv`. |
| leaderboard | `--hours 0.01`: the README and one AMI test file, 348 MB. |
| parakeet-ultra | Through `train/fetch.py`: the four files already in `$HF_HOME`, checked against the API. |
| teachers | `label/teachers.py` now also pins Qwen3-ASR-1.7B and Whisper large-v3-turbo as GGUF files, so the source followed it to twelve files, 8.6 GB, each sha256 checked against the API. All twelve are on this Mac and pass `verify`. |
| fleurs-train | Pinned for the 25 languages (219.7 hours, 38.6 GB; Maltese 9.9 and Slovenian 7.8 hours); every size confirmed by `--dry-run`. |
| fluid-speech-pro | `tokenizer.json` downloaded and checked against its git blob hash; it is not the same file as Ultra's. |
| prune | End to end on the two Latvian files: `data.build` exported 277 clips, every second one stood in for the teachers' choice, and `prune` kept 139 clips (0.3 hours) as FLAC in 19 MB, deleted the 279 other files (0.13 GB), and marked both downloads pruned. The FLAC manifest passes `data.manifest`'s row checks and every length matches its file; `get` afterwards did nothing; `prune fleurs` was refused. |
| ru-board | Through `boards/fetch_ru.py --limit 600`: its five parquet files match the conversion branch's sha256, and its `inputs.json` came out byte for byte the same. |
| commonvoice | `manual` printed; `get` says nothing is placed yet. |
| ivrit-eval | With the token: downloaded twice (92 MB), and `data.build ivrit --text-column text --use test` read eval-whatsapp: 54 rows, 1.18 hours. eval-d1 is 17 clips, 1.43 hours. |
| ivrit-crowd-transcribe-v5, ivrit-knesset-plenums | With the token: every sha256 pinned, every size confirmed by `--dry-run`. |
| ivrit-crowd-recital | Its files answer 403 to the token: the terms of `crowd-recital-whisper-training` are not accepted yet. |
| svq | All 26 files downloaded, 5.64 GB. The download was stopped once and went on from its three `.part` files. `verify` matched every file's sha256. `boards/svq.py build` read 28,004 English and 11,912 Russian clips, 36.3 and 19.1 hours. |
| realman-noise | `--only 'val_raw/ma_noise/Laundry\.rar\|scene_info'`: 360 MB. `bsdtar` unpacked the 7 files of microphone 0, each 60 seconds of 48 kHz FLAC, 11.4 MB together, which is the 7 minutes `scene_info.json` gives that scene. |
| icsi-far | `--only Bmr001`: 20 MB. `ffmpeg` wrote `Bmr001.chan6.flac`, 36 minutes 29 seconds at 16 kHz, the length its Sphere header gives. |
| notsofar | `--only 'train_set/240825.1_train/MTG/MTG_30830/'`: one meeting, 11 files, 96 MB, without a token. Eight devices, each a 16 kHz WAV of 6 minutes 2 seconds. |
| eigenscape | Both sizes confirmed by `--dry-run`. The 12.6 GB zip was not downloaded. One of its recordings, `ShoppingCentre.1.flac` (192 MB, 4 channels, 48 kHz, 10 minutes), was read out of the zip with range requests and passed its CRC-32. Zipped again in a scratch folder, it went through the same unpacking and `eigenscape-mono` step: 10 pieces of 60 seconds at 16 kHz, 9.4 MB, and `verify` passed. |
| dipco | Its size confirmed by `--dry-run`. The 13.4 GB archive was not downloaded. Its first 30 MB were, to read the member names the `keep` pattern has to match and the transcripts the 5.33 hours come from. Unpacking with `keep` runs in a unit test. |
| fsd50k, crowd clips | The class list and the counts come from the metadata already on disk. The linking step runs in a unit test, because the audio is not on this Mac. |
| ears-whispered | Every size confirmed by `--dry-run`. The ten zips, 5.81 GB, were not downloaded. `transcripts.json` came through `get --only transcripts`. The 200 files that `keep` selects, 120 whispered and 80 regular, were read out of the ten zips with range requests, 0.84 GB, and each passed its CRC-32. They lie where `get` would unpack them, and `boards/whispered.py build` read them: 28 and 18 minutes. Unpacking a zip with `keep` runs in a unit test. |

Asked every server for its size with `--dry-run`, downloading nothing: every file of every
YODAS-Granary language (4,346 files), People's Speech, AMI, FLEURS, the leaderboard, the
three other models, LibriSpeech, Russian LibriSpeech, SOVA, MUSAN, RIRS_NOISES,
FSD50K, BUT ReverbDB, the 75 ICSI meetings and, with the token, the 6,828 files of
crowd-transcribe-v5 and the Knesset plenums. Every one answered with the size in the lock.
Hugging Face answered 429 four times during the Knesset check; `fetch.py` waited and went on.

Not tested: the downloads of those large files themselves, the large ivrit.ai sets, Common Voice (Mik's account), unpacking a tar of SOVA's size or a split zip of
FSD50K's size (a split zip made here with `zip -s` was joined and unpacked in a unit test),
and the speed of any mirror from a server. From this Mac the OpenSLR, Edinburgh and Zenodo
servers sent 50 to 100 KB a second and Hugging Face about 2 MB a second. At the slow rate
LibriSpeech alone would take days; OpenSLR's fourth mirror forwards it to a copy on Hugging
Face, which sent 520 KB a second. Measure the mirrors in the first paid hour.

Unit tests for selection, checking, resuming, unpacking, `keep` and `--only`, the FSD50K filter and
crowd links, the EigenScape and Sphere steps, and prune (26, all pass):

```
uv run --project $TRAIN_ROOT/env --no-sync --with pytest python -m pytest fetch/tests -q -p no:cacheprovider
```
