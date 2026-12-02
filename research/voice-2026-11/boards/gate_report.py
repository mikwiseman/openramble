#!/usr/bin/env python3
"""The ship gate's one table: a candidate file, the model we ship, and every rival with a number.

    cd research/voice-2026-11/train
    uv run --quiet --with jiwer==4.0.0 --with numpy python ../boards/gate_report.py NAME [--baseline shipped] [--out FILE]

NAME and the baseline are runs of boards/gate.sh in ~/.openramble/voice/gate. The rivals'
transcripts are the ones in ~/.openramble/voice/teachers/out, made by teachers/ on the same clips.
Every number is counted here, from the transcripts, with the scorecard's own normalization, so
each one has a margin: the range that holds 95% of the scores when the test is drawn again
(boards/margins.py). What is drawn is the speaker where a set names one, the recording a sound
was cut from, and else the sentence, because clips of one speaker or one sentence fail together
(notes/evaluation-practice.md, section 1). The column "Drawn" says how many of them a row has.
With few speakers the margin is wide, and more clips do not narrow it. A long file is one
recording, so its margin comes from drawing again the sentences it is made of.

The columns: the candidate, the model we ship, the candidate minus the model we ship on the same
clips, each rival, the goal, and the verdict. A rival's number ends in "~" when its gap to the
candidate is inside the noise. The verdict reads the margin the way EVAL.md says:

    pass        the whole margin is on the good side of the limit
    fail        the whole margin is beyond the limit
    not shown   the limit lies inside the margin, so these clips cannot decide

A row with a goal from PLAN.md or from CROWD.md's pass rule is judged against that goal. Every
other row is a guard: the candidate must not be worse than the model we ship by more than the
set can tell. A guard's limit is never smaller than the margin of its set (EVAL.md), so the limit
is half the width of the shipped model's own margin on the set, and the row's goal names it.
The few rows with one number and no clips to draw again (memory, load time) use the scorecard's
own tolerances.

Two goals are not in this table, because they are not measured on this Mac: the Open ASR
Leaderboard, and the Dictation Bench's three judges. The Dictation Bench row is filled once
gate.sh has a judge's answers for the run. Mik's private clips appear as totals in the printed
table only. They are never written to --out.
"""
from __future__ import annotations

import argparse
import json
import statistics
import sys
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "train"))
sys.path.insert(0, str(HERE))
import margins  # noqa: E402
from crowd_score import BAD_TAKE, intruded, words  # noqa: E402
from score import scorecard  # noqa: E402

VOICE = Path.home() / ".openramble/voice"
GATE = VOICE / "gate"
RIVALS = {"FluidVoice Pro": "fluid-speech-pro", "FluidVoice Mini": "fluid-speech-mini-onnx",
          "Apple": "phone-apple-speechtranscriber", "TheStage Whisper": "thewhisper-large-v3-turbo",
          "Whisper turbo": "whisper-large-v3-turbo"}
HEBREW_MODEL = "hebrew-parakeet"   # the separate Hebrew model the app ships
INPUTS = {"scorecard": VOICE / "scorecard-root/scorecard-inputs.json", "noise": VOICE / "boards/noise/inputs.json",
          "crowd": VOICE / "boards/crowd/inputs.json", "ru": VOICE / "boards/ru/inputs.json",
          "svq": VOICE / "boards/svq/inputs.json", "he": VOICE / "boards/he/inputs.json",
          "whispered": VOICE / "boards/whispered/inputs.json", "nospeech": VOICE / "boards/nospeech/inputs.json"}
PREFIX = {"scorecard": "", "noise": "noise-", "crowd": "crowd-", "ru": "ru-", "svq": "svq-", "he": "", "whispered": "whispered-",
          "nospeech": "nospeech-"}
