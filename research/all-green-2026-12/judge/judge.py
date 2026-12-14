#!/usr/bin/env python3
"""Stage 1. Engine and archived teacher comparisons are diagnostic only."""
from __future__ import annotations

import argparse
import datetime
import json
import importlib.metadata
import math
import os
import re
import sys
import time
from pathlib import Path

from decode import decode, key, save, sha

HERE = Path(__file__).resolve().parent
RESEARCH = HERE.parents[1] / "voice-2026-11"
sys.path.insert(0, str(RESEARCH / "boards"))
import gate_report as gate  # noqa: E402
import margins  # noqa: E402

gate.CARD = gate.scorecard()
if importlib.metadata.version("jiwer") != "4.0.0":
    raise RuntimeError("The frozen scorecard requires jiwer==4.0.0")
SCORER = key([sha(p) for p in (gate.CARD.__file__, gate.__file__, margins.__file__,
                               margins.intervals.__file__, __file__)] + ["jiwer==4.0.0"])
COHORTS = {
    "N1": ("crowd", "babble4_5", 200),
    "N2": ("svq", "{lang}_background_speech_test", 1491),
    "N3": ("crowd", "only_babble4", 200),
    "N4": ("nospeech", "recorded", 2000),
    "N4d": ("nospeech", "recorded", 175),
    "N5": ("crowd", "only_far1", 200),
    "N6": ("noise", "voice5", 200),
    "N6a": ("crowd", "far1_5", 200),
    "N6b": ("talkover700", "clips", 700),
    **{f"X{n}": ("mixes", f"N{n}", 125) for n in ("1", "3", "5", "6", "6a")},
    "quiet": ("fleurs", "fleurs", 200),
    "switch": ("codeswitch", "clips", 150),
    "other": ("fleurs", "other", 1100),
}
# These frozen manifests include speaker IDs, original references and audio paths.
INPUTS = {
    "codeswitch": "4ebb77042765dec0017603541606223062b464726bd23c490dc9eb69804d07f2",
    "noise": "d8b99b5f4ddb1405b06f4671e210be1b9be3c9f4d5aedb21545c5ce27ca5bc37",
    "crowd": "d174d9b30e3d5b604035a21f0045219940112573910d7523ade6fdc3a9ce3ee7",
    "svq": "006baca68954802f949d7320b40999ae0b51bd1769cfd591af3950311ba5ecfb",
    "nospeech": "cdcb3cb4d3c8fe8e6fe1e859ae09d39bc0e93e79add67d38285373b6febc2402",
    "talkover700": "de5e96b8cb765c8aef9acddf4e6d2c69d8b312ca97b742bbb2cb859cb80f7008",
}
TEACHERS = {
    "apple-dictationtranscriber": "Apple Dictation",
    "apple-dictationtranscriber-live": "Apple Dictation live",
    "phone-apple-speechtranscriber": "Apple Speech",
    "fluid-speech-pro": "FluidVoice Pro",
    "fluid-speech-mini-onnx": "FluidVoice Mini",
    "thewhisper-large-v3-turbo": "TheStage",
    "whisper-large-v3": "Whisper large v3",
    "whisper-large-v3-turbo": "Whisper turbo",
    "parakeet-v3": "Parakeet v3",
    "cohere-transcribe-2.0": "Cohere 2",
    "cohere-transcribe": "Cohere",
    "qwen3-asr-1.7b": "Qwen3 ASR",
}


def index_rows(rows):
    by_id = {}
    for row in rows:
        if not row.get("id") or row["id"] in by_id:
            raise ValueError("Missing or repeated clip ID")
        by_id[row["id"]] = row
    return by_id


