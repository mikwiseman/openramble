"""Every source the training needs: where it comes from, the exact version, and what it is for.

fetch.py pins each source into lock.json (its file list, sizes and checksums) and then
downloads exactly the files the lock names. A source here is plain data:

    name      what `get` takes
    use       train, test, noise or model (noise is everything mixed under the speech: place noise,
              rooms, and other people's voices)
    license   as notes/data-licenses.md read it
    folder    where it lands under $DATA_ROOT; each folder is the layout data/build.py reads
    kind      hf (Hugging Face, pinned by revision), url (pinned by URL and size), zenodo,
              manual (Mik downloads it), or one of the scripts this program already has:
              ultra (train/fetch.py), teachers (label/teachers.py), ru-board (boards/fetch_ru.py)

Hours come from a rate in MB per hour of audio (mb_per_hour) or from a total (hours), both
measured on 25 and 26 November 2026 as the comments say. `pcm` marks audio stored as plain
16-bit samples, which FLAC stores in 63.8 MB per hour (measured on the YODAS-Granary sample).
"""
from __future__ import annotations

# ---------------------------------------------------------------------------------------------
# Revisions. Each is the repository's commit on 25 November 2026 unless the brief fixed it.

YODAS = ("espnet/yodas-granary", "969944574ea3f37890beaf67ea651e160cfaf043")
PEOPLES = ("MLCommons/peoples_speech", "f10597c5d3d3a63f8b6827701297c3afdf178272")
AMI = ("edinburghcstr/ami", "46f28f2503e2ec48f8867a84eef356c70476beab")
FLEURS = ("google/fleurs", "70bb2e84b976b7e960aa89f1c648e09c59f894dd")
IVRIT = {
    "crowd-transcribe-v5": "6059c32f252bd79058975ffc3323d8c53d7427dc",
    "crowd-recital-whisper-training": "30fdb40391e60318f565ec6437bebadb6f56592b",
    "knesset-plenums": "2f2a77b73d505d5b0b8f75e9c1ef6ddb887372ee",
    "eval-d1": "7899b0427df2e1d722c043ac41211ac7da15c737",
    "eval-whatsapp": "1267f61b95b2ecda9368cd620befbdaf8ad60bd8",
}
# hf-audio/esb-datasets-test-only-sorted now redirects to hf-audio/open-asr-leaderboard (not
# gated). The leaderboard's default sets also use two repositories outside it.
LEADERBOARD = [
    ("hf-audio/open-asr-leaderboard", "de79e57adf9983993bcc72586d7313460825f5eb"),
    ("ArtificialAnalysis/Earnings22-Cleaned-AA-chunked", "27f7d0056d593231974a752ce03c1e965da69b3f"),
    ("VoiceArena/MonsoonASR-Open-ASR-leaderboard-en-IN", "bc1da7b42ef6e2853123c97bf6d22067e4802d11"),
]
# The Russian board's test splits as boards/fetch_ru.py downloads them: the files of each
# repository's parquet conversion branch (refs/convert/parquet) at this commit.
RU_BOARD_CLIPS = 600       # clips per set, chosen by fetch_ru.py's fixed seed: the board TRAINING.md measured
RU_BOARD = {
    "ruls": "e4e1d861584a9c0c055acb5ffd43a5dee418a304",
    "golos_farfield": "49e78e61175ea78264c8078aa151ed743b1d4e13",
    "golos_crowd": "c534260970a8b77054552c528ebd23943f4019de",
    "sova_devices": "37a4864d2bc9e5cbd40e5326f5414251412f1ae9",
}

# ---------------------------------------------------------------------------------------------
# Targets in hours. The brief's defaults.

REPLAY_HOURS = 80          # each replay language
ENGLISH_HOURS = 4700       # YODAS-Granary English, relabelled by our teachers; about half is kept (label/results/yield-en.json)
RUSSIAN_HOURS = 8000       # YODAS-Granary Russian, relabelled by our teachers
PEOPLES_HOURS = 1500
# Hebrew is labelled up to about 6,000 hours: crowd-transcribe-v5 (about 234) and crowd-recital
# (about 50) whole, and the Knesset plenums for most of the rest.
KNESSET_HOURS = 5650

# ---------------------------------------------------------------------------------------------
# Rates. MB is 10^6 bytes.

YODAS_MB_PER_HOUR = 113.7       # the sample ru000/asr_only/00000000.parquet: 46.0 MB, 393 clips, 0.4048 h
                                # (bg000/ast/00000000.parquet: 124.0 MB, 492 clips, 115.1 MB per hour)
FLAC_MB_PER_HOUR = 63.8         # the same 393 clips written as 16-bit FLAC: 25.8 MB
PCM_MB_PER_HOUR = 115.2         # 16 kHz, 16-bit, one channel, as WAV