DRAWN = {"svq": "speakers", "whispered": "speakers", "nospeech": "recordings"}   # every other board: sentences
LANGUAGE = {"en": "English", "ru": "Russian", "he": "Hebrew"}
CARD = None
_inputs: dict = {}
_texts: dict = {}
_counts: dict = {}


def clips_of(board: str, suite: str, language: str | None) -> list[dict]:
    if board not in _inputs:
        _inputs[board] = json.loads(INPUTS[board].read_text())
    return [row for row in _inputs[board][suite] if language is None or row.get("language") == language]


def rows_of(path: Path) -> dict[str, dict] | None:
    if path not in _texts:
        _texts[path] = ({row["id"]: row for row in map(json.loads, filter(str.strip, path.read_text().splitlines()))}
                        if path.exists() else None)
    return _texts[path]


def rival_file(board: str, suite: str, language: str) -> str | None:
    if (board, suite) == ("scorecard", "fleurs_full"):
        return f"{language}_fleurs.jsonl"
    if board in ("noise", "crowd"):
        return f"{suite}_{language}.jsonl"
    if board == "ru":
        return f"{suite}.jsonl"
    if board == "svq":   # a rival ran the whole sample, and the test suite is the part of it the test speakers said
        return f"svq_{suite.removeprefix(language + '_').removesuffix('_test')}_sample_{language}.jsonl"
    return "he_fleurs.jsonl" if board == "he" else None


def answers(model: tuple[str, str], board: str, suite: str, language: str | None) -> dict[str, dict] | None:
    """A model's lines for one suite. A model is ("gate", run name) or ("rival", folder name)."""
    kind, name = model
    if kind == "gate":
        return rows_of(GATE / name / f"{PREFIX[board]}{suite}.jsonl")
    file = rival_file(board, suite, language)
    return rows_of(VOICE / "teachers/out" / name / file) if file else None


def counted(reference: str, text: str) -> dict | None:
    key = (reference, text)
    if key not in _counts:
        _counts[key] = CARD.wer_counts([(reference, text)]) if CARD.norm(reference) else None
    return _counts[key]


def per_clip(metric: str, clip: dict, text: str) -> tuple[float, float] | None:
    """What one clip adds above and below the line of a number."""
    if metric == "silent":
        return len(words(CARD, text)), clip["seconds"]
    if metric == "invented":
        return CARD.invented_words(text)[0], clip["seconds"]
    if metric == "any_word":
        return CARD.invented_words(text)[0] > 0, 1
    found = counted(clip["reference"], text)
    if found is None:
        return None
    said = found["reference_words"]
    wrong = found["substitutions"] + found["deletions"] + found["insertions"]
    if metric == "intruded":
        return intruded(CARD, text, clip["reference"], clip["background"]), said
    return {"wer": (wrong, said), "bad": (wrong > BAD_TAKE * said, 1), "inserted": (found["insertions"], said)}[metric]


def long_file(metric: str, fixture: dict, text: str, by_id: dict) -> dict[str, tuple[float, float]]:
    """A long file's errors, shared out over the clips it is made of, so that it has a margin."""
    import jiwer

    parts = [len(CARD.norm(by_id[c]["reference"]).split()) for c in fixture["components"]]
    owner = [index for index, count in enumerate(parts) for _ in range(count)]
    wrong = [0] * len(parts)
    reference, written = CARD.norm(fixture["reference"]), CARD.norm(text)
    if len(owner) != len(reference.split()):
        return {}
    if not written:
        wrong = list(parts) if metric in ("wer", "deleted") else wrong
    else:
        for chunk in jiwer.process_words(reference, written).alignments[0]:
            if chunk.type == "insert" and metric == "wer":
                wrong[owner[min(chunk.ref_start_idx, len(owner) - 1)]] += chunk.hyp_end_idx - chunk.hyp_start_idx
            elif chunk.type == "delete" or (chunk.type == "substitute" and metric == "wer"):
                for position in range(chunk.ref_start_idx, chunk.ref_end_idx):
                    wrong[owner[position]] += 1
    return {f"{fixture['id']}:{index}": (wrong[index], parts[index], by_id[clip]["reference"])
            for index, clip in enumerate(fixture["components"])}


