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
    assert len(built) == 4 and all(r["use"] == "test" for rows in built.values() for r in rows)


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
    readable(punctuated)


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
    for split in ("train", "test"):
        folder = workdir / "ami" / "ihm"
        folder.mkdir(parents=True, exist_ok=True)
        records = [{"meeting_id": "EN2001a", "audio_id": f"AMI_EN2001a_H00_{split}_{i}", "text": "OKAY SO WE START",
                    "audio": {"bytes": wav_bytes(1.0, i), "path": None}, "begin_time": 1.0, "end_time": 2.0,
                    "microphone_id": "H00", "speaker_id": "MEE068"} for i in range(2)]
        pq.write_table(pa.Table.from_pylist(records), folder / f"{split}-00000-of-00001.parquet")
    built = build.ami(sorted((workdir / "ami" / "ihm").glob("*.parquet")), workdir / "export")
    assert set(built) == {"ami-ihm", "ami-ihm-test"} and built["ami-ihm-test"][0]["use"] == "test"
    assert built["ami-ihm"][0]["text"] == "okay so we start"
    readable(built["ami-ihm"])


def test_peoples_speech_layout_and_labels(workdir):
    records = [{"id": f"talk_SLASH_part/{i}.flac", "audio": {"bytes": wav_bytes(1.5, i), "path": f"{i}.flac"},
                "duration_ms": 1500, "text": "hello there"} for i in range(3)]
    path = workdir / "clean" / "train-00000-of-00804.parquet"
    path.parent.mkdir(parents=True)
    pq.write_table(pa.Table.from_pylist(records), path)
    rows = build.peoples_speech([path], workdir / "export", None)["peoples-speech"]
    assert len(rows) == 3 and rows[0]["duration"] == 1.5 and "/" not in Path(rows[0]["audio"]).name
    readable(rows)
    labels = workdir / "labels.jsonl"
    labels.write_text(json.dumps({"id": "talk_SLASH_part/1.flac", "text": "Hello there."}) + "\n")
    taught = build.peoples_speech([path], workdir / "export", labels)["peoples-speech"]
    assert [r["text"] for r in taught] == ["Hello there."]


def test_ruls_layout(workdir):
    for split in ("train", "test"):
        folder = workdir / "ruls" / split / "audio" / "1234"
        folder.mkdir(parents=True)
        sf.write(str(folder / "utt1.wav"), speechlike(1.0, 1), 16000)
        (workdir / "ruls" / split / "manifest.json").write_text(json.dumps(
            {"audio_filepath": "audio/1234/utt1.wav", "duration": 1.0, "text": "привет мир"}, ensure_ascii=False) + "\n")
    train = build.ruls(workdir / "ruls", "train")["ruls"]
    test = build.ruls(workdir / "ruls", "test")["ruls-test"]
    assert train[0]["use"] == "train" and test[0]["use"] == "test" and train[0]["text"] == "привет мир"
    readable(train + test)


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
    readable(rows)