def validate(clips, outputs, *, historical=False):
    """A missing response is never an empty transcript. Keep fixed order for pairing."""
    if not clips or set(index_rows(clips)) != set(outputs):
        raise ValueError("Incomplete or unexpected clip set")
    result = []
    for clip in clips:
        row = outputs[clip["id"]]
        text = row.get("text")
        if (row.get("id") != clip["id"] or row.get("missing") or row.get("error") or row.get("failed")
                or not isinstance(text, str)
                or row.get("status", "ok") not in ("ok", "success")
                or text.strip() in ("UNREADABLE", "FAILED")):
            raise ValueError("Invalid response")
        if (not historical or "audio_sha256" in row) and row.get("audio_sha256") != clip["audio_sha256"]:
            raise ValueError("Recording hash mismatch")
        for field in ("exit_code", "returncode"):
            if field in row and (type(row[field]) is not int or row[field] != 0):
                raise ValueError("Invalid process exit status")
        if "decoded_seconds" in row:
            seconds = row["decoded_seconds"]
            if type(seconds) not in (int, float) or seconds <= 0 or not math.isfinite(seconds):
                raise ValueError("Invalid decode duration")
        if "language" in row and row["language"] != clip.get("language"):
            raise ValueError("Language mismatch")
        result.append(text)
    return result


def group(measure, clip):
    if measure.startswith("N4"):
        return gate.group_of("nospeech", clip)
    if clip.get("speaker"):
        return gate.group_of("svq", clip)
    if measure in ("N5", "X5") and len(clip.get("background", [])) == 1:
        # Only the foreground of the neighbour is audible. Cluster its repeated readings.
        return gate.CARD.norm(clip["background"][0]["text"])
    sentence = clip.get("sentence") or clip.get("reference")
    return gate.CARD.norm(sentence) if sentence else clip["id"]


def score(measure, clips, texts):
    if len(clips) != len(texts) or not clips:
        raise ValueError("Expected one answer per clip")
    if measure.startswith("N4"):
        unit, scale = "words", len(clips)
        pairs = [(gate.CARD.invented_words(text)[0], 1) for text in texts]
    else:
        pause = measure in ("N3", "N5", "X3", "X5")
        unit, scale = ("words/min", 60) if pause else ("WER %", 100)
        pairs = [gate.per_clip("silent" if pause else "wer", c, t) for c, t in zip(clips, texts)]
    if any(not p or p[1] <= 0 or not math.isfinite(p[1]) for p in pairs):
        raise ValueError("No reference words or invalid duration")
    top, bottom = zip(*pairs)
    groups = [group(measure, c) for c in clips]
    value, margin = margins.ratio(top, bottom, scale, groups)
    index_rows(clips)
    identity = key([SCORER, measure, groups,
                    [{k: v for k, v in c.items() if k != "path"} for c in clips]])
    return dict(cohort=identity, value=value, margin=margin, unit=unit,
                clips=len(clips), groups=len(set(groups)),
                errors=sum(top), denominator=sum(bottom), _data=(top, bottom, scale, groups))


def compare(ours, rival):
    a, b, scale, groups = ours["_data"]
    x, y, scale_b, other_groups = rival["_data"]
    if ours["cohort"] != rival["cohort"] or scale != scale_b or groups != other_groups or b != y:
        raise ValueError("Unpaired inputs")
    delta = margins.gap(x, y, a, b, scale, groups)
    low, high = delta["margin"]
    delta["status"] = "behind" if low > 0 else "first" if high < 0 else "level"
    return delta


def summary(item):
    return {k: v for k, v in item.items() if not k.startswith("_")}


def floor_result(previous, strongest):
    if previous and previous["status"] == "behind":
        return "fail"
    if strongest and strongest["status"] == "behind" and strongest["gap"] > 1:
        return "fail"
    return "pass" if previous and strongest else "not measured"