def group_of(board: str, clip: dict) -> str:
    """What is drawn again with this clip, as train/trials/intervals.py names it: its speaker, the recording a
    sound was cut from, or its sentence. A crowd clip names its sentence, because its reference is empty where
    the speaker says nothing."""
    return margins.intervals.group_key(clip, {"crowd": "sentence", "nospeech": "source"}.get(board))


def column(model: tuple[str, str], measure: dict) -> dict[str, tuple] | None:
    """Per clip id: what the clip adds above and below the line, and its group. None when the model has no transcript."""
    out: dict = {}
    for board, suite in measure["sets"]:
        language = measure.get("language")
        if board == "hour":
            lines = answers(model, "scorecard", "hour", None) if model[0] == "gate" else None
            fixture = next(f for f in clips_of("scorecard", "hour", None) if f["id"] == suite)
            if not lines or suite not in lines:
                return None
            by_id = {c["id"]: c for c in clips_of("scorecard", "fleurs", None) + clips_of("scorecard", "fleurs_full", None)}
            out.update(long_file(measure["metric"], fixture, lines[suite].get("text", ""), by_id))
            continue
        lines = answers(model, board, suite, language)
        if lines is None:
            return None
        clips = clips_of(board, suite, language)
        if measure["metric"] == "speed":
            out.update({c["id"]: (lines[c["id"]]["engine_seconds"], lines[c["id"]]["audio_seconds"], c["id"])
                        for c in clips if c["id"] in lines and lines[c["id"]].get("engine_seconds")})
            continue
        for clip in clips:
            if clip["id"] in lines:
                found = per_clip(measure["metric"], clip, lines[clip["id"]].get("text", ""))
                if found is not None:
                    out[clip["id"]] = (*found, group_of(board, clip))
    return out or None


def number(found: dict, scale: float) -> dict:
    top, bottom, groups = zip(*found.values())
    value, margin = margins.ratio(top, bottom, scale, groups=groups)
    return {"value": value, "margin": margin, "clips": len(found), "drawn": len(set(groups))}


def paired(first: dict, second: dict, scale: float) -> dict:
    """second minus first on the clips both have, drawn by the same groups."""
    ids = [i for i in first if i in second]
    a_top, a_bottom, groups = zip(*(first[i] for i in ids))
    b_top, b_bottom, _ = zip(*(second[i] for i in ids))
    found = margins.gap(a_top, a_bottom, b_top, b_bottom, scale, groups=groups)
    found["relative"] = margins.relative_gap(a_top, a_bottom, b_top, b_bottom, groups=groups)
    return found


def judged(margin: list[float], limit: float, guard: bool = False) -> str:
    """Lower is better. A gain must be shown under the limit. A guard may also sit on it."""
    low, high = margin
    if high < limit or (guard and high <= limit):
        return "pass"
    return "fail" if low > limit else "not shown"


def writes_hebrew(model: tuple[str, str]) -> bool:
    lines = answers(model, "he", "he_fleurs", "he")
    if not lines:
        return False

    def hebrew(text: str) -> bool:
        letters = [unicodedata.name(ch, "") for ch in text if ch.isalpha()]
        return bool(letters) and sum(name.startswith("HEBREW") for name in letters) * 2 > len(letters)

    return sum(hebrew(row.get("text", "")) for row in lines.values()) * 2 > len(lines)


