#!/usr/bin/env python3
"""Compare cached development transcripts. No audio, output text or decisions to ship."""
import argparse
import hashlib
import json
import math
import re
import sys
import unicodedata
from pathlib import Path

import jiwer

VOICE = Path(__file__).resolve().parents[2] / "voice-2026-11"
sys.path.insert(0, str(VOICE / "boards"))
from crowd_score import intruded, scorecard  # noqa: E402
import margins  # noqa: E402

CARD = scorecard()
# Same letter ranges as is_greek_letter in engine/src/ore.c.
LETTER = r"[\u0386\u0388-\u038A\u038C\u038E-\u03A1\u03A3-\u03CE\u1F00-\u1FFF]"
SIGMA = re.compile(rf"(?<={LETTER})σ(?!{LETTER})")


def strict(text, output=True):
    """Match the app on output only. Keep accents. Never supply missing letters."""
    if output:
        text = SIGMA.sub("ς", text)
    return re.sub(r"[^\w\s]", " ", unicodedata.normalize("NFC", text).lower()).split()


def duration(seconds):
    if type(seconds) not in (int, float) or not math.isfinite(seconds) or seconds <= 0:
        raise ValueError("Duration must be a positive finite number")
    return seconds


def transcripts(items):
    result = {}
    for item in items:
        text = item.get("text")
        if "decoded_seconds" in item:
            duration(item["decoded_seconds"])
        if (item.get("error") or item.get("failed") or item.get("missing")
                or item.get("status", "ok") not in ("ok", "success")
                or item.get("returncode", 0) != 0 or item.get("exit_code", 0) != 0
                or not isinstance(text, str) or text.strip() in ("UNREADABLE", "FAILED")
                or item["id"] in result):
            raise ValueError("Invalid decode or duplicate clip")
        result[item["id"]] = text
    return result


def error_counts(reference, hypothesis):
    result = jiwer.process_words(" ".join(reference), " ".join(hypothesis))
    missing = 0
    for ch in result.alignments[0]:
        if ch.type == "substitute":
            pairs = zip(reference[ch.ref_start_idx:ch.ref_end_idx], hypothesis[ch.hyp_start_idx:ch.hyp_end_idx])
            missing += sum(word == hyp + "ς" for word, hyp in pairs)
    return dict(deleted=result.deletions, replaced=result.substitutions, inserted=result.insertions,
                sigma_dropped=missing)


def medoid(hypotheses):
    """Pick a whole hypothesis closest to the others, using no reference."""
    cost = [0] * len(hypotheses)
    for i, a in enumerate(hypotheses):
        for j in range(i):
            counts = error_counts(a, hypotheses[j])
            distance = counts["deleted"] + counts["inserted"] + counts["replaced"]
            cost[i] += distance
            cost[j] += distance
    return cost.index(min(cost))


def audit(rows, outputs, metric, quiet=None):
    """Errors and 95% grouped intervals. Score exactly the predeclared rows."""
    ids = {row["id"] for row in rows}
    if not ids or len(ids) != len(rows) or any(set(h) != ids for h in outputs.values()):
        raise ValueError("Clips must be unique, nonempty and identical across models")
    spoken = metric in ("wer", "greek")
    scale = 100 if spoken else 60
    models = list(outputs)
    groups, denom, errors, kinds = [], [], [], []
    for row in rows:
        key = row["id"]
        texts = [h[key] for h in outputs.values()]
        ref = row.get("reference", "")
        group = row.get("speaker") or row.get("sentence") or row.get("source") or CARD.norm(ref) or key
        if metric == "silent" and len(row.get("background", [])) == 1:
            # Only the neighbour is audible. The absent owner's sentence does not link clips.
            group = CARD.norm(row["background"][0]["text"]) or key
        groups.append(group)
        hyp = [strict(t) if metric == "greek" else CARD.norm(t).split() for t in texts]
        if spoken:
            target = strict(ref, output=False) if metric == "greek" else CARD.norm(ref).split()
            denom.append(len(target))
            counts = [error_counts(target, pred) for pred in hyp]
            wrong = [c["deleted"] + c["replaced"] + c["inserted"] for c in counts]
            detail = {k: v for k, v in counts[0].items() if metric == "greek" or k != "sigma_dropped"}
        else:
            denom.append(duration(row["seconds"]))
            wrong = [CARD.invented_words(t)[0] if metric == "sounds" else len(h) for t, h in zip(texts, hyp)]
            detail = {"invented" if metric == "sounds" else "while_silent": wrong[0]}
        if denom[-1] <= 0:
            raise ValueError("Empty reference or zero duration")
        if "background" in row:
            detail["background_matches"] = intruded(CARD, texts[0], ref, row["background"])
            if spoken and quiet is not None:
                detail["quiet_matches"] = intruded(CARD, quiet[row["source_id"]], ref, row["background"])
        kinds.append(detail)
        errors.append(wrong + [min(wrong), wrong[medoid(hyp)]])

    def stat(values):
        value, ci = margins.ratio(values, denom, scale, groups)
        return {"count": sum(values), "value": round(value, 3), "ci": [round(x, 3) for x in ci]}

    def gap(base, candidate):
        g = margins.gap(base, denom, candidate, denom, scale, groups)
        return {"delta": round(g["gap"], 3), "ci": [round(x, 3) for x in g["margin"]]}

    cols = dict(zip(models + ["oracle", "medoid"], zip(*errors)))
    best = min(models, key=lambda x: sum(cols[x]))
    out = {k: stat(v) for k, v in cols.items()}
    out.update(clips=len(rows), groups=len(set(groups)), unit="WER %" if spoken else "words/min",
               denominator=round(sum(denom), 3), best_single=best,
               v3_errors={k: stat([d[k] for d in kinds]) for k in kinds[0]},
               vs_v3={k: gap(cols["v3"], v) for k, v in cols.items() if k != "v3"},
               oracle_vs_best=gap(cols[best], cols["oracle"]))
    if quiet and spoken and all("source_id" in row for row in rows):
        matched = [error_counts(CARD.norm(r["reference"]).split(), CARD.norm(quiet[r["source_id"]]).split())
                   for r in rows]
        fields = ("deleted", "replaced", "inserted")
        out["noise_delta"] = {k: gap([d[k] for d in matched], [d[k] for d in kinds]) for k in fields}
        out["noise_delta"]["total"] = gap([sum(d[k] for k in fields) for d in matched], cols["v3"])
    if metric == "greek":
        out["remix_vs_blend"] = gap(cols["blend"], cols["remix"])
        out["sigma_dropped"] = {}
        for name, h in outputs.items():
            drops = [error_counts(strict(r["reference"], False), strict(h[r["id"]]))["sigma_dropped"] for r in rows]
            out["sigma_dropped"][name] = stat(drops)
    return out