# OpenSLR's own mirrors. On 1 December they gave 0.2 to 1.4 MB/s, from this Mac and from the
# rented card alike, so MUSAN took 2.1 hours of a 4 hour rental. Where Hugging Face holds the same
# archive, that copy comes first: its size equals OpenSLR's, and its sha256 is checked. LibriSpeech's
# sha256s are the ones torchaudio publishes for OpenSLR's files; MUSAN's and the room set's were
# uploaded twice by different people with the same sha256.
OPENSLR = ["https://www.openslr.org/resources", "https://openslr.elda.org/resources",
           "https://openslr.trmal.net/resources", "https://openslr.magicdatatech.com/resources"]


def openslr(path: str) -> list[str]:
    """The same OpenSLR file on four mirrors, tried in order."""
    return [f"{mirror}/{path}" for mirror in OPENSLR]


def hf_copy(repo: str, revision: str, name: str) -> str:
    """One file of a Hugging Face dataset at a fixed revision."""
    return f"https://huggingface.co/datasets/{repo}/resolve/{revision}/{name}"


LIBRISPEECH = "k2-fsa/LibriSpeech", "2dd4206a992cd7a475e1ce2e82b708b014319152"
LIBRISPEECH_SHA256 = {
    "train-clean-100": "d4ddd1d5a6ab303066f14971d768ee43278a5f2a0aa43dc716b0e64ecbbbf6e2",
    "train-clean-360": "146a56496217e96c14334a160df97fffedd6e0a04e66b9c5af0d40be3c792ecf",
    "train-other-500": "ddb22f27f96ec163645d53215559df6aa36515f26e01dd70798188350adcb6d2"}


def shards(language: str, *numbers: str) -> list[str]:
    """shards("de", "000", "100-102") -> de000 de100 de101 de102."""
    out = []
    for number in numbers:
        first, _, last = number.partition("-")
        out += [f"{language}{n:03d}" for n in range(int(first), int(last or first) + 1)]
    return out


YODAS_SHARDS = {
    "bg": shards("bg", "000"), "cs": shards("cs", "000"), "da": shards("da", "000"),
    "de": shards("de", "000", "100-102"), "el": shards("el", "000"),
    "en": shards("en", "000-007", "100-129"), "es": shards("es", "000", "100-108"),
    "et": shards("et", "000"), "fi": shards("fi", "000"), "fr": shards("fr", "000", "100-103"),
    "hr": shards("hr", "000"), "hu": shards("hu", "000"), "it": shards("it", "000", "100-101"),
    "lt": shards("lt", "000"), "lv": shards("lv", "000"), "nl": shards("nl", "000", "100"),
    "pl": shards("pl", "000"), "pt": shards("pt", "000", "100-103"), "ro": shards("ro", "000"),
    "ru": shards("ru", "000-001", "100-106"), "sk": shards("sk", "000"), "sv": shards("sv", "000"),
    "uk": shards("uk", "000", "100"),
}

# FLEURS test: the 25 languages of Parakeet v3 and Hebrew. FLEURS train: the 25 languages.
FLEURS_LANGUAGES = ("bg_bg cs_cz da_dk de_de el_gr en_us es_419 et_ee fi_fi fr_fr hr_hr hu_hu it_it "
                    "lt_lt lv_lv mt_mt nl_nl pl_pl pt_br ro_ro ru_ru sk_sk sl_si sv_se uk_ua he_il").split()
FLEURS_V3_LANGUAGES = [lang for lang in FLEURS_LANGUAGES if lang != "he_il"]

# Common Voice Scripted Speech 27.0: size and sha256 of each locale's archive, as Common Voice
# publishes them in github.com/common-voice/cv-dataset at commit c24d6bb5,
# datasets/scripted-speech/cv-corpus-27.0-2026-09-11.json. Hours are all clips, validated or not.
CV_RELEASE = "cv-corpus-27.0-2026-09-11"
CV_LOCALES = {
    "ru": (7093766588, "3f269caf4757a7837048153067ca84e29c53fd5dee9394a55e6ecc92afb6055a", 293.15, "Russian"),
    "en": (94956262763, "2fbc16e9811e0a727c7fde5c71158a9295a2aa5e26f9ec21b305f0a8368a10c7", 3795.9, "English"),
    "he": (150764700, "ec19b11368b34cd39ad10a6b778d721260e2a875d30f0c64b1ce27c055e6b570", 7.21, "Hebrew"),
}
CV_PAGE = "https://mozilladatacollective.com/organization/cmfh0j9o10006ns07jq45h7xk"

SOVA_DISK = "https://disk.yandex.ru/d/jz3k7pnzTpnTgw"   # the link in github.com/sovaai/sova-dataset's README