def measures() -> list[dict]:
    """Every row of the table, in order. `goal` is (kind, argument, the words shown)."""
    rows: list[dict] = []

    def add(label, sets, metric, language=None, unit="%", scale=100.0, goal=("guard", None, "not worse than shipped")):
        rows.append({"label": label, "sets": sets, "metric": metric, "language": language, "unit": unit,
                     "scale": scale, "goal": goal})

    every = list(RIVALS)
    for language in ("en", "ru"):
        add(f"Clean speech, full FLEURS, {LANGUAGE[language]}: word errors", [("scorecard", "fleurs_full")], "wer", language)
    names = {"pink10": "pink noise 10 dB under", "pink5": "pink noise 5 dB under", "pink0": "pink noise as loud as you",
             "voice10": "one voice 10 dB under", "voice5": "one voice 5 dB under", "echo": "a room with echo",
             "quiet30": "speech 30 dB quieter", "quiet30up": "quiet speech raised again"}
    for suite, name in names.items():
        for language in ("en", "ru"):
            add(f"Noise, {name}, {LANGUAGE[language]}: word errors", [("noise", suite)], "wer", language)
    crowd = {"far1_5": "one far voice 5 dB under", "cross5": "one near voice in the other language",
             "babble4_10": "four far voices 10 dB under", "babble4_5": "four far voices 5 dB under",
             "babble4_0": "four far voices as loud as you", "babble8_5": "eight far voices 5 dB under"}
    for suite, name in crowd.items():
        for language in ("en", "ru"):
            goal = (("under", ["FluidVoice Pro", "FluidVoice Mini"], "under FluidVoice Pro and Mini") if suite in ("far1_5", "cross5")
                    else ("under_shipped", None, "under shipped"))
            add(f"Crowd, {name}, {LANGUAGE[language]}: word errors", [("crowd", suite)], "wer", language, goal=goal)
    late = {"after15": "a voice after you, 15 dB under", "after10": "a voice after you, 10 dB under",
            "before15": "a voice before you, 15 dB under"}
    for suite, name in late.items():
        for language in ("en", "ru"):
            add(f"Crowd, {name}, {LANGUAGE[language]}: bad takes", [("crowd", suite)], "bad", language,
                goal=("limit", 13.0, "at most 13%"))
            add(f"Crowd, {name}, {LANGUAGE[language]}: their words per 100 of yours", [("crowd", suite)], "intruded",
                language, unit="", goal=("limit", 3.5, "at most 3.5"))
    for suite, name, goal in (("only_far1", "one far voice", ("guard", None, "not worse than shipped")),
                              ("only_babble4", "four far voices", ("limit", 5.0, "under 5"))):
        for language in ("en", "ru"):
            add(f"Crowd, you say nothing, {name}, {LANGUAGE[language]}: words a minute", [("crowd", suite)], "silent",
                language, unit="", scale=60.0, goal=goal)
    russian = {"ruls": "Russian LibriSpeech", "golos_farfield": "Golos Farfield", "golos_crowd": "Golos Crowd",
               "sova_devices": "SOVA RuDevices"}
    seen = {"ruls": ", its training part is in our training", "sova_devices": ", its training part is in our training",
            "golos_farfield": ", the base model was trained on Golos", "golos_crowd": ", the base model was trained on Golos"}
    for suite, name in russian.items():
        add(f"Russian, {name}{seen[suite]}: word errors", [("ru", suite)], "wer", "ru")
    unseen = {"openstt_youtube": "Open STT, speech from YouTube", "openstt_calls": "Open STT, phone calls"}
    for suite, name in unseen.items():
        add(f"Russian, {name}, seen by no training: word errors", [("ru", suite)], "wer", "ru")
    add("Russian, the four public sets together: word errors", [("ru", suite) for suite in russian], "wer", "ru",
        goal=("relative_under_shipped", -0.25, "25% under shipped"))
    add("Russian, the four sets we train on no part of (Golos and Open STT): word errors",
        [("ru", suite) for suite in ("golos_farfield", "golos_crowd", *unseen)], "wer", "ru",
        goal=("relative_under_shipped", -0.25, "25% under shipped"))
    conditions = {"clean": "a quiet room", "background_speech": "speech playing in the room",
                  "media_noise": "music or television", "traffic_noise": "a moving vehicle"}
    for language in ("en", "ru"):
        for condition, name in conditions.items():
            goal = (("under", every, "under every rival") if condition == "background_speech"
                    else ("guard", None, "not worse than shipped"))
            add(f"Recorded questions, {name}, {LANGUAGE[language]}: word errors",
                [("svq", f"{language}_{condition}_test")], "wer", language, goal=goal)
        add(f"Recorded questions, speech playing in the room, {LANGUAGE[language]}: extra words per 100",
            [("svq", f"{language}_background_speech_test")], "inserted", language, unit="",
            goal=("under", every, "under every rival"))
    add("Hebrew, FLEURS: word errors", [("he", "he_fleurs")], "wer", "he",
        goal=("relative_to", 0.10, "within 10% of the Hebrew model"))
    add("Whispered speech, English: word errors", [("whispered", "whisper")], "wer", "en")
    add("The same speakers at normal voice, English: word errors", [("whispered", "regular")], "wer", "en")
    add("Recorded sounds without speech, 2,000 clips: words a minute", [("nospeech", "recorded")], "invented", None,
        unit="", scale=60.0)
    add("Recorded sounds without speech: clips with any word", [("nospeech", "recorded")], "any_word", None)
    add("Made silence and noise, 11 clips: words a minute", [("nospeech", "made")], "invented", None, unit="", scale=60.0,
        goal=("limit", 0.0, "none"))
    add("An hour of English as a file: lost words", [("hour", "en-3540s")], "deleted")
    add("An hour of Russian as a file: lost words", [("hour", "ru-3540s")], "deleted")
    for suite, name in (("mixed-3540s", "An hour"), ("mixed-600s", "Ten minutes"), ("mixed-60s", "One minute")):
        add(f"{name} of Russian and English in turn, as a file: word errors", [("hour", suite)], "wer")
    add("Computing per hour of audio, full FLEURS: seconds", [("scorecard", "fleurs_full")], "speed", None, unit=" s",
        scale=3600.0, goal=("relative_guard", 0.10, "at most 10% slower than shipped"))
    return rows