def floor_rows(folder, measure):
    if measure == "quiet":
        rows = json.loads((folder / "quiet.json").read_text())
        if key(rows) != "31362294aba2e8bc230f9b0d51eb0d8f53ab267dca5486c0f498c026a970a9b0":
            raise ValueError("Quiet manifest changed")
        aliases = json.loads((folder / "aliases.json").read_text())
        if key(aliases) != "e054c1809d66ae817933c7e52a7b6b3978473ee0e3a90f1bd693920b8cf4cc75":
            raise ValueError("FLEURS aliases changed")
        return [dict(row, full_id=aliases[row["audio_sha256"]]) for row in rows]
    sets = [json.loads(p.read_text()) for p in sorted(folder.glob("*/test.json"))]
    if key(sets) != "b3bb09a5de31adb4a17090ba264d5b216d1406b1dfdf5de5fe5cad0ffe6ae88a":
        raise ValueError("FLEURS test subset changed")
    rows = []
    for subset in sets:
        for clip in subset:
            if clip["language"] in ("he", "el"):
                continue
            path = folder / clip["id"].split("-")[0] / clip["path"]
            if sha(path) != clip["audio_sha256"]:
                raise ValueError("FLEURS audio changed")
            rows.append(dict(clip, path=str(path)))
    return rows


def load_cohort(root, measure, floor=None):
    source, suite, expected = COHORTS[measure]
    if source == "mixes":
        rows = []
        manifests = {locale: json.loads((floor / locale / "noise/inputs.json").read_text())
                     for locale in ("el_gr", "he_il", "de_de", "fr_fr", "es_419")}
        if key(manifests) != "34fffc99b7ac9e04608df9d76604e149255aaf85d05edfaefb99427ead1b1aa8":
            raise ValueError("Noise manifests changed")
        for locale, inputs in manifests.items():
            folder = floor / locale / "noise"
            local = inputs[suite]
            if len(local) != 25 or any(r["language"] != locale[:2] for r in local):
                raise ValueError("Wrong language or count in noise subset")
            for row in local:
                path = folder / row["path"]
                if path.parent != folder or sha(path) != row["audio_sha256"]:
                    raise ValueError("Noise subset changed")
                rows.append(dict(row, path=str(path)))
    elif source == "fleurs":
        rows = floor_rows(floor, measure)
    else:
        file = root / "boards" / source / "inputs.json"
        if sha(file) != INPUTS[source]:
            raise ValueError(f"{measure} input manifest changed")
        inputs = json.loads(file.read_text())
        rows = ([r for lang in ("en", "ru") for r in inputs[suite.format(lang=lang)]]
                if "{lang}" in suite else inputs[suite])
    if measure == "switch":
        for row in rows:
            row["language"] = "en-ru" if len(row["languages"]) == 2 else "en-ru-el"
    if measure == "N4d":
        # Reconstruct the frozen union of the two error sets plus forty controls.
        import hashlib
        chosen = set()
        for model in ("shipped-v3-q4", "winner-v4-layer-u50c20v30-v3head"):
            found = read_rows(root / "v45/board14" / model / "nospeech-recorded.jsonl")
            chosen.update(k for k, row in found.items() if row["text"].strip())
        rest = set(index_rows(rows)) - chosen
        chosen.update(sorted(rest, key=lambda x: hashlib.sha256(x.encode()).digest())[:40])
        if key(sorted(chosen)) != "5502c5760a837df1f2470cd902bd02cc49c07fa64c9c599e0f656374641c2370":
            raise ValueError("Selected sound IDs changed")
        rows = [r for r in rows if r["id"] in chosen]
    if len(index_rows(rows)) != expected:
        raise ValueError(f"{measure} has a different clip count")
    if measure == "other" or source == "mixes":
        return rows
    for row in rows:
        path = root / row["path"].split("/voice/")[-1]
        if not path.is_relative_to(root) or ".." in path.parts:
            raise ValueError("Unexpected recording path")
        actual = sha(path)
        if "audio_sha256" in row and actual != row["audio_sha256"]:
            raise ValueError("Audio changed")
        row.update(path=str(path), audio_sha256=actual)
    return rows