def hf(repo, revision, folder, include=("**",), exclude=(), paths=("",), kind="dataset"):
    """One Hugging Face repository at one revision. Files listed under `paths` whose path matches
    a glob of `include` and none of `exclude` (* stays in one folder, ** crosses folders) land in
    $DATA_ROOT/<folder>/<path in the repo>."""
    return {"repo": repo, "revision": revision, "type": kind, "folder": folder, "include": list(include),
            "exclude": list(exclude), "paths": list(paths)}


SOURCES: list[dict] = []


def add(name, use, license, about, kind, **spec):
    SOURCES.append({"name": name, "use": use, "license": license, "about": about, "kind": kind, **spec})


# --- Replay in 23 languages, and English and Russian to relabel -------------------------------

# Each shard has asr_only/ and, except in English, ast/: the same videos cut into utterances
# without and with an English translation. Both hold the transcript in `text`, and ast/ holds
# most of the hours (Russian: about 1,700 in asr_only/ and 18,500 in ast/), so both are used. A
# unit is one file number of a shard in both folders, because those are the same videos.
for language, names in YODAS_SHARDS.items():
    target = {"en": ENGLISH_HOURS, "ru": RUSSIAN_HOURS}.get(language, REPLAY_HOURS)
    about = ("YouTube speech to relabel with our teachers" if language in ("en", "ru")
             else "replay with Granary's labels")
    folders = ["asr_only"] if language == "en" else ["asr_only", "ast"]
    add(f"yodas-granary-{language}", "train", "CC-BY-3.0", about, "hf",
        parts=[hf(*YODAS, "yodas-granary", include=["data/*/*/*.parquet"],
                  paths=[f"data/{s}/{folder}" for s in names for folder in folders])],
        select={"hours": target, "group": r"^data/(\w+)/", "unit": r"^data/(\w+)/\w+/(\d+)\.parquet$"},
        mb_per_hour=YODAS_MB_PER_HOUR, pcm=True)

# --- English ----------------------------------------------------------------------------------

add("librispeech", "train", "CC-BY-4.0", "read English, OpenSLR 12", "url",
    files=[{"name": f"{split}.tar.gz", "sha256": LIBRISPEECH_SHA256[split], "hours": hours,
            "urls": [hf_copy(*LIBRISPEECH, f"{split}.tar.gz"), *openslr(f"12/{split}.tar.gz")]}
           for split, hours in (("train-clean-100", 100.6), ("train-clean-360", 363.6), ("train-other-500", 496.7))],
    folder="librispeech", unpack=True)
add("librispeech-pc", "train", "CC-BY-4.0", "LibriSpeech-PC punctuated manifests, OpenSLR 145", "url",
    files=[{"name": "manifests.tar.gz", "urls": openslr("145/manifests.tar.gz"), "unpack_to": "LibriSpeech-PC",
            "hours": 0}],
    folder="librispeech", unpack=True)
# People's Speech `clean` train: 1,501,271 rows (card) of 13.89 s on average (the dataset viewer's
# statistics on 20,548 rows), so 5,792 hours. One file read whole: 1,868 rows, 7.25 h, 473 MB.
add("peoples-speech", "train", "CC-BY (2.0 to 4.0 per item)", "conversation to relabel, the `clean` part", "hf",
    parts=[hf(*PEOPLES, "peoples-speech", include=["clean/train-*.parquet"], paths=["clean"])],
    select={"hours": PEOPLES_HOURS, "group": r"^(clean)/"}, hours=5792)
# AMI: the dataset viewer's mean length times the card's rows, per microphone and split.
add("ami", "train", "CC-BY-4.0", "meetings, headset (ihm) and one far microphone (sdm), all splits", "hf",
    parts=[hf(*AMI, "ami", include=["ihm/*.parquet", "sdm/*.parquet", "README.md"])],
    hours_by_prefix={"ami/ihm/train": 81.15, "ami/ihm/validation": 8.94, "ami/ihm/test": 8.68,
                     "ami/sdm/train": 80.05, "ami/sdm/validation": 8.94, "ami/sdm/test": 8.68}, pcm=True)
add("icsi", "train", "CC-BY-4.0", "ICSI meetings: the headset mix of each meeting, and the transcripts", "url",
    index={"url": "https://groups.inf.ed.ac.uk/ami/ICSIsignals/NXT/", "pattern": r'href="(B\w+\.interaction\.wav)"',
           "folder": "audio"},
    files=[{"name": name, "urls": [f"https://groups.inf.ed.ac.uk/ami/ICSICorpusAnnotations/{name}"],
            "unpack_to": "annotations"} for name in ("ICSI_core_NXT.zip", "ICSI_original_transcripts.zip")],
    folder="icsi", unpack=True, mb_per_hour=PCM_MB_PER_HOUR, pcm=True)