def judge_row(measure: dict, candidate: dict | None, baseline: dict | None, gap: dict | None,
              rivals: dict, hebrew: dict | None) -> str:
    kind, argument, _ = measure["goal"]
    if candidate is None:
        return "not measured"
    if kind == "limit":
        return judged(candidate["margin"], argument, guard=True)
    if kind == "under":
        found = [judged(rivals[name]["gap_margin"], 0.0) for name in argument if name in rivals]
        if not found:
            return "no rival measured"
        return "fail" if "fail" in found else "pass" if set(found) == {"pass"} else "not shown"
    if kind == "relative_to":
        return judged(hebrew["margin"], argument, guard=True) if hebrew else "no number to compare"
    if gap is None or baseline is None:
        return "no baseline"
    if kind == "under_shipped":
        return judged(gap["margin"], 0.0)
    if kind == "relative_under_shipped":
        return judged(gap["relative"]["margin"], argument, guard=True)
    if kind == "relative_guard":
        return judged(gap["relative"]["margin"], argument, guard=True)
    return judged(gap["margin"], guard_limit(baseline), guard=True)


def guard_limit(baseline: dict) -> float:
    """What a guard allows over the model we ship: half the width of that model's own margin on the set."""
    return (baseline["margin"][1] - baseline["margin"][0]) / 2


