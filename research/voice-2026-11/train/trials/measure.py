#!/usr/bin/env python3
"""The trial measures that score.py does not give, from the transcripts eval.sh wrote.

    uv run --quiet --with jiwer==4.0.0 python trials/measure.py EVAL_DIR KIND:SET[:FIELD] [KIND:SET ...]
    uv run --quiet --with jiwer==4.0.0 python trials/measure.py hebrew-pairs REFERENCES.jsonl TRANSCRIPTS.jsonl

EVAL_DIR is one model's folder under $TRAIN_ROOT/server/eval/; for each SET it holds SET.jsonl (the
transcripts) and SET.clips.json (the clips, as recognize.py read them). Each KIND:SET writes
EVAL_DIR/SET.KIND.measure.json, which run.py reads.

  hebrew       word errors with label/label_he.py's normalize (no niqqud, no punctuation, quotes
               inside a word removed, lower case) and jiwer 4.0.0, pooled over the set
  kept         step9_score.py's kept: per language, the share of its reference words found in the
               clip's whole output, each output word used once
  edges        cut clips: reference words deleted in a run that touches a cut end (the first
               alignment chunk when the start was cut, the last when the end was), with the
               scorecard's norm and jiwer's alignment; an empty output loses every word
  pieces       the pieces of each file joined in order and scored against the file's reference
               with the scorecard's norm and wer_counts per language, or as `hebrew` for Hebrew files
  punctuation  the scorecard's punctuation_and_case per language: punctuation micro F1 and
               capitals F1
  crowd        one condition of the crowd test (boards/crowd_conditions.py), with the measures of
               boards/crowd_score.py, whose functions are imported: per language the word errors,
               the bad takes (clips with over a quarter of the words wrong), the background words
               per 100 of the speaker's, and the share of clips in the wrong alphabet. For a
               condition where the speaker says nothing (every reference empty): words a minute and
               the share of clips with any word. The counts behind each share are kept, so the rule pools them.
  words        a set scored by word errors, in any language: nothing but the per-clip counts below

Every kind also writes `each`, the counts of every clip (or of every file, for pieces), by language:
{"each": {KIND: {"columns": [...], "rows": {LANGUAGE: [[id, count, ...], ...]}, "groups": {LANGUAGE: [key, ...]}}}}.
run.py draws the set again from these rows, so each check of a rule has a margin (EVAL.md). `groups`
gives, row by row, what is drawn with the clip (intervals.group_key): its speaker where the set names
one, else its sentence, else the clip alone. The word errors of a clip are the
scorecard's: its norm (NFC, lower case, ё as е, runs of letters and digits) and jiwer's alignment, in every
language, with no rule for numbers or spelling. A clip with an empty reference has no reference words, and
every word written on it is an error.

hebrew-pairs scores another model's Hebrew transcripts against a manifest by the same rule; ids
match after the part before the last "-" is dropped from both (fleurs-he-1665 and he-1665).
"""
from __future__ import annotations

import collections
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parent / "label"))
sys.path.insert(0, str(HERE.parent.parent / "boards"))

from intervals import group_key  # noqa: E402
from score import scorecard  # noqa: E402

CARD = scorecard()
DRAW_BY = None          # KIND:SET:FIELD on the command line: the field of this set's clips that names what is drawn together


def table(columns: list[str], rows: dict, by_id: dict) -> dict:
    """by_id: each row's clip (or file), by the id the row starts with, for its group."""
    rows = {language: clips for language, clips in rows.items() if clips}
    return {"columns": columns, "rows": rows,
            "groups": {language: [group_key(by_id.get(row[0]) or {"id": row[0]}, DRAW_BY) for row in clips] for language, clips in rows.items()}}


def clip_errors(reference: str, text: str) -> tuple[int, int]:
    """(errors, reference words) of one clip, as CARD.wer_counts counts them in a set."""
    if not CARD.norm(reference):
        return len(CARD.norm(text).split()), 0
    counts = CARD.wer_counts([(reference, text)])
    return counts["substitutions"] + counts["deletions"] + counts["insertions"], counts["reference_words"]