# FLEURS train fills the replay gaps: Maltese and Slovenian have no YODAS-Granary shard, and ten
# languages have under 80 hours there. Only the train split is pinned here; FLEURS's splits hold
# different sentences. The test split is the scorecard's and stays test only (the `fleurs` source
# below, use "test"); dev is not fetched. 219.7 hours in 38.64 GB, from the num_samples column of
# the 25 train.tsv files (read 26 Nov 2026), 5.9 to 11.8 hours a language.
add("fleurs-train", "train", "CC-BY-4.0", "FLEURS train in Parakeet v3's 25 languages, for replay", "hf",
    parts=[hf(*FLEURS, "fleurs", include=[f"data/{lang}/train.tsv", f"data/{lang}/audio/train.tar.gz"],
              paths=[f"data/{lang}"]) for lang in FLEURS_V3_LANGUAGES],
    unpack=True, hours=219.7, pcm=True)

# --- Russian ----------------------------------------------------------------------------------

add("ruls", "train", "public domain in the USA", "Russian LibriSpeech, OpenSLR 96", "url",
    files=[{"name": "ruls_data.tar.gz", "urls": openslr("96/ruls_data.tar.gz"), "hours": 98}],
    folder="ruls", unpack=True, pcm=True)
add("sova", "train", "CC-BY-4.0", "SOVA RuDevices and RuAudiobooksDevices", "url",
    files=[{"name": "RuDevices.tar", "yandex": [SOVA_DISK, "/RuDevices.tar"], "hours": 101,
            "unpack_to": "RuDevices"},
           {"name": "RuDevicesAudiobooks.tar", "yandex": [SOVA_DISK, "/RuDevicesAudiobooks.tar"], "hours": 298,
            "unpack_to": "RuAudiobooksDevices"}],
    folder="sova", unpack=True, pcm=True)
add("commonvoice", "train", "CC0-1.0 and the Mozilla Data Collective terms",
    "Common Voice Scripted Speech 27.0 in Russian, English and Hebrew", "manual",
    files=[{"name": f"{CV_RELEASE}-{locale}.tar.gz", "size": size, "sha256": sha, "hours": hours, "language": language}
           for locale, (size, sha, hours, language) in CV_LOCALES.items()],
    folder="commonvoice", unpack=True)

# --- Hebrew (gated with automatic approval: HF_TOKEN) -------------------------------------------

# The test split is 20,711 clips of 5.27 s on average (the dataset viewer, with a token): 30.32 hours
# in 2,586 MB. At that rate the whole set is about 234 hours, not the 300 the model card gives.
add("ivrit-crowd-transcribe-v5", "train", "ivrit.ai license", "volunteer transcripts, train and test splits", "hf",
    parts=[hf("ivrit-ai/crowd-transcribe-v5", IVRIT["crowd-transcribe-v5"], "ivrit/crowd-transcribe-v5")],
    mb_per_hour=2586.13 / 30.32)
add("ivrit-crowd-recital", "train", "ivrit.ai license", "Wikipedia read aloud, Whisper training form", "hf",
    parts=[hf("ivrit-ai/crowd-recital-whisper-training", IVRIT["crowd-recital-whisper-training"],
              "ivrit/crowd-recital-whisper-training")],
    hours=50)
# Whole sessions: the recording and its transcripts. 8,825 hours in 425.63 GB of audio.m4a (card).
# Checked against the set's manifest.csv: the 967 chosen sessions are 5,641 hours by its durations.
add("ivrit-knesset-plenums", "train", "ivrit.ai license", "Knesset plenary sessions to relabel", "hf",
    parts=[hf("ivrit-ai/knesset-plenums", IVRIT["knesset-plenums"], "ivrit/knesset-plenums",
              exclude=[".gitattributes"])],
    select={"hours": KNESSET_HOURS, "group": r"^()", "unit": r"^([^/]+)/", "first": "audio.m4a",
            "always": r"^[^/]+$"},
    mb_per_hour=425.63e3 / 8825, audio=r"audio\.m4a$")

# --- Noise and rooms --------------------------------------------------------------------------

add("musan", "noise", "CC-BY-4.0", "music, speech and noise, OpenSLR 17", "url",
    files=[{"name": "musan.tar.gz", "hours": 109,
            "sha256": "86d1061c7e15b5c9e906777685c519701df51bfde3001e1070dcc9ffac955ee1",
            "urls": [hf_copy("EaseZh/musan", "b7c81ac875bd102de0e9104386412c5fa68cd23d", "musan.tar.gz"),
                     hf_copy("huseinzol05/musan-mirror", "f52353cc256ad55582fd64674c2bb568e65d5f7e",
                             "musan.tar.gz"),
                     *openslr("17/musan.tar.gz")]}],
    folder="musan", unpack=True)