def single_rows(name: str, baseline: str) -> list[dict]:
    """Rows of one number with no clips to draw again, judged by the scorecard's own tolerances."""
    runs = {who: json.loads((GATE / who / "run.json").read_text()) if (GATE / who / "run.json").exists() else {}
            for who in {name, baseline}}

    def suites(run: dict) -> list[dict]:
        return [value for key, value in run.items() if not key.startswith("_")]

    def hour_wall(who: str) -> float | None:
        lines = rows_of(GATE / who / "hour.jsonl") or {}
        return (lines.get("en-3540s") or {}).get("wall_seconds")

    found = [
        ("An hour of English as a file: seconds of waiting", " s", 1, hour_wall, 0.10, "at most 10% over shipped"),
        ("Peak memory over every set: GB", " GB", 2, lambda who: max((max(s.get("peak_memory_bytes") or 0, s.get("max_rss_bytes") or 0)
                                                               for s in suites(runs[who])), default=0) / 1e9 or None,
         0.10, "at most 10% over shipped"),
        ("Loading the model, the middle of every set: seconds", " s", 2,
         lambda who: statistics.median([s["load_seconds"] for s in suites(runs[who]) if s.get("load_seconds")] or [0]) or None,
         0.20, "at most 20% over shipped"),
        ("The model file: MB", " MB", 0, lambda who: (runs[who].get("_model") or {}).get("bytes", 0) / 1e6 or None, None, "no goal"),
    ]
    rows = []
    for label, unit, digits, read, tolerance, goal in found:
        mine, theirs = read(name), read(baseline)
        if tolerance is None or mine is None or theirs is None:
            verdict = "no goal" if tolerance is None else "not measured"
        else:
            verdict = "pass" if mine <= theirs * (1 + tolerance) else "fail"
        rows.append({"measure": label, "unit": unit, "digits": digits, "single": True,
                     "candidate": None if mine is None else {"value": mine},
                     "shipped": None if theirs is None else {"value": theirs},
                     "gap": None if mine is None or theirs is None else {"gap": mine - theirs},
                     "rivals": {}, "goal": goal, "verdict": verdict})
    return rows


def dictation_row(name: str, baseline: str) -> dict:
    def read(who: str) -> dict | None:
        path = GATE / who / "dictation-score.json"
        if not path.exists():
            return None
        return {row["id"]: (int(row["edits"] == 0), 1, row["id"]) for row in json.loads(path.read_text())["clips"]}

    mine, theirs = read(name), read(baseline)
    candidate = number(mine, 100.0) if mine else None
    verdict = "not judged"
    if candidate:   # higher is better here: 62% is PLAN's first step, and the leaders have 83%
        low, high = candidate["margin"]
        verdict = "pass" if low >= 62.0 else "fail" if high < 62.0 else "not shown"
    return {"measure": "Dictation Bench, 151 clips: drafts that need no edit", "unit": "%", "digits": 1,
            "drawn_by": "clips", "candidate": candidate, "shipped": number(theirs, 100.0) if theirs else None,
            "gap": paired(theirs, mine, 100.0) if mine and theirs else None, "rivals": {},
            "goal": "at least 62%, one judge", "verdict": verdict}


def cell(found: dict | None, unit: str, digits: int, signed: bool = False) -> str:
    """A number with its margin. `signed` is for a gap."""
    if found is None:
        return ""
    sign = "+" if signed else ""
    text = f"{found['gap' if signed else 'value']:{sign}.{digits}f}{unit}"
    if "margin" in found:
        text += f" [{found['margin'][0]:{sign}.{digits}f}, {found['margin'][1]:{sign}.{digits}f}]"
    return text


