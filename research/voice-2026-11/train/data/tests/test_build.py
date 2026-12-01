"""The builders. FLEURS and the Russian board are checked on the data on this Mac. The six sets not
on disk are checked on small fake folders laid out as their documentation describes: that proves
the code runs, not that the real folders look like this."""
import io
from pathlib import Path
import json

import numpy as np
import pyarrow as pa
import pyarrow.parquet as pq
import pytest
import soundfile as sf
from conftest import speechlike

from data import build
from data.audio import read_clip
from data.manifest import check_row


def readable(rows):
    for row in rows:
        check_row(row)
        assert len(read_clip(row["audio"], row["offset"], 1600)) == 1600


@pytest.mark.skipif(not build.SCORECARD.exists(), reason="no scorecard here")
def test_fleurs_leaves_out_every_recording_of_the_scoreboard_sentences():
    data = json.loads(build.SCORECARD.read_text())
    frozen = {c["reference"] for c in data["fleurs"]}
    built = build.fleurs("train")
    assert set(built) == {"fleurs-en", "fleurs-ru"}
    rows = built["fleurs-en"] + built["fleurs-ru"]
    assert len(rows) > 900 and not any(r["text"] in frozen for r in rows)
    assert all(r["use"] == "train" and r["license"] == "CC-BY-4.0" for r in rows)
    readable(rows[:5])


@pytest.mark.skipif(not build.HEBREW_FLEURS.exists(), reason="no Hebrew FLEURS here")
def test_hebrew_fleurs_texts_lose_the_tsv_quoting():
    rows = build.fleurs_he("test")["fleurs-he"]
    assert len(rows) == 108 and all(r["language"] == "he" and r["use"] == "test" for r in rows)
    assert not any('""' in r["text"] or r["text"].startswith('"') for r in rows)
    readable(rows[:3])


@pytest.mark.skipif(not build.RU_BOARD.exists(), reason="no Russian board here")
def test_russian_boards_are_test_only():
    built = build.ru_boards()
    assert {"ru-board-ruls", "ru-board-golos-farfield", "ru-board-golos-crowd", "ru-board-sova-devices"} <= set(built)
    assert all(name.removesuffix("-gate") in ("ru-board-ruls", "ru-board-golos-farfield", "ru-board-golos-crowd",
                                              "ru-board-sova-devices", "ru-board-openstt-youtube",
                                              "ru-board-openstt-calls") for name in built)   # the gate halves, and Open STT
    assert all(r["use"] == "test" for rows in built.values() for r in rows)


def wav_bytes(seconds, seed, rate=16000, format="WAV"):
    buffer = io.BytesIO()
    sf.write(buffer, speechlike(seconds, seed), rate, format=format)
    return buffer.getvalue()


def test_commonvoice_layout(workdir):
    root = workdir / "cv-corpus-27.0" / "ru"
    (root / "clips").mkdir(parents=True)
    header = "client_id\tpath\tsentence_id\tsentence\tsentence_domain\tup_votes\tdown_votes\tage\tgender\taccents\tvariant\tlocale\tsegment\n"
    names = [f"common_voice_ru_{i}.mp3" for i in range(4)]
    for i, name in enumerate(names):
        sf.write(str(root / "clips" / name), speechlike(1.0 + i * 0.5, i), 48000, format="MP3")
    lines = [f"c{i}\t{n}\t{i}\tПредложение номер {i}, с \"кавычками\".\t\t2\t0\t\t\t\t\tru\t\n" for i, n in enumerate(names)]
    (root / "validated.tsv").write_text(header + "".join(lines))
    (root / "dev.tsv").write_text(header + lines[3])
    (root / "test.tsv").write_text(header + lines[2])
    (root / "clip_durations.tsv").write_text("clip\tduration[ms]\n" + "".join(f"{n}\t{1000 + i * 500}\n" for i, n in enumerate(names)))
    train = build.commonvoice(root, "train", "ru")["commonvoice-ru"]
    assert [r["id"] for r in train] == ["cv-ru-common_voice_ru_0", "cv-ru-common_voice_ru_1"]
    assert train[1]["duration"] == 1.5 and train[0]["text"] == 'Предложение номер 0, с "кавычками".'
    test = build.commonvoice(root, "test", "ru")["commonvoice-ru-test"]
    assert len(test) == 1 and test[0]["use"] == "test"
    readable(train)