add("rirs-noises", "noise", "Apache-2.0", "room responses and noises, OpenSLR 28", "url",
    files=[{"name": "rirs_noises.zip",
            "sha256": "3b50cfde915b3984738169b4beb341e9f6b8062ae4c2076146c5db71c2c05dc7",
            "urls": [hf_copy("EaseZh/rirs_noises", "db444a693a1d7eee01d7d70e05bb4b0327511700", "rirs_noises.zip"),
                     hf_copy("dalietng/rirs_noises", "dabefc5e8f861da40f6ccc853bcf5174b290f4dd",
                             "rirs_noises.zip"),
                     *openslr("28/rirs_noises.zip")]}],
    folder="rirs-noises", unpack=True)
# 108.3 hours in all; the license filter keeps 43,379 of 51,197 clips (metadata read 26 Nov).
# The crowd classes. Every Crowd, Chatter, Cheering and Applause clip also carries their parent
# label Human_group_actions, so a clip belongs to the crowd set when it is labelled
# Human_group_actions or Conversation. Clapping is left out: 388 of its 566 clips are single hand
# claps without the parent label. FSD50K has no Hubbub class. Clips under CC0 and under CC BY in
# dev and eval together, counted on 30 November 2026 from FSD50K.ground_truth/{dev,eval}.csv and
# FSD50K.metadata/{dev,eval}_clips_info_FSD50K.json. The crowd set is 1,273 clips, 591 under CC0
# and 682 under CC BY (695 in dev, 578 in eval). 250 more are CC BY-NC or Sampling+ and are deleted
# with the rest of those. Their hours are not known before the audio is downloaded.
FSD50K_CROWD = {                              # class: (CC0 clips, CC BY clips)
    "Human_group_actions": (562, 633), "Crowd": (183, 203), "Chatter": (217, 173), "Cheering": (116, 159),
    "Applause": (170, 267), "Conversation": (41, 58),
}
FSD50K_CROWD_LABELS = ("Human_group_actions", "Conversation")      # one of these puts a clip in the set
FSD50K_CROWD_CLIPS = (591, 682)               # CC0, CC BY
add("fsd50k", "noise", "CC0-1.0 and CC-BY clips only", "Freesound clips; the others are deleted after unpacking",
    "zenodo", record=4060432, folder="fsd50k", unpack=True, after=["fsd50k-licenses", "fsd50k-crowd"],
    hours_by_prefix={"fsd50k/FSD50K.dev_audio.": 80.4 * 34976 / 40966, "fsd50k/FSD50K.eval_audio.": 27.9 * 8403 / 10231})
add("but-reverb", "noise", "CC-BY-4.0", "BUT ReverbDB: real room responses and room noise", "url",
    files=[{"name": "BUT_ReverbDB_rel_19_06_RIR-Only.tgz",
            "urls": ["https://merlin.fit.vutbr.cz/ReverbDB/BUT_ReverbDB_rel_19_06_RIR-Only.tgz"]}],
    folder="but-reverb", unpack=True)

# --- Places and far voices for the crowd trial (CROWD.md) ---------------------------------------
#
# Place noise lands under places/, one folder per set, so `noise_dir: $DATA_ROOT/places` reads
# all of it. Recorded far voices land under far/. fetch/README.md says which folder is which pool.

# RealMAN's noise part: 144.4 hours recorded with a 32-microphone array in 31 scenes. Each scene of
# each split is one RAR of FLAC files, one file per recording and microphone, so only microphone 0
# is unpacked. Minutes of noise per scene in train, val_raw and test_raw, from the repository's
# dataset_info/scene_info.json; every scene with minutes has its archive (checked 30 Nov 2026).
REALMAN = ("AISHELL/RealMAN", "fea47505cae8041f4b652b0954ba61c77d2b6df1")
REALMAN_NOISE_MINUTES = {
    "BadmintonCourt1": (317, 80, 0), "BadmintonCourt2": (0, 0, 355), "BarberShop": (213, 0, 0),
    "BasketballCourt1": (315, 52, 158), "BasketballCourt2": (0, 166, 0), "Bus-Electric": (250, 0, 0),
    "Cafeteria1": (483, 0, 120), "Cafeteria2": (443, 0, 0), "Cafeteria3": (0, 286, 0),
    "Car-Electric": (172, 129, 129), "Car-Gasoline": (189, 0, 81), "Classroom1": (338, 25, 120),
    "ConstructionPlant": (346, 0, 0), "Gym": (293, 33, 0), "Laundry": (28, 7, 12), "LivingRoom1": (0, 0, 7),
    "LivingRoom9": (45, 0, 0), "Market": (255, 29, 0), "OfficeLobby": (144, 42, 21), "OfficeRoom2": (0, 0, 118),
    "OfficeRoom3": (214, 72, 72), "Park": (338, 0, 0), "PedestrianStreet": (495, 0, 0), "Roadside1": (169, 0, 0),
    "Roadside2": (163, 0, 0), "ShoppingMall": (327, 0, 0), "Subway-Electric": (177, 0, 0),
    "SunkenPlaza2": (167, 36, 36), "Terrace1": (239, 0, 0), "Terrace2": (26, 0, 0),
    "UndergroundParking2": (233, 0, 100),
}
# One microphone is 1/32 of the download. The files are 60 seconds of 48 kHz FLAC each: Laundry's 7
# minutes in val_raw came to 11.4 MB (downloaded 30 Nov 2026), so the whole set stays at about 15 GB.
add("realman-noise", "noise", "CC-BY-4.0", "RealMAN noise in 31 scenes, microphone 0 of 32", "hf",
    parts=[hf(*REALMAN, "places/realman", include=["*/ma_noise/*.rar", "dataset_info/scene_info.json"])],
    hours_by_prefix={f"places/realman/{split}/ma_noise/{scene}.rar": minutes[i] / 60
                     for scene, minutes in REALMAN_NOISE_MINUTES.items()
                     for i, split in enumerate(("train", "val_raw", "test_raw")) if minutes[i]},
    unpack=True, keep=r"_CH0\.flac$", kept_gb=15)
