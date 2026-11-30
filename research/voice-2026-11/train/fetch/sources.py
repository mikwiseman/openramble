"""Every source the training needs: where it comes from, the exact version, and what it is for.

fetch.py pins each source into lock.json (its file list, sizes and checksums) and then
downloads exactly the files the lock names. A source here is plain data:

    name      what `get` takes
    use       train, test, noise or model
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

# OpenSLR's own mirrors. The last one sends LibriSpeech on to a copy on Hugging Face, which was
# the only fast one from this Mac; every file is checked by size and sha256 whichever serves it.
OPENSLR = ["https://www.openslr.org/resources", "https://openslr.elda.org/resources",
           "https://openslr.trmal.net/resources", "https://openslr.magicdatatech.com/resources"]


def openslr(path: str) -> list[str]:
    """The same OpenSLR file on three mirrors, tried in order."""
    return [f"{mirror}/{path}" for mirror in OPENSLR]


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
    files=[{"name": f"{split}.tar.gz", "urls": openslr(f"12/{split}.tar.gz"), "hours": hours}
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
    files=[{"name": "musan.tar.gz", "urls": openslr("17/musan.tar.gz"), "hours": 109}],
    folder="musan", unpack=True)
add("rirs-noises", "noise", "Apache-2.0", "room responses and noises, OpenSLR 28", "url",
    files=[{"name": "rirs_noises.zip", "urls": openslr("28/rirs_noises.zip")}],
    folder="rirs-noises", unpack=True)
# 108.3 hours in all; the license filter keeps 43,379 of 51,197 clips (metadata read 26 Nov).
add("fsd50k", "noise", "CC0-1.0 and CC-BY clips only", "Freesound clips; the others are deleted after unpacking",
    "zenodo", record=4060432, folder="fsd50k", unpack=True, after="fsd50k-licenses",
    hours_by_prefix={"fsd50k/FSD50K.dev_audio.": 80.4 * 34976 / 40966, "fsd50k/FSD50K.eval_audio.": 27.9 * 8403 / 10231})
add("but-reverb", "noise", "CC-BY-4.0", "BUT ReverbDB: real room responses and room noise", "url",
    files=[{"name": "BUT_ReverbDB_rel_19_06_RIR-Only.tgz",
            "urls": ["https://merlin.fit.vutbr.cz/ReverbDB/BUT_ReverbDB_rel_19_06_RIR-Only.tgz"]}],
    folder="but-reverb", unpack=True)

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