def test_librispeech_layout_with_and_without_punctuated_text(workdir):
    chapter = workdir / "LibriSpeech" / "train-clean-100" / "103" / "1240"
    chapter.mkdir(parents=True)
    for i in range(3):
        sf.write(str(chapter / f"103-1240-000{i}.flac"), speechlike(1.2, i), 16000)
    (chapter / "103-1240.trans.txt").write_text("".join(f"103-1240-000{i} CHAPTER ONE MISSUS RACHEL\n" for i in range(3)))
    pc = workdir / "train-clean-100.json"
    pc.write_text("".join(json.dumps({"audio_filepath": f"train-clean-100/103/1240/103-1240-000{i}.flac", "duration": 1.2,
                                      "text": "Chapter one. Missus Rachel."}) + "\n" for i in (0, 2)))
    plain = build.librispeech(workdir, "train-clean-100", None)["librispeech"]
    assert len(plain) == 3 and plain[0]["text"] == "chapter one missus rachel"
    punctuated = build.librispeech(workdir, "train-clean-100", pc)["librispeech"]
    assert [r["id"] for r in punctuated] == ["ls-103-1240-0000", "ls-103-1240-0002"]
    assert punctuated[0]["text"] == "Chapter one. Missus Rachel."
    assert plain[0]["speaker"] == "librivox:103" and plain[0]["recording"] == "librispeech:103-1240"
    readable(punctuated)


def test_librispeech_dev_other_is_a_gate_set_under_its_own_name(workdir):
    chapter = workdir / "LibriSpeech" / "dev-other" / "116" / "288045"
    chapter.mkdir(parents=True)
    sf.write(str(chapter / "116-288045-0000.flac"), speechlike(1.2, 1), 16000)
    (chapter / "116-288045.trans.txt").write_text("116-288045-0000 AS I APPROACHED THE CITY\n")
    built = build.librispeech(workdir, "dev-other", None)
    assert list(built) == ["librispeech-dev-other"]
    row = built["librispeech-dev-other"][0]
    assert row["use"] == "test" and row["source"] == "librispeech-dev-other" and row["text"] == "as i approached the city"


def test_voxpopuli_layout(workdir):
    folder = workdir / "transcribed_data" / "en"
    (folder / "2018").mkdir(parents=True)
    ids = ["20180206-0900-PLENARY-15-en_20180206-16:57:35_1", "20180206-0900-PLENARY-15-en_20180206-16:57:35_2"]
    for i, name in enumerate(ids):
        sf.write(str(folder / "2018" / f"{name}.ogg"), speechlike(1.5, i), 16000, format="OGG", subtype="VORBIS")
    header = "id\traw_text\tnormalized_text\tspeaker_id\tsplit\tgender\tis_gold_transcript\taccent\n"
    (folder / "asr_train.tsv").write_text(header + "".join(f"{n}\tMr President, thank you.\tmr president thank you\t1\ttrain\tmale\tTrue\tNone\n" for n in ids))
    rows = build.voxpopuli(workdir, "en", "train")["voxpopuli-en"]
    assert len(rows) == 2 and rows[0]["text"] == "Mr President, thank you." and rows[0]["use"] == "train"
    readable(rows)


def test_yodas_layout_and_teacher_labels(workdir):
    shard = workdir / "ru000"
    (shard / "audio" / "00000000").mkdir(parents=True)
    (shard / "text").mkdir()
    (shard / "duration").mkdir()
    for i in range(3):
        sf.write(str(shard / "audio" / "00000000" / f"utt{i}.wav"), speechlike(1.0, i), 16000)
    (shard / "text" / "00000000.json").write_text(json.dumps({f"utt{i}": f"подпись {i}" for i in range(3)}, ensure_ascii=False))
    (shard / "duration" / "00000000.txt").write_text("".join(f"utt{i} 1.0\n" for i in range(3)))
    captions = build.yodas(shard, "ru", None)["yodas-ru"]
    assert [r["text"] for r in captions] == ["подпись 0", "подпись 1", "подпись 2"]
    labels = workdir / "labels.jsonl"
    labels.write_text(json.dumps({"id": "utt1", "text": "Метка учителя."}, ensure_ascii=False) + "\n")
    taught = build.yodas(shard, "ru", labels)["yodas-ru"]
    assert len(taught) == 1 and taught[0]["text"] == "Метка учителя."
    readable(taught)