# EigenScape: 64 recordings of 10 minutes in eight kinds of place (beach, busy street, park,
# pedestrian zone, quiet street, shopping centre, train station, woodland), 4th-order Ambisonics,
# 25 channels, 126 GB. The record's own Lite zip holds the same 64 recordings in first order
# (4 channels) as FLAC, 12.6 GB. That zip is taken whole, and of each recording only channel 0 is
# kept: the W channel, which is what one omnidirectional microphone at that spot hears. It is cut
# into mono 16 kHz pieces of 60 seconds, because the loader reads a noise file whole. One
# recording came to 9.4 MB that way (ShoppingCentre.1, 30 Nov 2026), so the set stays at 0.6 GB.
add("eigenscape", "noise", "CC-BY-4.0", "EigenScape Lite, the omnidirectional channel of all 64 recordings",
    "zenodo", record=2628463, only=["Lite-EigenScape.zip", "Metadata-EigenScape.csv"], folder="places/eigenscape",
    unpack=True, after="eigenscape-mono", hours_by_prefix={"places/eigenscape/Lite-EigenScape.zip": 64 * 10 / 60},
    kept_gb=0.6)
# DiPCo: ten dinner sessions of four people, 5.33 hours by the transcripts' last end times, each
# heard by five devices around the room. Microphone 1 of each device is kept: 26.7 device hours of
# 16 kHz WAV, with the transcripts. Music plays in the room from a marked time in every session
# (the corpus README lists the times).
add("dipco", "noise", "CDLA-Permissive-1.0", "DiPCo dinner parties, one microphone of each of five far devices",
    "zenodo", record=8122551, only=["DipCo.tgz"], folder="far/dipco", unpack=True,
    keep=r"(README\.md|LICENSE\.txt|transcriptions/\w+/S\d+\.json|audio/\w+/S\d+_U\d+\.CH1\.wav)$",
    hours_by_prefix={"far/dipco/DipCo.tgz": 5 * 5.33}, kept_gb=5 * 5.33 * PCM_MB_PER_HOUR / 1e3)
# NOTSOFAR-1's recorded meetings as Microsoft publishes them for open research: the Hugging Face
# dataset microsoft/NOTSOFAR (not gated), train set 240825.1 (72 meetings) and dev set 240825.1
# (36 meetings), 6 to 8 minutes each. Every meeting is heard by several devices. Taken: the one
# channel of each single-channel device (sc_*) and channel 0 of each array (mc_*), with the
# transcripts. The array mc_rockfall_1 is left out: the dataset's README calls it "suspected of
# being faulty due to subjective sound quality". The two evaluation sets (129 meetings) are left
# out too, so they stay usable as a test.
NOTSOFAR = ("microsoft/NOTSOFAR", "ba8fd0f034ce185fe4d24f47e53b4b8194795f07")
add("notsofar", "noise", "CC-BY-4.0", "NOTSOFAR-1 meetings, one channel of every far device, train and dev", "hf",
    parts=[hf(*NOTSOFAR, "far/notsofar", paths=[f"benchmark-datasets/{split}"],
              include=["**/sc_*/ch0.wav", "**/mc_*/ch0.wav", "**/gt_transcription.json", "**/devices.json",
                       "**/gt_meeting_metadata.json"], exclude=["**/mc_rockfall_1/ch0.wav"])
           for split in ("train_set/240825.1_train", "dev_set/240825.1_dev1")],
    mb_per_hour=PCM_MB_PER_HOUR, pcm=True)