def history(root, measure, lang, clips):
    """Legacy rows have IDs only. They inform tests but cannot establish a release win."""
    if measure.startswith(("N4", "X")) or measure == "other":
        return
    keys = set(index_rows(clips))
    for slug, name in TEACHERS.items():
        folder = root / "teachers/out" / slug
        if measure == "N2":
            path = folder / f"svq_background_speech_sample_{lang}.jsonl"
        elif measure == "quiet":
            path = folder / f"{lang}_fleurs.jsonl"
        elif measure in ("N6b", "switch"):
            path = root / "v45/rivals" / slug / ("talkover700.jsonl" if measure == "N6b" else "codeswitch.jsonl")
        elif measure in COHORTS and COHORTS[measure][0] in ("noise", "crowd"):
            path = folder / f"{COHORTS[measure][1]}_{lang}.jsonl"
        else:
            continue
        if not path.exists():
            yield name, {"reason": "no per-clip file"}
            continue
        answers = index_rows(json.loads(line) for line in path.read_text().splitlines() if line)
        chosen = {k: v for k, v in answers.items() if k in keys}
        if measure == "quiet":
            chosen = {c["id"]: dict(answers[c["full_id"]], id=c["id"])
                      for c in clips if c["full_id"] in answers}
        source = dict(sha256=sha(path), file=str(path.relative_to(root)), matched=len(chosen))
        try:
            texts = validate(clips, chosen, historical=True)
        except ValueError as exc:
            yield name, dict(source, reason=str(exc))
        else:
            yield name, dict(source, **score(measure, clips, texts))


def replay_rows(path):
    """Import one streamed model run, keeping incomplete cells visibly unranked."""
    from infer import REVISIONS
    rows = read_rows(path)
    if not rows:
        raise ValueError("No teacher transcripts")
    fields = ("repo", "revision", "model_files", "runner", "batch", "device", "dtype",
              "language_hint", "torch_version", "transformers_version")
    first = next(iter(rows.values()))
    meta = {k: first.get(k) for k in fields}
    if any(v is None for v in meta.values()) or REVISIONS.get(meta["repo"]) != meta["revision"]:
        raise ValueError("Unknown teacher or revision")
    if (meta["runner"] != sha(HERE / "infer.py") or meta["transformers_version"] != "5.27.1"
            or not re.fullmatch(r"[a-f0-9]{64}", str(meta["model_files"]))
            or type(meta["batch"]) is not int or meta["batch"] < 1
            or (meta["device"], meta["dtype"]) not in (("cuda", "torch.bfloat16"), ("cpu", "torch.float32"))
            or meta["language_hint"] is not (not meta["repo"].startswith("nvidia/"))):
        raise ValueError("Unexpected teacher protocol")
    sections = {}
    for clip_id, r in rows.items():
        if any(r.get(k) != v for k, v in meta.items()):
            raise ValueError("Mixed teacher provenance")
        sections.setdefault((r["measure"], r["language"]), {})[clip_id] = r
    return dict(meta=meta, sha256=sha(path), sections=sections)


def replay_score(replay, measure, lang, clips):
    subset = replay["sections"].get((measure, lang), {})
    source = dict(sha256=replay["sha256"], source=replay["meta"], matched=len(subset))
    try:
        texts = validate(clips, subset)
    except ValueError as exc:
        return dict(source, reason=str(exc))
    return dict(source, **score(measure, clips, texts))


def rank(ours, rivals):
    """The lowest point estimate need not have the hardest paired margin."""
    results = {name: dict(summary(r), paired=compare(ours, r)) if "value" in r else r
               for name, r in rivals.items()}
    ranked = [n for n, r in rivals.items() if "value" in r]
    if not ranked:
        return dict(status="not measured", best=None, comparisons=results)
    best = min(ranked, key=lambda n: rivals[n]["value"])
    states = {results[n]["paired"]["status"] for n in ranked}
    status = "behind" if "behind" in states else "level" if "level" in states else "first"
    return dict(status=status, best=best, comparisons=results)