def test_sova_layout(workdir):
    folder = workdir / "RuDevices" / "0" / "00"
    folder.mkdir(parents=True)
    for i in range(2):
        sf.write(str(folder / f"abc{i}.wav"), speechlike(1.0, i), 16000)
        (folder / f"abc{i}.txt").write_text("привет как дела\n")
    rows = build.sova(workdir / "RuDevices", "sova-rudevices")["sova-rudevices"]
    assert len(rows) == 2 and rows[0]["text"] == "привет как дела" and rows[0]["license"] == "CC-BY-4.0"
    readable(rows)


def test_ivrit_parquet_with_audio_inside(workdir):
    records = [{"audio": {"bytes": wav_bytes(1.0, i), "path": f"seg{i}.wav"}, "transcript": f"<|0.00|> שלום {i}<|1.00|>"}
               for i in range(3)]
    path = workdir / "train-00000-of-00001.parquet"
    pq.write_table(pa.Table.from_pylist(records), path)
    rows = build.ivrit([path], "ivrit-crowd-transcribe-v5", workdir / "export", "transcript", "train")["ivrit-crowd-transcribe-v5"]
    assert [r["text"] for r in rows] == ["שלום 0", "שלום 1", "שלום 2"]
    assert all(abs(r["duration"] - 1.0) < 1e-6 and r["language"] == "he" for r in rows)
    readable(rows)


def test_ivrit_whisper_training_clips_end_where_their_last_finished_segment_ends(workdir):
    """The real crowd-recital-whisper-training rows (30fdb403, read on 1 December 2026): MP3 bytes under
    a path with no extension, and in half of the clips a last segment that starts and is not written,
    because it ends after the 30 second window. Its speech must not train with a label that lacks it."""
    def record(transcript, seconds, entry, seek):
        return {"audio": {"bytes": wav_bytes(seconds, 7, format="MP3"), "path": entry}, "transcript": transcript,
                "metadata": {"entry_id": entry, "seek": seek, "source": "recital"}, "has_prev": seek > 0,
                "has_timestamps": True, "prev_transcript": ""}

    records = [record("<|0.90|> כנס אוגוסט פינגווין<|5.00|><|5.56|> המאורגן על ידי עמותה.<|7.34|>", 7.5, "tYaUff5uP4TrGIV71OzuW", 0.0),
               record("<|0.14|> רבקה ניר,<|2.38|><|2.76|> הנצרות הקדומה<|4.36|><|5.30|>", 8.0, "QBQj7hswDtwUz_AMJrsYj", 502.08),
               record("<|6.20|>", 8.0, "QBQj7hswDtwUz_AMJrsYj", 532.08)]
    path = workdir / "train-00000-of-00006.parquet"
    pq.write_table(pa.Table.from_pylist(records), path)
    rows = build.ivrit([path], "ivrit-crowd-recital", workdir / "export", None, "train")["ivrit-crowd-recital"]
    assert [r["text"] for r in rows] == ["כנס אוגוסט פינגווין המאורגן על ידי עמותה.", "רבקה ניר, הנצרות הקדומה"]
    assert abs(rows[0]["duration"] - 7.5) < 0.1                    # every segment finished: the whole clip
    assert rows[1]["duration"] == 4.36                             # cut where the last finished segment ends
    assert all(Path(r["audio"]).suffix == ".mp3" for r in rows)   # named for what the bytes are
    assert [r["recording"] for r in rows] == ["ivrit:tYaUff5uP4TrGIV71OzuW", "ivrit:QBQj7hswDtwUz_AMJrsYj"]
    readable(rows)


def test_whisper_segments():
    assert build.whisper_segments("שלום") == ("שלום", None)
    assert build.whisper_segments("<|0.00|> א<|1.00|><|1.50|> ב<|2.50|>") == ("א ב", None)
    assert build.whisper_segments("<|0.00|> א<|1.00|><|1.50|>") == ("א", 1.0)
    assert build.whisper_segments("<|3.00|>") == ("", 0.0)


GRANARY = Path.home() / ".openramble/voice/samples/yodas-granary-ru000/00000000.parquet"
need_granary = pytest.mark.skipif(not GRANARY.exists(), reason="no YODAS-Granary sample here")