def seconds_of(clip: dict) -> float:
    return float(clip.get("seconds") or clip.get("duration_seconds") or clip.get("duration") or 0.0)


def words(clips, texts) -> dict:
    """Per clip: errors, reference words, the words written, whether the text is mostly in the other alphabet
    (English and Russian clips only), one for the clip, its seconds, one when the clip has no error at all (a
    draft that needs no edit), and the reference's words in Latin letters with how many of them the text keeps in
    Latin letters (English words inside Russian speech; each written word is used once)."""
    import crowd_score as board

    rows = collections.defaultdict(list)
    for clip in clips:
        if clip["id"] not in texts:
            continue
        text, language = texts[clip["id"]], str(clip.get("language"))
        errors, count = clip_errors(clip.get("reference") or "", text)
        wrong = int(board.wrong_script(text, language)) if language in board.SCRIPT else 0
        written = collections.Counter(CARD.norm(text).split())
        latin = [word for word in CARD.norm(clip.get("reference") or "").split() if any("a" <= letter <= "z" for letter in word)]
        kept = 0
        for word in latin:
            if written[word] > 0:
                written[word] -= 1
                kept += 1
        rows[language].append([clip["id"], errors, count, len(CARD.norm(text).split()), wrong, 1, seconds_of(clip), int(errors == 0),
                               kept, len(latin)])
    columns = ["errors", "words", "written", "wrong_script", "clip", "seconds", "clean", "latin_kept", "latin_words"]
    return {"each": {"words": table(columns, rows, {c["id"]: c for c in clips})}}


def hebrew_counts(pairs: list[tuple[str, str]]) -> dict:
    import jiwer
    from label_he import normalize

    pairs = [(normalize(r), normalize(h)) for r, h in pairs]
    scored = [(r, h) for r, h in pairs if r]
    if not scored:
        return {"clips": len(pairs), "scored": 0, "reference_words": 0, "errors": 0, "wer": None}
    out = jiwer.process_words([r for r, _ in scored], [h for _, h in scored])
    words = out.hits + out.substitutions + out.deletions
    errors = out.substitutions + out.deletions + out.insertions
    return {"clips": len(pairs), "scored": len(scored), "reference_words": words, "errors": errors, "wer": errors / words,
            "substitutions": out.substitutions, "deletions": out.deletions, "insertions": out.insertions,
            "normalization": "label/label_he.py normalize, jiwer 4.0.0"}


def load(folder: Path, name: str) -> tuple[list[dict], dict]:
    clips = json.loads((folder / f"{name}.clips.json").read_text())[name]
    texts = {r["id"]: r["text"] for r in map(json.loads, (folder / f"{name}.jsonl").read_text().splitlines()) if r}
    return clips, texts


def hebrew(clips, texts) -> dict:
    rows = []
    for clip in clips:
        counts = hebrew_counts([(clip["reference"], texts.get(clip["id"], ""))])
        if counts["scored"]:
            rows.append([clip["id"], counts["errors"], counts["reference_words"]])
    return {"he": hebrew_counts([(c["reference"], texts.get(c["id"], "")) for c in clips]),
            "each": {"hebrew": table(["errors", "words"], {"he": rows}, {c["id"]: c for c in clips})}}


def kept(clips, texts) -> dict:
    from step9_score import kept as kept_words

    counts = collections.defaultdict(lambda: {"found": 0, "total": 0})
    losing = collections.Counter()
    rows = collections.defaultdict(list)
    for clip in clips:
        for part in clip["parts"]:
            found, total = kept_words(CARD, part["reference"], texts.get(clip["id"], ""))
            counts[part["language"]]["found"] += found
            counts[part["language"]]["total"] += total
            losing[part["language"]] += bool(total and found / total < 0.5)
            rows[part["language"]].append([clip["id"], found, total])
    return {"kept": dict(counts), "clips_losing_over_half": dict(losing), "clips": len(clips),
            "each": {"kept": table(["found", "total"], rows, {c["id"]: c for c in clips})}}


