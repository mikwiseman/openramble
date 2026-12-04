"""audit.py on small folders made here. No model runs: the third model's texts are already there."""
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import audit  # noqa: E402
import teachers  # noqa: E402


def write(path: Path, rows) -> None:
    path.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))


@pytest.fixture
def no_model(monkeypatch):
    def refuse(*args, **kwargs):
        raise AssertionError("a model was run")

    monkeypatch.setattr(teachers, "run_cli", refuse)


def test_the_most_doubtful_kept_clip_comes_first(tmp_path, no_model):
    write(tmp_path / "train.jsonl", [
        {"id": "same", "audio": "/x/same.wav", "duration": 3.0, "text": "We moved the release to Friday."},
        {"id": "one-word", "audio": "/x/one.wav", "duration": 3.0, "text": "We moved the release to Friday."},
        {"id": "far", "audio": "/x/far.wav", "duration": 3.0, "text": "Open the settings page."}])
    write(tmp_path / "ultra.jsonl", [{"id": "same", "text": "we moved the release to friday"},
                                     {"id": "one-word", "text": "We moved the release to Sunday."},
                                     {"id": "far", "text": "Hope and the sitting stage"}])
    summary = audit.audit(tmp_path, "en", None, "auto", 16)
    rows = [json.loads(line) for line in (tmp_path / "audit.jsonl").read_text().splitlines()]
    assert [row["id"] for row in rows] == ["far", "one-word", "same"]
    assert [row["disagreement"] for row in rows] == [1.0, round(1 / 6, 4), 0.0]
    assert rows[0]["heard"] == "Hope and the sitting stage" and rows[0]["label"] == "Open the settings page."
    assert rows[0]["model"] == "parakeet-ultra-Q4_K_M" and summary["clips"] == 3 and summary["clips_that_differ"] == 2


def test_hebrew_takes_another_model_and_compares_as_the_hebrew_rule_does(tmp_path, no_model):
    write(tmp_path / "train.jsonl", [{"id": "a", "audio": "/x/a.wav", "duration": 2.0, "text": 'צה"ל הודיע, שלום עולם.'},
                                     {"id": "b", "audio": "/x/b.wav", "duration": 2.0, "text": "ערב טוב לכולם"}])
    model = teachers.gguf_path(audit.MODELS["he"])
    write(tmp_path / f"audit-{model.stem}.jsonl", [{"id": "a", "text": "צהל הודיע שלום עולם"}, {"id": "b", "text": "ערב טוב"}])
    audit.audit(tmp_path, "he", None, "auto", 16)
    rows = [json.loads(line) for line in (tmp_path / "audit.jsonl").read_text().splitlines()]
    assert [(row["id"], row["disagreement"]) for row in rows] == [("b", round(1 / 3, 4)), ("a", 0.0)]
    assert audit.MODELS["he"] not in ("parakeet-he", "parakeet-ultra")


def test_russian_folds_yo_and_an_empty_text_is_full_disagreement(tmp_path, no_model):
    write(tmp_path / "train.jsonl", [{"id": "a", "audio": "/x/a.wav", "duration": 2.0, "text": "Всё ещё идёт дождь."},
                                     {"id": "b", "audio": "/x/b.wav", "duration": 2.0, "text": "Привет, как дела?"}])
    write(tmp_path / "ultra.jsonl", [{"id": "a", "text": "все еще идет дождь"}, {"id": "b", "text": ""}])
    audit.audit(tmp_path, "ru", None, "auto", 16)
    rows = {row["id"]: row["disagreement"] for row in map(json.loads, (tmp_path / "audit.jsonl").read_text().splitlines())}
    assert rows == {"a": 0.0, "b": 1.0}