@need_granary
def test_yodas_granary_on_a_real_file(workdir):
    from data.audio import seconds_of

    built = build.yodas_granary([GRANARY], workdir / "audio", None)
    assert list(built) == ["yodas-granary-ru000"]
    rows = built["yodas-granary-ru000"]
    assert len(rows) == 393 and len({r["id"] for r in rows}) == 393
    assert all(r["source"] == "yodas-granary-ru" and r["language"] == "ru" and r["license"] == "CC-BY-3.0" for r in rows)
    assert all(abs(seconds_of(r["audio"]) - r["duration"]) < 0.001 for r in rows)      # the duration column is the header's
    assert len({r["original_audio_id"] for r in rows}) == 45 and all("original_audio_offset" in r for r in rows)
    assert rows[0]["audio"].endswith("yodas-granary/ru000/00000000/ru000_00000000_Y-AC1pC2H6Q_1002_42_11_04.wav")
    readable(rows)
    again = build.yodas_granary([GRANARY], workdir / "audio", None)["yodas-granary-ru000"]   # exported once, reused
    assert [r["audio"] for r in again] == [r["audio"] for r in rows]
    labels = workdir / "labels.jsonl"
    labels.write_text(json.dumps({"id": rows[5]["id"], "text": "Метка учителя."}, ensure_ascii=False) + "\n")
    taught = build.yodas_granary([GRANARY], workdir / "audio", labels)["yodas-granary-ru000"]
    assert [(r["id"], r["text"]) for r in taught] == [(rows[5]["id"], "Метка учителя.")]


@need_granary
def test_the_ivrit_parquet_path_on_the_same_real_file(workdir):
    rows = build.ivrit([GRANARY], "parquet-path", workdir / "export", "text", "train")["parquet-path"]
    assert len(rows) == 393 and rows[0]["text"].startswith("Фу, не люблю играть")
    readable(rows)


DATA = Path(__import__("os").environ.get("DATA_ROOT", Path.home() / ".openramble/voice/train/data"))
BULGARIAN = DATA / "fleurs" / "data" / "bg_bg"


@pytest.mark.skipif(not (BULGARIAN / "test.tsv").exists(), reason="no FLEURS Bulgarian here")
def test_fleurs_train_on_real_bulgarian_files_leaves_out_test_sentences(workdir):
    """Only Bulgarian's test split is on this Mac, so its real rows and WAVs stand in for a train split:
    train.tsv gets rows 0-399, test.tsv rows 300-657, and audio/train links to the real audio."""
    lines = (BULGARIAN / "test.tsv").read_text(encoding="utf-8").splitlines(keepends=True)
    folder = workdir / "bg_bg"
    (folder / "audio").mkdir(parents=True)
    (folder / "audio" / "train").symlink_to(BULGARIAN / "audio" / "test")
    (folder / "train.tsv").write_text("".join(lines[:400]), encoding="utf-8")
    (folder / "test.tsv").write_text("".join(lines[300:]), encoding="utf-8")
    (folder / "dev.tsv").write_text("", encoding="utf-8")         # the validation split must be there too
    (workdir / "mt_mt").mkdir()                                   # a language with no train.tsv is not read
    rows = build.fleurs_train(workdir)["fleurs-train-bg"]
    test = [line.split("\t") for line in lines[300:]]
    test_ids, test_texts = {t[0] for t in test}, {" ".join(t[2].split()).casefold() for t in test}
    assert 0 < len(rows) < 300
    assert all(r["text"].casefold() not in test_texts for r in rows)
    assert {r["id"].split("-")[-1] for r in rows}.isdisjoint({Path(t[1]).stem for t in test})
    assert all(r["source"] == "fleurs-train-bg" and r["use"] == "train" and r["language"] == "bg" for r in rows)
    from data.audio import seconds_of
    assert all(abs(seconds_of(r["audio"]) - r["duration"]) < 0.001 for r in rows[:40])
    readable(rows[:5])
    (folder / "test.tsv").unlink()
    with pytest.raises(FileNotFoundError):
        build.fleurs_train(workdir)


@pytest.mark.skipif(not (DATA / "icsi" / "audio").exists(), reason="no ICSI here")
def test_icsi_on_the_real_meeting():
    from data.audio import seconds_of

    built = build.icsi(DATA / "icsi")
    rows = built["icsi"]                                          # Bdb001 is in Lhotse's train partition
    assert len(rows) > 100 and all(r["use"] == "train" and r["language"] == "en" for r in rows)
    length = seconds_of(rows[0]["audio"])
    assert all(0 <= r["offset"] and r["offset"] + r["duration"] <= length + 0.01 for r in rows)
    spans = sorted((r["offset"], r["offset"] + r["duration"]) for r in rows)
    assert all(b[0] >= a[1] - 0.1 for a, b in zip(spans, spans[1:]))  # no kept segment overlaps another
    readable(rows[:5])