def lines(path):
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def greek_by_file(rows, items):
    """Match earlier IDs to the original audio stem, never by row position."""
    index = {Path(r["path"]).stem: r["id"] for r in rows}
    keys = [item["id"].rsplit("-", 1)[-1] for item in items]
    if len(index) != len(rows) or set(keys) != set(index) or len(keys) != len(index):
        raise ValueError("Greek clips do not match unique audio files")
    return transcripts(dict(item, id=index[k]) for item, k in zip(items, keys))


def compare(voice, remix, greek2, greek2_by_file):
    root, screen = voice / "v45/board14", voice / "v45/step2c/screen"
    full = {"v3": root / "shipped-v3-q4", "blend": root / "winner-v4-layer-u50c20v30-v3head"}
    extra = {"unified": screen / "v4-unified-pure", "cleanear": screen / "v4-clean-ear-pure", "remix": remix}
    hashes = {}

    def record(path):
        hashes[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
        return path

    def answers(folder, key):
        return transcripts(lines(record(folder / (key + ".jsonl"))))

    def inputs(name):
        return json.loads(record(voice / "boards" / name / "inputs.json").read_text())

    report = {}
    crowd, svq = inputs("crowd-gate"), inputs("svq")
    clean = answers(full["v3"], "fleurs_full")
    refs = json.loads(record(voice / "scorecard-root/scorecard-inputs.json").read_text())["fleurs_full"]
    by_id = {r["id"]: r["reference"] for r in refs}
    for key in ["babble4_5", "far1_5"]:
        for row in crowd[key]:
            row["source_id"] = row["id"].split("-", 1)[1]
    overlap = inputs("talkover700")["clips"]
    for row in overlap:
        row["background"] = [{"text": by_id[row["interferer_id"]]}]

    def suite(name, key, clips, metric="wer", subset=False):
        folders = dict(full)
        if subset or metric == "greek":
            folders.update(extra)
        data = {n: answers(folder, key) for n, folder in folders.items()}
        if metric == "greek" and greek2:
            if greek2_by_file:
                data["greek2_mac"] = greek_by_file(clips, lines(record(greek2 / "fleurs_el.jsonl")))
            else:
                data["greek2"] = answers(greek2, key)
        for n, h in data.items():
            expected = clips
            if subset and n in extra:
                expected = []
                for lang in ("en", "ru"):
                    expected.extend([r for r in clips if r["language"] == lang][:100])
            if set(h) != {r["id"] for r in expected}:
                raise ValueError(f"{name} {n} has mismatched clip IDs")
        for lang in sorted({r.get("language", "all") for r in clips}):
            rows = [r for r in clips if r.get("language", "all") == lang]
            if subset:
                rows = rows[:100]
            outputs = {n: {r["id"]: h[r["id"]] for r in rows} for n, h in data.items()}
            use_clean = clean if "background" in rows[0] and metric == "wer" else None
            report[name + "_" + lang] = audit(rows, outputs, metric, quiet=use_clean)

    for name, key in [("N1", "babble4_5"), ("N3", "only_babble4"), ("N5", "only_far1"), ("N6_far1", "far1_5")]:
        silent = key.startswith("only_")
        suite(name, "crowd-gate-" + key, crowd[key], "silent" if silent else "wer")
        if silent:
            suite(name + "_screen", "crowd-gate-" + key, crowd[key], "silent", subset=True)
    for lang in ("en", "ru"):
        key = lang + "_background_speech_gate"
        suite("N2", "svq-" + key, svq[key])
    suite("N4", "nospeech-recorded", inputs("nospeech")["recorded"], "sounds")
    suite("N6_talkover_screen", "talkover700", overlap, subset=True)
    suite("quiet_screen", "fleurs_full", refs, subset=True)
    suite("greek", "fleurs_el", lines(record(voice / "boards/el-test/manifest.jsonl")), "greek")
    return {"scope": "Development only. Historical decoders and audio hashes unverified.",
            "missing": ["N6 voice5 withheld for the judge", "No release or installed-app comparison"],
            "sha256": hashes, "results": report}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--voice", type=Path, required=True)
    parser.add_argument("--remix", type=Path, required=True)
    parser.add_argument("--greek2", type=Path)
    parser.add_argument("--greek2-by-file", action="store_true", help="legacy IDs ending in the audio stem")
    args = parser.parse_args()
    if args.greek2_by_file and not args.greek2:
        parser.error("--greek2-by-file requires --greek2")
    print(json.dumps(compare(args.voice, args.remix, args.greek2, args.greek2_by_file), indent=2))