def read_rows(path):
    return index_rows(json.loads(line) for line in path.read_text().splitlines() if line.strip())


def read_run(folder):
    record = json.loads((folder / "run.json").read_text())
    for field in ("name", "version", "device", "platform", "kind", "date", "lock"):
        if not record.get(field):
            raise ValueError(f"{folder.name} needs {field}")
    if record["kind"] not in ("app", "engine", "model", "file"):
        raise ValueError("Invalid run type")
    if record["lock"] not in ("on", "off"):
        raise ValueError("Invalid lock setting")
    if record["lock"] == "on" and not record.get("profile_protocol"):
        raise ValueError("Describe how the voice profile was enrolled")
    return record


def imported(folder, measure, rows):
    path = folder / f"{measure}.jsonl"
    record = read_run(folder)
    answers = read_rows(path)
    validate(rows, answers)
    return answers, dict(**record, answers_sha256=sha(path))


def make_row(measure, lang, clips, texts, source, root, apps, baseline, base=None, release=None, replays=()):
    ours = score(measure, clips, texts)
    rivals = {}
    file_comparison = source["kind"] == "file"
    expected_kind = "file" if file_comparison else "app"
    for meta, data in apps.values():
        name = meta["name"]
        if meta["kind"] != expected_kind or meta["platform"] != source["platform"]:
            rivals[name] = dict(reason="different platform or capture type")
        elif meta.get("released") is not True:
            rivals[name] = dict(reason="rival release unverified")
        elif meta.get("name") == source.get("name"):
            rivals[name] = dict(reason="candidate and rival are the same app")
        elif not source.get("protocol") or meta.get("protocol") != source.get("protocol"):
            rivals[name] = dict(reason="different or unknown input protocol")
        elif not source.get("device") or meta.get("device") != source["device"]:
            rivals[name] = dict(reason="different or unknown device")
        elif meta["lock"] != source["lock"] or meta.get("profile_protocol") != source.get("profile_protocol"):
            rivals[name] = dict(reason="different voice profile protocol")
        elif data is None:
            rivals[name] = dict(reason="missing or invalid recording set")
        else:
            rivals[name] = dict(score(measure, clips, [data[c["id"]]["text"] for c in clips]), source=meta)
    apps_rank = rank(ours, rivals)
    reasons = []
    if source["kind"] != expected_kind or source.get("released") is not True:
        reasons.append("no matching released capture")
    if not rivals or any("reason" in r for r in rivals.values()):
        reasons.append("no complete set of same-device rivals")
    if measure in ("N4d", "N6b") or measure.startswith("X"):
        reasons.append("diagnostic cohort")
    if measure == "N2" and source["lock"] == "on":
        reasons.append("recordings exposed to a Voice Lock pilot")
    if measure == "N5" and source["lock"] != "on":
        reasons.append("target requires enrollment")
    if reasons:
        apps_rank.update(status="not measured", reasons=reasons)
    if file_comparison:
        files_rank = apps_rank
        apps_rank = dict(status="not measured", best=None, comparisons={}, reasons=["file import only"])
    historical = dict(history(root, measure, lang, clips))
    for replay in replays:
        name = replay["meta"]["repo"]
        if name in historical:
            raise ValueError("Duplicate teacher. Use one file per model")
        historical[name] = replay_score(replay, measure, lang, clips)
    teachers = rank(ours, historical)
    entry = dict(measure=measure, language=lang, ours=summary(ours), apps=apps_rank, teachers=teachers)
    if measure == "N3":
        entry["population"] = "Absent owner's language. Each crowd contains two English and two Russian readings."
    if file_comparison:
        entry["files"] = files_rank
    for label, saved in (("baseline", baseline), ("release", release), ("base", base)):
        if not saved:
            continue
        meta, data = saved
        if label == "release" and source["kind"] in ("app", "file") and meta.get("released") is not True:
            raise ValueError("Unverified previous release")
        if any(source.get(k) != meta.get(k) for k in ("kind", "platform", "device", "lock", "profile_protocol", "protocol")):
            raise ValueError(f"Incompatible {label}")
        control = score(measure, clips, [data[c["id"]]["text"] for c in clips])
        entry[label] = dict(summary(control), source=meta, paired=compare(ours, control))
    if measure in ("quiet", "switch", "other"):
        previous = entry.get("release", {}).get("paired")
        strongest = None
        if measure == "other" and base:
            strongest = entry["base"]["paired"]
        elif apps_rank["status"] != "not measured":
            strongest = apps_rank["comparisons"][apps_rank["best"]]["paired"]
        entry["floor"] = floor_result(previous, strongest)
    if measure == "N4":
        distance = entry.get("baseline", {}).get("paired", {}).get("gap")
        entry["target"] = dict(rule="no more than 0.55.0", distance=distance)
    elif measure in ("N3", "N4d", "N5"):
        target = {"N3": 0, "N4d": 2, "N5": 1}[measure]
        entry["target"] = dict(rule="<1 enrolled" if measure == "N5" else f"≤{target}",
                               distance=None if measure == "N5" and source["lock"] != "on"
                               else ours["value"] - target)
    else:
        best = apps_rank["best"]
        gap = apps_rank["comparisons"][best]["paired"]["gap"] if best else None
        entry["target"] = dict(rule="first against all declared apps", distance=gap)
    return entry