IVRIT_EVAL = DATA / "ivrit" / "eval-whatsapp" / "data" / "test-00000-of-00001.parquet"


@pytest.mark.skipif(not IVRIT_EVAL.exists(), reason="no ivrit.ai eval set here")
def test_ivrit_finds_the_text_column_of_a_real_file(workdir):
    rows = build.ivrit([IVRIT_EVAL], "ivrit-eval-whatsapp", workdir / "export", None, "test")["ivrit-eval-whatsapp"]
    assert len(rows) == 54 and all(r["text"] and r["use"] == "test" for r in rows)
    readable(rows[:3])
    records = [{"audio": {"bytes": wav_bytes(1.0, 1), "path": "a.wav"}, "sentence": "שלום"}]
    pq.write_table(pa.Table.from_pylist(records), workdir / "crowd.parquet")
    assert build.text_column_of(workdir / "crowd.parquet") == "sentence"


GRANARY_AST = DATA / "yodas-granary" / "data" / "ru001" / "ast" / "00000172.parquet"


@pytest.mark.skipif(not (GRANARY_AST.exists() and GRANARY.exists()), reason="no YODAS-Granary ast/ file here")
def test_yodas_granary_ast_rows_match_asr_only_rows(workdir):
    from data.audio import seconds_of

    built = build.yodas_granary([GRANARY, GRANARY_AST, GRANARY_AST], workdir / "audio", None)
    assert set(built) == {"yodas-granary-ru000", "yodas-granary-ru001"}
    ast = built["yodas-granary-ru001"]
    assert len(ast) == 1125                                       # the same file twice: every clip once
    assert {r["source"] for rows in built.values() for r in rows} == {"yodas-granary-ru"}
    assert {r["language"] for rows in built.values() for r in rows} == {"ru"}
    assert all(abs(seconds_of(r["audio"]) - r["duration"]) < 0.001 for r in ast[::25])
    readable(ast[:3])


def test_ami_layout(workdir):
    """The real columns (edinburghcstr/ami at 46f28f25, read on 1 December 2026): an upper-case text,
    a meeting and a speaker in every row. Each split is its own source, so validation is a gate set."""
    for split in ("train", "validation", "test"):
        folder = workdir / "ami" / "sdm"
        folder.mkdir(parents=True, exist_ok=True)
        records = [{"meeting_id": "TS3006b", "audio_id": f"AMI_TS3006b_sdm_MTD024ME_00{i}9336_00{i}9783",
                    "text": "UH ABOUT AN L. C. D. SCREEN", "begin_time": 393.36, "end_time": 397.83,
                    "audio": {"bytes": wav_bytes(1.0, i), "path": f"{split}_ami_ts3006b_sdm_mtd024me_00{i}9336_00{i}9783.wav"},
                    "microphone_id": "SDM1", "speaker_id": "MTD024ME"} for i in range(2)]
        pq.write_table(pa.Table.from_pylist(records), folder / f"{split}-00000-of-00001.parquet")
    built = build.ami(sorted((workdir / "ami" / "sdm").glob("*.parquet")), workdir / "export")
    assert set(built) == {"ami-sdm", "ami-validation-sdm", "ami-test-sdm"}
    assert {r["use"] for r in built["ami-sdm"]} == {"train"}
    assert {r["use"] for name in ("ami-validation-sdm", "ami-test-sdm") for r in built[name]} == {"test"}
    assert built["ami-validation-sdm"][0]["source"] == "ami-validation-sdm"
    row = built["ami-sdm"][0]
    assert row["text"] == "uh about an l. c. d. screen" and row["id"] == "ami-sdm-AMI_TS3006b_sdm_MTD024ME_0009336_0009783"
    assert row["speaker"] == "ami:MTD024ME" and row["recording"] == "ami:TS3006b"
    readable(built["ami-sdm"])


