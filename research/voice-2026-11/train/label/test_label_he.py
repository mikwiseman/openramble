"""label_he.py's own steps on small files made here: reading a clip's piece of a long recording, and
the rule that compares the two teachers. No model runs."""
import json
import sys
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parent))

import label_he  # noqa: E402


def recording(path: Path, seconds: float, rate: int = 16000) -> np.ndarray:
    """A ramp, so every sample says where in the file it came from."""
    wave = (np.arange(int(seconds * rate)) % 20000 / 32768).astype(np.float32)
    sf.write(str(path), wave, rate, subtype="PCM_16")
    return sf.read(str(path), dtype="float32")[0]


def test_a_clip_is_read_as_its_own_piece_and_never_as_the_whole_recording(tmp_path):
    whole = recording(tmp_path / "audio.wav", 60.0)

    def no_whole_file(path):
        raise AssertionError("the whole recording was decoded for one clip")

    clip = {"id": "knesset-1-00003", "path": str(tmp_path / "audio.wav"), "offset": 41.5, "duration": 7.25}
    wave = label_he.clip_wave(clip, no_whole_file)
    assert wave.dtype == np.float32 and len(wave) == int(7.25 * 16000)
    assert np.array_equal(wave, whole[int(41.5 * 16000): int(41.5 * 16000) + len(wave)])


def test_a_whole_file_clip_is_read_whole_and_another_rate_becomes_16_khz(tmp_path):
    whole = recording(tmp_path / "clip.wav", 2.0)
    assert np.array_equal(label_he.clip_wave({"id": "a", "path": str(tmp_path / "clip.wav")}, None), whole)
    recording(tmp_path / "clip8.wav", 2.0, rate=8000)
    assert len(label_he.clip_wave({"id": "b", "path": str(tmp_path / "clip8.wav"), "duration": 2.0}, None)) == 32000


def test_a_file_soundfile_cannot_read_falls_back_to_the_decoder(tmp_path):
    (tmp_path / "audio.m4a").write_bytes(b"not something soundfile reads")
    decoded = np.arange(16000 * 10, dtype=np.float32)
    clip = {"id": "c", "path": str(tmp_path / "audio.m4a"), "offset": 2.0, "duration": 3.0}
    wave = label_he.clip_wave(clip, lambda path: decoded)
    assert np.array_equal(wave, decoded[32000:80000])


def test_agree_keeps_a_clip_within_the_limit_and_says_why_it_drops_the_rest(tmp_path):
    clips = [{"id": name, "path": f"/x/{name}.wav", "duration": 2.0, "source": "ivrit-knesset-plenums",
              "license": "ivrit.ai-license", "use": "train"} for name in ("same", "differ", "empty", "missing")]
    rows = lambda pairs: "".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in pairs)  # noqa: E731
    (tmp_path / "whisper.jsonl").write_text(rows([("same", "שלום עולם, מה שלומך?"), ("differ", "שלום עולם מה שלומך"), ("empty", " ")]))
    (tmp_path / "parakeet.jsonl").write_text(rows([("same", "שלום עולם מה שלומך"), ("differ", "ערב טוב לכולם"), ("empty", "שלום")]))
    summary = label_he.agree(clips, tmp_path, tmp_path / "whisper.jsonl", 0.20)
    kept = [json.loads(line) for line in (tmp_path / "train.jsonl").read_text().splitlines()]
    assert [r["id"] for r in kept] == ["same"] and kept[0]["text"] == "שלום עולם, מה שלומך?" and kept[0]["use"] == "train"
    assert summary["dropped"] == {"differ": 1, "empty": 1, "not labelled yet": 1}
    assert summary["kept_hours"] == pytest.approx(2.0 / 3600)


def study(name: str):
    sys.path.insert(0, str(Path(__file__).resolve().parent / "study"))
    return __import__(name)


def folder(tmp_path, clips):
    """clips: (id, seconds, the teacher's text, the check model's text, a person's text)."""
    rows = lambda items: "".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items)  # noqa: E731
    (tmp_path / "labels").mkdir()
    (tmp_path / "clips.jsonl").write_text(rows({"id": i, "audio": f"/x/{i}.wav", "duration": s, "text": human, "language": "he"}
                                               for i, s, _, _, human in clips))
    (tmp_path / "labels" / "whisper.jsonl").write_text(rows({"id": i, "text": t} for i, _, t, _, _ in clips))
    (tmp_path / "labels" / "parakeet.jsonl").write_text(rows({"id": i, "text": c} for i, _, _, c, _ in clips))


CLIPS = [("knesset-1-00000", 4.0, "שלום עולם מה שלומך", "שלום עולם מה שלומך", "שלום עולם מה שלומך"),
         ("knesset-1-00001", 10.0, "אני מתכבד לפתוח את ישיבת הכנסת", "אני מתכבד לפתוח את הישיבה", "אני מתכבד לפתוח את ישיבת הכנסת היום"),
         ("knesset-2-00000", 20.0, "", "ערב טוב", "ערב טוב"),
         ("knesset-2-00001", 6.0, "חברי הכנסת 12 הצעות", "תודה רבה לכולם", "חברי הכנסת שתים עשרה הצעות")]


def test_the_hebrew_yield_counts_hours_kept_by_length_and_says_what_was_dropped(tmp_path):
    yield_he = study("yield_he")
    folder(tmp_path, CLIPS)
    clips = yield_he.read(tmp_path / "clips.jsonl", tmp_path / "labels")
    base = yield_he.rule(clips, 0.20)
    assert base["pieces"] == 1 and base["kept_hours"] == pytest.approx(4.0 / 3600)
    assert base["kept_share_of_hours"] == pytest.approx(0.1) and base["kept_share_by_length"]["15 to 40 s"] == 0.0
    assert yield_he.rule(clips, 0.30)["pieces"] == 2               # the second clip differs in 7 of 25 letters
    gone = yield_he.dropped(clips, 0.20)
    assert gone["clips"] == 3 and gone["of_them"]["the teacher wrote nothing"] == 1
    assert gone["of_them"]["the teacher wrote a digit"] == 1 and gone["of_them"]["a close miss, 0.20 to 0.30"] == 1


def test_hebrew_label_quality_is_the_kept_labels_word_errors_against_a_persons_text(tmp_path):
    quality = study("label_quality")
    folder(tmp_path, CLIPS)
    clips = [json.loads(line) for line in (tmp_path / "clips.jsonl").read_text().splitlines()]
    result = quality.report_he(clips, tmp_path / "labels")
    assert result["clips"] == 4 and result["rules"]["cer_0.20"]["kept_clips"] == 1
    assert result["rules"]["cer_0.20"]["label_errors_on_kept"] == 0.0
    assert result["rules"]["cer_0.30"]["label_errors_on_kept"] == pytest.approx(1 / 11)     # one word of eleven is missing
    assert result["rules"]["cer_0.20"]["empty_labels"] == 1