def display(entry):
    if not entry:
        return "—"
    low, high = entry["margin"]
    return f"{entry.get('value', entry.get('gap')):.2f} [{low:.2f}, {high:.2f}]"


def coverage(source, rows):
    """Only explicit live release comparisons on this device count for its platform."""
    available = {name: [] for name in ("macOS", "Windows", "Linux", "iPhone", "Android")}
    if source.get("kind") != "app" or source.get("released") is not True:
        return available
    platform = source["platform"].casefold()
    platform = {"darwin": "macos", "mac": "macos", "win32": "windows", "ios": "iphone"}.get(platform, platform)
    for name in available:
        if platform == name.casefold():
            available[name] = [r["measure"] + "/" + r["language"] for r in rows
                               if r["apps"]["status"] != "not measured"]
    return available


def report(board):
    meta = board["run"]
    lines = ["# Stage 1 · noisy places", "",
             f"{meta['date']} · {meta['name']} {meta['version']} · {meta['platform']} · {meta['device']} · lock {meta['lock']}",
             "", "95% intervals. Differences are ours minus the comparator. Lower is better.",
             "The app column requires a complete app comparison. Historical teachers use clip IDs. Fresh replays require audio hashes.",
             "", "| Test | Clips / groups | Ours | Strongest app | App gap | App result | Best teacher | Teacher gap | Baseline gap | Last release gap | Target gap |",
             "|---|---:|---|---|---|---|---|---|---|---|---|"]
    for row in board["rows"]:
        ours = row["ours"]
        cells = [f"{row['measure']} {row['language']} · {ours['unit']}", f"{ours['clips']} / {ours['groups']}",
                 display(ours)]
        for source in ("apps", "teachers"):
            rank_info = row[source]
            name = rank_info["best"]
            best = rank_info["comparisons"].get(name, {})
            cells += [name + " " + display(best) if name else "—", display(best.get("paired"))]
            if source == "apps":
                cells.append(rank_info["status"])
        cells.append(display(row.get("baseline", {}).get("paired")))
        cells.append(display(row.get("release", {}).get("paired")))
        if "floor" in row:
            cells[-1] += " · floor " + row["floor"]
        if "base" in row:
            cells[-1] += " · base gap " + display(row["base"]["paired"])
        target = row.get("target", {})
        gap = target.get("distance")
        cells.append(target.get("rule", "") + (f" · {gap:+.2f}" if gap is not None else " · —"))
        lines.append("| " + " | ".join(cells) + " |")
    lines += ["", "## Live app comparisons in this run", ""]
    for name, cells in coverage(meta, board["rows"]).items():
        lines.append("- " + name + " · " + (", ".join(cells) or "not measured"))
    if meta.get("kind") == "file":
        lines += ["", "## File import only", ""]
        for row in board["rows"]:
            info = row.get("files", {})
            rival = info.get("best")
            comparison = info.get("comparisons", {}).get(rival, {})
            if rival:
                lines.append(f"- {row['measure']} {row['language']} · {rival} {display(comparison)} · "
                             f"gap {display(comparison['paired'])} · {info['status']}")
        if lines[-1] == "":
            lines.append("No matched released file importer.")
    if board.get("unmeasured"):
        lines += ["", "Untested suites · " + ", ".join(board["unmeasured"])]
    lines += ["", "N3 and N5 contain other speakers alone. Interruptions inside speech need a separate test.",
              "N2 was exposed to a Voice Lock pilot. Do not select or confirm lock settings here.",
              "N3 labels name the absent owner. Both groups hear two English and two Russian recordings.",
              "N3 reuses background sentences across groups. N5 may loop the same background recording.",
              "A zero-width interval at zero reflects this sample. Two zero scores are level.",
              "N4d is the selected diagnostic subset. N6a is a distant speaker. N6b reuses sentences and is diagnostic.",
              "X rows are multilingual mixtures for diagnosis. No real-room X2 is available.",
              "The board does not certify a release. See board.json for each comparison and exclusion."]
    return "\n".join(lines) + "\n"