# ICSI's distant microphones. The `icsi` source above is the headset mix. Each meeting also has one
# file per channel, and the transcripts' preambles name the microphone of each: `c2` is one of the
# four table microphones (Crown PZM). That is chan6, chan7, chanE and chanF in 72 meetings, chan6
# and chan7 in one, and chanA to chanD in Btr001 and Btr002 (read from the 75 .mrt files, 30 Nov
# 2026). One table microphone per meeting is taken. The files are NIST Sphere with Shorten
# compression, which soundfile cannot read, so each is converted to FLAC with ffmpeg.
ICSI_MEETINGS = (
    "Bdb001 Bed002 Bed003 Bed004 Bed005 Bed006 Bed008 Bed009 Bed010 Bed011 Bed012 Bed013 Bed014 Bed015 Bed016 "
    "Bed017 Bmr001 Bmr002 Bmr003 Bmr005 Bmr006 Bmr007 Bmr008 Bmr009 Bmr010 Bmr011 Bmr012 Bmr013 Bmr014 Bmr015 "
    "Bmr016 Bmr018 Bmr019 Bmr020 Bmr021 Bmr022 Bmr023 Bmr024 Bmr025 Bmr026 Bmr027 Bmr028 Bmr029 Bmr030 Bmr031 "
    "Bns001 Bns002 Bns003 Bro003 Bro004 Bro005 Bro007 Bro008 Bro010 Bro011 Bro012 Bro013 Bro014 Bro015 Bro016 "
    "Bro017 Bro018 Bro019 Bro021 Bro022 Bro023 Bro024 Bro025 Bro026 Bro027 Bro028 Bsr001 Btr001 Btr002 Buw001"
).split()
ICSI_TABLE_CHANNEL = {"Btr001": "A", "Btr002": "A"}      # every other meeting: chan6
add("icsi-far", "noise", "CC-BY-4.0", "ICSI meetings, one distant table microphone of each", "url",
    files=[{"name": f"{meeting}.chan{ICSI_TABLE_CHANNEL.get(meeting, '6')}.sph",
            "urls": ["https://groups.inf.ed.ac.uk/ami/ICSIsignals/SPH/"
                     f"{meeting}/chan{ICSI_TABLE_CHANNEL.get(meeting, '6')}.sph"]} for meeting in ICSI_MEETINGS],
    folder="far/icsi", after="sph-to-flac", audio=r"\.sph$", hours=71.7)
                                               # the same meetings as `icsi`, whose WAV files are 71.7 hours

# --- Test sets --------------------------------------------------------------------------------

# Hours from the dataset viewer's statistics; SPGISpeech and VoxPopuli, which it could not
# compute, from the ESB paper; the Earnings-22 chunks from their size as 16-bit WAV.
L = "leaderboard/open-asr-leaderboard/"
add("leaderboard", "test", "mixed, test only", "the Open ASR Leaderboard's public test sets", "hf",
    parts=[hf(repo, revision, f"leaderboard/{repo.split('/')[1]}", exclude=[".gitattributes"])
           for repo, revision in LEADERBOARD],
    hours_by_prefix={L + "ami/": 8.68, L + "ami_cleaned/": 8.02, L + "common_voice/": 27.0, L + "earnings22/": 5.43,
                     L + "gigaspeech/": 35.36, L + "gigaspeech_cleaned/": 35.15, L + "librispeech/test.clean": 5.4,
                     L + "librispeech/test.other": 5.34, L + "spgispeech/": 100.0, L + "urgent2024/": 1.92,
                     L + "urgent2024_clean/": 1.92, L + "voxpopuli/": 4.9, L + "voxpopuli_cleaned_aa/": 1.98,
                     "leaderboard/MonsoonASR-Open-ASR-leaderboard-en-IN/data/": 5.62,
                     "leaderboard/Earnings22-Cleaned-AA-chunked/audio/": 1.92})
# Test only: the scorecard measures FLEURS test. Never train on this source.
add("fleurs", "test", "CC-BY-4.0", "FLEURS test in 26 languages", "hf",
    parts=[hf(*FLEURS, "fleurs", include=[f"data/{lang}/test.tsv", f"data/{lang}/audio/test.tar.gz"],
              paths=[f"data/{lang}"]) for lang in FLEURS_LANGUAGES],
    unpack=True, mb_per_hour=11.94e3 / 66.8, pcm=True)
add("ivrit-eval", "test", "ivrit.ai license", "ivrit.ai's test sets eval-d1 and eval-whatsapp", "hf",
    parts=[hf(f"ivrit-ai/{name}", IVRIT[name], f"ivrit/{name}", exclude=[".gitattributes"])
           for name in ("eval-d1", "eval-whatsapp")],
    hours_by_prefix={"ivrit/eval-whatsapp/data/": 1.179, "ivrit/eval-d1/data/": 1.426})   # read from the files
# The conversion branch keeps SOVA's test split under default/partial-test/.
add("ru-board", "test", "mixed, test only", "the Russian board's four public test splits", "ru-board",
    parts=[hf(f"bond005/{repo}", RU_BOARD[name], name, paths=["default"],
              include=["default/test/*.parquet", "default/partial-test/*.parquet"])
           for name, repo in (("ruls", "rulibrispeech"), ("golos_farfield", "sberdevices_golos_100h_farfield"),
                              ("golos_crowd", "sberdevices_golos_10h_crowd"), ("sova_devices", "sova_rudevices"))])