def test_peoples_speech_layout_and_labels(workdir):
    """The real ids (MLCommons/peoples_speech at f10597c5, clean/train-00690-of-00804.parquet): the
    recording, _SLASH_, the recording again, a number and .flac; the audio is 16 kHz FLAC."""
    name = lambda i: f"hrs05AS2118_100225_SLASH_hrs05AS2118_100225_DOT_mp3_0001{i}.flac"   # noqa: E731
    records = [{"id": name(i), "audio": {"bytes": wav_bytes(1.5, i, format="FLAC"), "path": name(i)},
                "duration_ms": 1500, "text": "hello there"} for i in range(3)]
    path = workdir / "clean" / "train-00000-of-00804.parquet"
    path.parent.mkdir(parents=True)
    pq.write_table(pa.Table.from_pylist(records), path)
    rows = build.peoples_speech([path], workdir / "export", None)["peoples-speech"]
    assert len(rows) == 3 and rows[0]["duration"] == 1.5
    assert Path(rows[0]["audio"]).name == name(0)                  # one .flac, not two
    assert rows[0]["recording"] == "peoples-speech:hrs05AS2118_100225"
    readable(rows)
    labels = workdir / "labels.jsonl"                              # the labellers name a clip by its manifest id
    labels.write_text(json.dumps({"id": rows[1]["id"], "text": "Hello there."}) + "\n")
    taught = build.peoples_speech([path], workdir / "export", labels)["peoples-speech"]
    assert [(r["id"], r["text"]) for r in taught] == [(rows[1]["id"], "Hello there.")]
    labels.write_text(json.dumps({"id": name(2), "text": "By the file's own id."}) + "\n")
    assert [r["text"] for r in build.peoples_speech([path], workdir / "export", labels)["peoples-speech"]] == ["By the file's own id."]


def test_ruls_layout(workdir):
    """The real archive (OpenSLR 96, read on 1 December 2026) has no top folder: <split>/manifest.json
    and <split>/audio/<reader>/<book>/<name>.wav, with a lower-case text and the book's own text."""
    for split in ("train", "test"):
        folder = workdir / "ruls" / split / "audio" / "295" / "162"
        folder.mkdir(parents=True)
        sf.write(str(folder / "detstvo_01_0001.wav"), speechlike(1.0, 1), 16000, subtype="PCM_16")
        (workdir / "ruls" / split / "manifest.json").write_text(json.dumps(
            {"audio_filepath": "audio/295/162/detstvo_01_0001.wav", "duration": 1.0, "text": "он сделал это так неловко",
             "text_no_preprocessing": "Он сделал это так неловко,", "score": -1.78}, ensure_ascii=False) + "\n")
    train = build.ruls(workdir / "ruls", "train")["ruls"]
    test = build.ruls(workdir / "ruls", "test")["ruls-test"]
    assert train[0]["use"] == "train" and test[0]["use"] == "test" and train[0]["text"] == "он сделал это так неловко"
    assert train[0]["speaker"] == "librivox:295" and train[0]["recording"] == "ruls:295/162"
    readable(train + test)


def test_sova_leaves_out_the_russian_boards_test_clips(workdir):
    """bond005/sova_rudevices, the Russian board's sova_devices set, is a split of this same archive and
    names no files, so its clips are known only by their samples."""
    from data.audio import content_key, read_clip

    folder = workdir / "RuDevices" / "0" / "0"
    folder.mkdir(parents=True)
    for i in range(3):
        sf.write(str(folder / f"06f8adb5-{i}.wav"), speechlike(1.0, i), 16000, subtype="PCM_16")
        (folder / f"06f8adb5-{i}.txt").write_text("привет как дела\n")
    held = workdir / "held.txt"
    held.write_text("# the board's test clips\n" + content_key(read_clip(str(folder / "06f8adb5-1.wav"))) + "\n")
    rows = build.sova(workdir / "RuDevices", "sova-rudevices", held)["sova-rudevices"]
    assert [Path(r["audio"]).name for r in rows] == ["06f8adb5-0.wav", "06f8adb5-2.wav"]
    with pytest.raises(FileNotFoundError):                         # RuDevices is never built without the list
        build.sova(workdir / "RuDevices", "sova-rudevices", workdir / "missing.txt")
    assert len(build.sova(workdir / "RuDevices", "sova-ruaudiobooksdevices", None)["sova-ruaudiobooksdevices"]) == 3


def test_the_committed_list_of_the_boards_sova_clips_is_whole():
    keys = build.held_out_keys(build.HELD_OUT["sova-rudevices"])
    assert len(keys) == 5793 and all(len(k) == 20 for k in keys)   # the 5,799 test rows hold 5,793 different clips