def checkpoint(folder, board):
    """Readers see the last complete set until all its rows have been reproduced."""
    destination = folder / "board.json"
    if destination.exists():
        previous = json.loads(destination.read_text())
        def stable(record):
            return {k: v for k, v in record.items() if k != "date"}
        if stable(previous["run"]) != stable(board["run"]):
            raise ValueError("Use a fresh output directory for a different build or device")
        def covered(snapshot):
            return {(r["measure"], r["language"]) for r in snapshot["rows"]}
        if not covered(previous).issubset(covered(board)):
            return
    markdown = report(board)
    save(folder / "run.json", json.dumps(board["run"], indent=2))
    save(folder / "board.md", markdown)
    save(destination, json.dumps(board, indent=2, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.home()/".openramble/voice")
    parser.add_argument("--engine", type=Path)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--hebrew-model", type=Path, help="Optional Hebrew pack for X rows with a Hebrew keyboard")
    parser.add_argument("--lock", choices=("off", "on"), default="off")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--cache", type=Path)
    parser.add_argument("--beam", type=int, default=1)
    parser.add_argument("--measures", choices=list(COHORTS), nargs="+", default=[m for m in COHORTS if m.startswith("N")])
    parser.add_argument("--floor-root", type=Path, help="FLEURS 22-language test subsets and quiet.json")
    parser.add_argument("--base", type=Path, help="Other languages decoded by original Parakeet v3")
    parser.add_argument("--answers", type=Path, help="Precomputed, audio-bound candidate capture")
    parser.add_argument("--replays", nargs="+", type=Path, default=[], help="One JSONL per model from infer.py")
    parser.add_argument("--apps", nargs="+", type=Path, default=[])
    parser.add_argument("--baseline", type=Path, help="Historical comparator, such as 0.55.0")
    parser.add_argument("--release", type=Path, help="Last released build on this platform")
    args = parser.parse_args()
    if any(COHORTS[m][0] in ("fleurs", "mixes") for m in args.measures) and not args.floor_root:
        parser.error("The multilingual and quiet checks need --floor-root")
    if args.answers:
        source = read_run(args.answers)
        if args.engine or args.model or args.hebrew_model or args.lock != source["lock"]:
            parser.error("--answers replaces engine and model and must match --lock")
    else:
        if not args.engine or not args.model or args.lock != "off" or args.beam < 1:
            parser.error("Provide --engine and --model. Voice Lock requires --answers from a working speaker path")
        source = dict(name="OpenRamble", version=sha(args.engine)[:12], device=os.uname().machine,
                      platform=sys.platform, kind="engine", date=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                      lock="off", engine_sha256=sha(args.engine), model_sha256=sha(args.model), beam=args.beam)
        if args.hebrew_model:
            source.update(hebrew_model_sha256=sha(args.hebrew_model), hebrew_route="Hebrew keyboard")
    os.umask(0o077)
    replays = [replay_rows(p) for p in args.replays]
    started = time.monotonic()
    out = args.out
    if any(p and out.resolve() == p.resolve() for p in [args.answers, args.baseline, args.release, args.base, *args.apps]):
        parser.error("Use a separate output directory")
    args.out.mkdir(parents=True, exist_ok=True)
    if len(set(args.measures)) != len(args.measures):
        parser.error("Choose each measure once")
    if (out / "board.json").exists():
        prior = json.loads((out / "board.json").read_text())
        if set(r["measure"] for r in prior["rows"]) - set(args.measures):
            parser.error("Existing board has additional measures. Include them or select another --out")
    board = dict(stage=1, run=source, scorer_sha256=SCORER, draws=margins.DRAWS, rows=[], timings={},
                 unmeasured=list(COHORTS))
    for measure in args.measures:
        rows = load_cohort(args.root, measure, args.floor_root)
        if args.answers:
            outputs, info = imported(args.answers, measure, rows)
            answers = [outputs[c["id"]] for c in rows]
        else:
            answers, info = decode(rows, args.engine, args.model, args.cache or out / "cache",
                                   args.beam, hebrew_model=args.hebrew_model)
            if "hebrew_model" in info and info["hebrew_model"] != source.get("hebrew_model_sha256"):
                raise ValueError("Hebrew model changed during inference")
            outputs = index_rows(answers)
            if info["engine"] != source["engine_sha256"] or info["model"] != source["model_sha256"]:
                raise ValueError("Decoder or model changed during inference")
        validate(rows, outputs)
        path = out / f"{measure}.jsonl"
        if path.exists() and read_rows(path) != outputs:
            raise ValueError("Refusing to overwrite an existing capture. Choose another --out")
        save(path, "".join(json.dumps(a) + "\n" for a in answers))
        board["timings"][measure] = dict(info, capture_sha256=sha(path))
        apps = {}
        for folder in args.apps:
            meta = read_run(folder)
            if any(meta["name"] == m["name"] for m, _ in apps.values()):
                raise ValueError("Duplicate app name")
            try:
                data, meta = imported(folder, measure, rows)
            except (FileNotFoundError, ValueError):
                data = None
            apps[folder] = (meta, data)
        baseline = None
        if args.baseline:
            data, meta = imported(args.baseline, measure, rows)
            baseline = (meta, data)
        release = None
        if args.release:
            data, meta = imported(args.release, measure, rows)
            release = (meta, data)
        base = None
        if measure == "other" and args.base:
            data, meta = imported(args.base, measure, rows)
            base = (meta, data)
        for lang in sorted({r.get("language", "all") for r in rows}):
            clips = [r for r in rows if r.get("language", "all") == lang]
            selected = [outputs[r["id"]]["text"] for r in clips]
            board["rows"].append(make_row(measure, lang, clips, selected, source, args.root, apps, baseline, base, release, replays))
        board["unmeasured"].remove(measure)
        board["live_app_coverage"] = coverage(source, board["rows"])
        board["wall_s"] = round(time.monotonic() - started, 2)
        checkpoint(out, board)
        print(f"Scored {measure} on {len(rows)} clips", flush=True)
    print(report(board))


if __name__ == "__main__":
    main()