def edges(clips, texts) -> dict:
    import jiwer

    lost = {"start": 0, "end": 0}
    words = edge_clips = empty = 0
    pairs = []
    rows = collections.defaultdict(list)
    for clip in clips:
        reference, hypothesis = CARD.norm(clip["reference"]), CARD.norm(texts.get(clip["id"], ""))
        if not reference:
            continue
        pairs.append((clip["reference"], texts.get(clip["id"], "")))
        count = len(reference.split())
        words += count
        edge_clips += bool(clip["cut_start"] or clip["cut_end"])
        before = lost["start"] + lost["end"]
        if not hypothesis:
            empty += 1
            lost["end" if clip["cut_end"] else "start"] += count
        else:
            chunks = jiwer.process_words(reference, hypothesis).alignments[0]
            if clip["cut_start"] and chunks[0].type == "delete":
                lost["start"] += chunks[0].ref_end_idx - chunks[0].ref_start_idx
            if clip["cut_end"] and chunks[-1].type == "delete" and not (len(chunks) == 1 and clip["cut_start"]):
                lost["end"] += chunks[-1].ref_end_idx - chunks[-1].ref_start_idx
        rows[str(clip.get("language"))].append([clip["id"], lost["start"] + lost["end"] - before, count])
    return {"edges": {"lost": lost["start"] + lost["end"], "lost_at_start": lost["start"], "lost_at_end": lost["end"],
                      "edge_clips": edge_clips, "reference_words": words, "empty_outputs": empty},
            "all_words": CARD.wer_counts(pairs), "each": {"edges": table(["lost", "words"], rows, {c["id"]: c for c in clips})}}


def pieces(clips, texts) -> dict:
    files = collections.defaultdict(list)
    references, languages = {}, {}
    for clip in clips:
        files[clip["file"]].append((clip["index"], texts.get(clip["id"], "")))
        languages[clip["file"]] = clip["file_language"]
        if "file_reference" in clip:
            references[clip["file"]] = clip["file_reference"]
    out: dict = {"files": {}}
    by_language = collections.defaultdict(list)
    rows = collections.defaultdict(list)
    for name, parts in files.items():
        if name not in references:
            continue
        joined = " ".join(text for _, text in sorted(parts))
        by_language[languages[name]].append((references[name], joined))
        counts = (hebrew_counts if languages[name] == "he" else CARD.wer_counts)([(references[name], joined)])
        out["files"][name] = {"pieces": len(parts), "wer": counts["wer"], "reference_words": counts["reference_words"]}
        if counts["reference_words"]:
            errors = counts["errors"] if "errors" in counts else counts["substitutions"] + counts["deletions"] + counts["insertions"]
            rows[languages[name]].append([name, errors, counts["reference_words"]])
    out["each"] = {"pieces": table(["errors", "words"], rows, {})}   # a row is a file, its pieces joined, and the file is drawn
    for language, pairs in by_language.items():
        if language == "he":
            out[language] = hebrew_counts(pairs)
            continue
        counts = CARD.wer_counts(pairs)
        out[language] = {**counts, "errors": counts["substitutions"] + counts["deletions"] + counts["insertions"]}
    return out


def punctuation(clips, texts) -> dict:
    out = {}
    rows = collections.defaultdict(list)
    for language in sorted({c["language"] for c in clips}):
        pairs = [(c["reference"], texts.get(c["id"], "")) for c in clips if c["language"] == language]
        marks = CARD.punctuation_and_case(pairs)
        out[language] = {"punctuation_f1": marks["punctuation"]["micro_f1"], "capitals_f1": marks["capitalization"]["f1"],
                         "clips": len(pairs), "detail": marks}
        for clip in clips:
            if clip["language"] != language:
                continue
            one = CARD.punctuation_and_case([(clip["reference"], texts.get(clip["id"], ""))])
            marked = [one["punctuation"][mark] for mark in ("comma", "period", "question")]
            rows[language].append([clip["id"], *[sum(m[key] for m in marked) for key in ("tp", "fp", "fn")],
                                   *[one["capitalization"][key] for key in ("tp", "fp", "fn")]])
    return {"punctuation": out, "each": {"punctuation": table(["p_tp", "p_fp", "p_fn", "c_tp", "c_fp", "c_fn"], rows, {c["id"]: c for c in clips})}}