def main() -> int:
    global CARD
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("name", help="a run of boards/gate.sh")
    parser.add_argument("--baseline", default="shipped")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    CARD = scorecard()
    candidate_model, baseline_model = ("gate", args.name), ("gate", args.baseline)
    hebrew = writes_hebrew(candidate_model)
    table = []
    for measure in measures():
        scale = measure["scale"]
        digits = 1 if measure["metric"] in ("bad", "silent", "invented", "speed", "any_word") else 2
        board = measure["sets"][0][0]
        mine, theirs = column(candidate_model, measure), column(baseline_model, measure)
        is_hebrew = measure["language"] == "he"
        if is_hebrew and not hebrew:
            mine = None
        if is_hebrew and not writes_hebrew(baseline_model):
            theirs = None
        row = {"measure": measure["label"], "unit": measure["unit"], "digits": digits,
               "drawn_by": "clips" if measure["metric"] == "speed" else DRAWN.get(board, "sentences"),
               "candidate": number(mine, scale) if mine else None, "shipped": number(theirs, scale) if theirs else None,
               "gap": paired(theirs, mine, scale) if mine and theirs else None, "rivals": {}, "goal": measure["goal"][2]}
        compared = None
        for shown, folder in {**RIVALS, **({"the Hebrew model": HEBREW_MODEL} if is_hebrew else {})}.items():
            other = column(("rival", folder), measure)
            if not other:
                continue
            entry = number(other, scale)
            if mine:
                against = paired(other, mine, scale)   # the candidate minus the rival
                entry.update(gap=against["gap"], gap_margin=against["margin"], gap_shown=against["shown"])
            if shown == "the Hebrew model":
                compared = against["relative"] if mine else None
                row["goal"] += f" ({entry['value']:.1f}%)"
                row["hebrew_model"] = entry
            else:
                row["rivals"][shown] = entry
        row["verdict"] = judge_row(measure, row["candidate"], row["shipped"], row["gap"], row["rivals"], compared)
        if measure["goal"][0] == "guard" and row["shipped"]:
            row["goal"] = f"at most {guard_limit(row['shipped']):.{digits}f} over shipped"
        if is_hebrew and not hebrew:
            row["note"], row["verdict"] = "writes no Hebrew", "fail"
        table.append(row)
    table.append(dictation_row(args.name, args.baseline))
    table += single_rows(args.name, args.baseline)

    header = ["Measure", "Drawn", args.name, f"{args.baseline} (the model we ship)", "Gap to it", *RIVALS, "Goal", "Verdict"]
    lines = []
    for row in table:
        unit, digits = row["unit"], row["digits"]
        rivals = [(cell(row["rivals"].get(name), unit, digits) + ("" if row["rivals"][name].get("gap_shown", True) else " ~"))
                  if name in row["rivals"] else "" for name in RIVALS]
        some = row["candidate"] or row["shipped"] or next(iter(row["rivals"].values()), None) or {}
        drawn = f"{some['drawn']} {row['drawn_by']}" if some.get("drawn") else ""
        lines.append([row["measure"], drawn, row.get("note") or cell(row["candidate"], unit, digits), cell(row["shipped"], unit, digits),
                      cell(row["gap"], unit, digits, signed=True), *rivals, row["goal"], row["verdict"]])
    for who in dict.fromkeys((args.name, args.baseline)):
        path = GATE / who / "private.json"
        if path.exists():   # totals only, and only on the screen
            total = json.loads(path.read_text())["total"]
            lines.append([f"Private English takes of {who}, written in the wrong alphabet", "", f"{total['wrong']} of {total['decodes']}",
                          "", "", *[""] * len(RIVALS), "no more than shipped", "on this Mac only"])
    print("| " + " | ".join(header) + " |")
    print("|" + "---|" * len(header))
    for line in lines:
        print("| " + " | ".join(line) + " |")
    verdicts = [row["verdict"] for row in table]
    summary = {verdict: verdicts.count(verdict) for verdict in dict.fromkeys(verdicts)}
    print("\n" + ", ".join(f"{count} {verdict}" for verdict, count in summary.items()))
    if args.out:
        runs = json.loads((GATE / args.name / "run.json").read_text())
        args.out.write_text(json.dumps({
            "candidate": args.name, "baseline": args.baseline, "model": runs.get("_model"), "asr_bench": runs.get("_bench"),
            "rivals": RIVALS, "summary": summary, "rows": table,
            "speed_and_memory": {key: value for key, value in runs.items() if not key.startswith("_") and key != "langbug"},
        }, ensure_ascii=False, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