# Google's Simple Voice Questions, release 2.0.0: short questions that people recorded on their
# own phones in four conditions. In one of them a podcast, talk radio or a video plays on a second
# device in the room. Test only: the card calls it "an undivided evaluation set", and FluidVoice
# publishes its numbers on the English part. English is five locales (28,004 clips), Russian one
# (11,912). boards/svq.py unpacks the clips and writes the board's inputs file.
SVQ = ("google/svq", "74f17ec92f0654860c160029d3542199626f63ef")       # the commit of 24 September 2026
SVQ_LOCALES = ("en_au", "en_gb", "en_in", "en_ph", "en_us", "ru_ru")
SVQ_CONDITIONS = ("clean", "background_speech", "media_noise", "traffic_noise")
add("svq", "test", "CC-BY-4.0", "Google SVQ in English and Russian: phone recordings in four conditions", "hf",
    parts=[hf(*SVQ, "svq", include=[f"2.0.0/utts_{locale}_{condition}.parquet" for locale in SVQ_LOCALES
                                    for condition in SVQ_CONDITIONS] + ["2.0.0/task_stats.txt", "README.md"])],
    hours_by_prefix={"svq/2.0.0/utts_en_": 36.28, "svq/2.0.0/utts_ru_": 19.11})   # summed over the clips by svq.py build

# EARS: 107 speakers reading in seven styles, one of them whispered. Non-commercial, so test only.
# Each speaker is one zip of 565 to 805 MB, and 12 of its files are whispered (8 parts of the
# Rainbow Passage and 4 sets of sentences, about 33 MB). The smallest part with ten speakers is the
# ten smallest zips, 5.81 GB. Only the whispered files are unpacked, with the same eight Rainbow
# parts read normally, so the two can be compared on the same words. boards/whispered.py builds
# the board. Sizes from the release's asset list, 30 November 2026.
EARS_COMMIT = "613935413a2eac115d191fffc5c74b34ca7cc884"
EARS_SPEAKERS = ("p016", "p068", "p075", "p081", "p002", "p047", "p088", "p102", "p101", "p078")
add("ears-whispered", "test", "CC-BY-NC-4.0, test only", "EARS: whispered and normal readings by ten speakers", "url",
    files=[{"name": f"{speaker}.zip",
            "urls": [f"https://github.com/facebookresearch/ears_dataset/releases/download/dataset/{speaker}.zip"]}
           for speaker in EARS_SPEAKERS]
          + [{"name": "transcripts.json", "urls": ["https://raw.githubusercontent.com/facebookresearch/ears_dataset/"
                                                   f"{EARS_COMMIT}/transcripts.json"]}],
    folder="ears", unpack=True, keep=r"(_whisper|rainbow_\d+_regular)\.wav$", kept_gb=0.6)

# --- Models -----------------------------------------------------------------------------------

add("parakeet-ultra", "model", "CC-BY-4.0", "the starting weights, as train/fetch.py pins them", "ultra")
add("thewhisper-large-v3-turbo", "model", "CC-BY-4.0", "the English teacher, Transformers files only", "hf",
    parts=[hf("TheStageAI/thewhisper-large-v3-turbo", "2495b5a00a3bafe2f9320f99ca8913201f6a7b91",
              "models/TheStageAI/thewhisper-large-v3-turbo", kind="model",
              include=["*.json", "merges.txt", "model.safetensors", "README.md"])])
# Weights, config and tokenizer (data, needed to turn its output into text); never its code.
add("fluid-speech-pro", "model", "CC-BY-4.0", "the English check model: weights, config and tokenizer", "hf",
    parts=[hf("FluidVoice-Labs/fluid-speech-pro", "46027a3bffc5817ce8f9b29add0a062610134a90",
              "models/FluidVoice-Labs/fluid-speech-pro", kind="model",
              include=["model.safetensors", "config.json", "tokenizer.json"])])
add("canary-1b-v2", "model", "CC-BY-4.0", "the Russian check model, as a NeMo file", "hf",
    parts=[hf("nvidia/canary-1b-v2", "d455706339a6b32e1aa40f82c713a482a0c938e2", "models/nvidia/canary-1b-v2",
              kind="model", include=["canary-1b-v2.nemo", "README.md"])])
add("teachers", "model", "MIT, Apache-2.0 and the Hebrew model's own",
    "GigaAM-v3 twice, the Hebrew Parakeet, ivrit.ai's Whisper, as label/teachers.py pins them", "teachers")

GROUPS = {"yodas-granary": [s["name"] for s in SOURCES if s["name"].startswith("yodas-granary-")]}