def crowd(clips, texts, name: str) -> dict:
    import crowd_score as board
    import jiwer

    out = {}
    per_clip = collections.defaultdict(list)
    silent = name.startswith("only_") or not any((c.get("reference") or "").strip() for c in clips)
    for language in ("en", "ru"):
        rows = [c for c in clips if c["language"] == language and c["id"] in texts]
        if not rows:
            continue
        if silent:
            counts = [len(board.words(CARD, texts[c["id"]])) for c in rows]
            minutes = sum(c["seconds"] for c in rows) / 60.0
            out[language] = {"clips": len(rows), "words": sum(counts), "minutes": minutes, "words_per_minute": sum(counts) / minutes,
                             "clips_with_words": sum(count > 0 for count in counts) / len(rows)}
            per_clip[language] = [[c["id"], count, c["seconds"], 1] for c, count in zip(rows, counts)]
            continue
        pairs = [(c["reference"], texts[c["id"]]) for c in rows]
        each = [jiwer.wer(CARD.norm(reference) or "-", CARD.norm(output) or "-") for reference, output in pairs]
        words = sum(len(board.words(CARD, c["reference"])) for c in rows)
        bad = sum(rate > board.BAD_TAKE for rate in each)
        behind = [board.intruded(CARD, texts[c["id"]], c["reference"], c["background"]) for c in rows]
        wrong = [int(board.wrong_script(texts[c["id"]], language)) for c in rows]
        out[language] = {"clips": len(rows), "wer": CARD.wer_counts(pairs)["wer"], "bad": bad, "bad_takes": bad / len(rows),
                         "background_words": sum(behind), "reference_words": words, "intruded": 100.0 * sum(behind) / words,
                         "wrong_script": sum(wrong) / len(rows)}
        per_clip[language] = [[c["id"], *clip_errors(*pair), int(rate > board.BAD_TAKE), intruded, script, 1, c["seconds"]]
                              for c, pair, rate, intruded, script in zip(rows, pairs, each, behind, wrong)]
    columns = ["written", "seconds", "clip"] if silent else ["errors", "words", "bad", "background_words", "wrong_script", "clip", "seconds"]
    return {"crowd": out, "each": {"crowd": table(columns, per_clip, {c["id"]: c for c in clips})}}


KINDS = {"hebrew": hebrew, "kept": kept, "edges": edges, "pieces": pieces, "punctuation": punctuation, "crowd": crowd, "words": words}


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    if argv[0] == "hebrew-pairs":
        references = {r["id"].rsplit("-", 1)[-1]: r["text"] for r in map(json.loads, Path(argv[1]).read_text().splitlines()) if r}
        transcripts = {r["id"].rsplit("-", 1)[-1]: r["text"] for r in map(json.loads, Path(argv[2]).read_text().splitlines()) if r}
        result = hebrew_counts([(references[k], transcripts.get(k, "")) for k in sorted(references)])
        result["missing_transcripts"] = len(set(references) - set(transcripts))
        print(json.dumps(result, indent=1))
        return 0
    folder = Path(argv[0])
    global DRAW_BY
    for item in argv[1:]:
        kind, name, *by = item.split(":")
        DRAW_BY = by[0] if by else None
        clips, texts = load(folder, name)
        result = crowd(clips, texts, name) if kind == "crowd" else KINDS[kind](clips, texts)
        (folder / f"{name}.{kind}.measure.json").write_text(json.dumps(result, indent=1, ensure_ascii=False) + "\n")
        shown = {k: v for k, v in result.items() if k not in ("files", "detail", "each")}
        counted = sum(len(rows) for kind_rows in result["each"].values() for rows in kind_rows["rows"].values())
        print(f"{folder.name} {name} {kind}: {counted} per-clip rows " + json.dumps(shown, ensure_ascii=False, default=str)[:300], flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