def test_a_long_session_is_converted_to_a_wav_that_can_pass_4_gb(workdir, monkeypatch):
    """A 16 kHz 16-bit WAV holds 37.28 hours, and three pinned Knesset sessions are longer. ffmpeg's
    plain WAV of one cannot be read past that point; -rf64 auto writes RF64 when it is needed."""
    import subprocess

    seen = []
    source = workdir / "audio.m4a"
    source.write_bytes(b"x")

    def fake_run(command, check):
        seen.append(command)
        Path(command[-1]).write_bytes(b"RIFF")

    monkeypatch.setattr(subprocess, "run", fake_run)
    monkeypatch.setattr("shutil.which", lambda name: "/usr/bin/ffmpeg" if name == "ffmpeg" else None)
    build.to_wav(source)
    assert seen[0][seen[0].index("-rf64") + 1] == "auto"


def test_knesset_session_with_m4a_and_aligned_segments(workdir):
    import shutil
    import subprocess

    session = workdir / "knesset" / "100068"
    session.mkdir(parents=True)
    sf.write(str(session / "source.wav"), np.concatenate([speechlike(20.0, 1), speechlike(25.0, 2)]), 16000)
    if shutil.which("ffmpeg"):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(session / "source.wav"), str(session / "audio.m4a")], check=True)
    elif shutil.which("afconvert"):
        subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", str(session / "source.wav"), str(session / "audio.m4a")], check=True)
    else:
        pytest.skip("no ffmpeg or afconvert to make an M4A")
    (session / "source.wav").unlink()
    segments = [{"start": 0.5 + 4 * i, "end": 4.0 + 4 * i, "text": f"משפט {i}"} for i in range(10)]   # 0.5 .. 40 s
    segments.append({"start": 43.0, "end": 44.5, "text": "סוף"})                                   # after a 3 s gap
    (session / "transcript.aligned.json").write_text(json.dumps({"segments": segments}, ensure_ascii=False))
    rows = build.knesset(workdir / "knesset", None)["ivrit-knesset-plenums"]
    assert (session / "audio.wav").exists()
    assert [round(r["duration"], 2) for r in rows] == [27.5, 11.5, 1.5]       # clips of at most 30 s, a gap splits
    assert rows[0]["text"].startswith("משפט 0") and rows[-1]["text"] == "סוף" and rows[-1]["offset"] == 43.0
    assert {r["recording"] for r in rows} == {"knesset:100068"}
    readable(rows)


def test_knesset_leaves_out_segments_the_alignment_gave_no_length(workdir):
    """In the real files (ivrit-ai/knesset-plenums at 2f2a77b7) many aligned segments start and end at
    the same time: 6 of 441 in session 85703 and 5,646 of 5,694 in session 111479."""
    session = workdir / "knesset" / "111479"
    session.mkdir(parents=True)
    sf.write(str(session / "audio.wav"), speechlike(30.0, 3), 16000, subtype="PCM_16")
    (session / "audio.m4a").write_bytes(b"older than the wav, so it is not converted again")
    import os
    os.utime(session / "audio.m4a", (1, 1))
    segments = [{"start": 5.0, "end": 5.0, "text": " ."}, {"start": 5.0, "end": 7.5, "text": " לקריאה ראשונה,"},
                {"start": 7.5, "end": 7.5, "text": " מטעם הכנסת,"}, {"start": 7.5, "end": 9.0, "text": " הצעת חוק"}]
    (session / "transcript.aligned.json").write_text(json.dumps(
        {"text": "", "segments": segments, "language": "he", "ori_dict": {}, "regroup_history": "", "nonspeech_sections": []},
        ensure_ascii=False))
    rows = build.knesset(workdir / "knesset", None)["ivrit-knesset-plenums"]
    assert [(r["offset"], r["duration"], r["text"]) for r in rows] == [(5.0, 4.0, "לקריאה ראשונה, הצעת חוק")]


def fleurs_folder(root: Path, lang: str, splits: dict) -> Path:
    """<root>/<lang>/<split>.tsv and audio/<split>/<file>, as FLEURS unpacks: no header, seven columns."""
    folder = root / lang
    for split, rows in splits.items():
        (folder / "audio" / split).mkdir(parents=True, exist_ok=True)
        lines = []
        for number, (sentence, name, text) in enumerate(rows):
            sf.write(str(folder / "audio" / split / name), speechlike(1.0, number), 16000, subtype="FLOAT")
            lines.append(f"{sentence}\t{name}\t{text}\t{text.lower()}\t{' '.join(text.lower())}\t16000\tFEMALE\n")
        (folder / f"{split}.tsv").write_text("".join(lines), encoding="utf-8")
    return folder


def test_fleurs_dev_is_a_gate_set_of_one_source_per_language(workdir):
    fleurs_folder(workdir, "nl_nl", {"dev": [("11", "101.wav", "Dit is een zin."), ("12", "102.wav", '"Hij zei ""ja"" tegen mij."')],
                                     "train": [("21", "201.wav", "Een andere zin.")],
                                     "test": [("31", "301.wav", "Nog een zin.")]})
    fleurs_folder(workdir, "he_il", {"dev": [("41", "401.wav", "שלום עולם.")]})
    built = build.fleurs_dev(workdir, None)
    assert set(built) == {"fleurs-dev-nl", "fleurs-dev-he"}
    rows = built["fleurs-dev-nl"]
    assert [r["id"] for r in rows] == ["fleurs-dev-nl-101", "fleurs-dev-nl-102"]
    assert all(r["use"] == "test" and r["source"] == "fleurs-dev-nl" and r["language"] == "nl" for r in rows)
    assert rows[1]["text"] == 'Hij zei "ja" tegen mij.' and all("/audio/dev/" in r["audio"] for r in rows)
    readable(rows)
    assert list(build.fleurs_dev(workdir, ["he_il"])) == ["fleurs-dev-he"]


def test_fleurs_train_leaves_out_the_validation_sentences_too(workdir):
    folder = fleurs_folder(workdir, "nl_nl", {
        "train": [("11", "201.wav", "Dit is een zin."), ("12", "202.wav", "Een zin uit de validatie."), ("13", "203.wav", "Een derde zin.")],
        "dev": [("90", "101.wav", "Een zin uit de validatie."), ("13", "102.wav", "Hetzelfde nummer, andere woorden.")],
        "test": [("31", "301.wav", "Nog een zin.")]})
    rows = build.fleurs_train(workdir)["fleurs-train-nl"]
    assert [r["id"] for r in rows] == ["fleurs-train-nl-201"]      # one by its text, one by its FLEURS id
    (folder / "dev.tsv").unlink()
    with pytest.raises(FileNotFoundError):
        build.fleurs_train(workdir)


def test_voxpopuli_parquet_validation_is_a_gate_set(workdir):
    """facebook/voxpopuli at 42f01879 (read on 1 December 2026): <language>/<split>-NNNNN-of-NNNNN.parquet
    with audio_id, language, audio, raw_text, normalized_text, gender, speaker_id, is_gold_transcript, accent."""
    ids = ["20160526-0900-PLENARY-3-en_20160526-10:18:50_2", "20170516-0900-PLENARY-21-en_20170516-22:11:57_24"]
    for split in ("train", "validation"):
        records = [{"audio_id": name, "language": 0, "audio": {"bytes": wav_bytes(1.5, i), "path": f"{name}.wav"},
                    "raw_text": "Many measures have been taken." if i == 0 else "", "normalized_text": "many measures have been taken",
                    "gender": "male", "speaker_id": "None" if i == 0 else "125019", "is_gold_transcript": True, "accent": "None"}
                   for i, name in enumerate(ids)]
        (workdir / "voxpopuli" / "en").mkdir(parents=True, exist_ok=True)
        pq.write_table(pa.Table.from_pylist(records), workdir / "voxpopuli" / "en" / f"{split}-00000-of-00001.parquet")
    built = build.voxpopuli_parquet(sorted((workdir / "voxpopuli" / "en").glob("*.parquet")), workdir / "export")
    assert set(built) == {"voxpopuli-en", "voxpopuli-en-validation"}
    gate = built["voxpopuli-en-validation"]
    assert all(r["use"] == "test" and r["source"] == "voxpopuli-en-validation" for r in gate)
    assert gate[0]["text"] == "Many measures have been taken." and gate[1]["text"] == "many measures have been taken"
    assert gate[0]["id"] == f"vp-{ids[0]}" and "speaker" not in gate[0] and gate[1]["speaker"] == "voxpopuli:125019"
    assert gate[0]["recording"] == "voxpopuli:20160526-0900-PLENARY-3"
    assert built["voxpopuli-en"][0]["use"] == "train"
    readable(gate)
