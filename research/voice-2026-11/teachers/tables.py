#!/usr/bin/env python3
"""Markdown tables for README.md from results/<model>.json.

    python3 tables.py > tables.md
"""
from __future__ import annotations

import json

from common import OUT, RESULTS, SETS_OF

ORDER = {
    "en": ["en_fleurs", "pink5_en", "voice5_en"],
    "ru": ["ru_fleurs", "ruls", "golos_farfield", "golos_crowd", "sova_devices", "pink5_ru", "voice5_ru"],
    "he": ["he_fleurs"],
}
BOARD4 = ["ruls", "golos_farfield", "golos_crowd", "sova_devices"]
LABEL = {"en_fleurs": "FLEURS", "ru_fleurs": "FLEURS", "he_fleurs": "FLEURS", "pink5_en": "pink noise",
         "voice5_en": "second voice", "pink5_ru": "pink noise", "voice5_ru": "second voice", "ruls": "RuLS",
         "golos_farfield": "Golos far", "golos_crowd": "Golos crowd", "sova_devices": "SOVA"}

# name: (shown as, how it ran, license of the weights and any term on training with its output)
MODELS = {
    "ultra-q4km-cpu": ("**Parakeet Ultra, shipped**", "Q4_K_M, processor", "CC BY 4.0; none"),
    "fluid-speech-pro": ("**Fluid Speech Pro**", "F32, PyTorch on MPS, greedy", "CC BY 4.0; none"),
    "qwen3-asr-1.7b": ("Qwen3-ASR 1.7B", "Q8_0, Metal", "Apache-2.0; none"),
    "canary-qwen-2.5b": ("Canary-Qwen 2.5B", "Q8_0, Metal", "CC BY 4.0; none"),
    "whisper-large-v3": ("Whisper large-v3", "Q8_0, Metal", "Apache-2.0 (MIT code); none"),
    "whisper-large-v3-turbo": ("Whisper large-v3-turbo", "Q8_0, Metal", "MIT; none"),
    "thewhisper-large-v3-turbo": ("TheStage thewhisper-large-v3-turbo", "Q8_0 (converted here), Metal",
                                  "CC BY 4.0; none"),
    "canary-1b-v2": ("Canary-1b-v2", "Q8_0, Metal", "CC BY 4.0; none"),
    "cohere-transcribe": ("Cohere Transcribe 03-2026", "Q8_0, Metal", "Apache-2.0; none"),
    "voxtral-mini-4b-realtime": ("Voxtral Mini 4B Realtime", "Q4_K_M, Metal", "Apache-2.0; none"),
    "gigaam-v3-rnnt": ("GigaAM-v3 RNNT", "Q8_0, Metal", "MIT; none (Sber, see sanctions note)"),
    "gigaam-v3-e2e-rnnt": ("GigaAM-v3 e2e RNNT", "Q8_0, Metal", "MIT; none (Sber, see sanctions note)"),
    "hebrew-parakeet": ("Hebrew Parakeet, shipped", "Q8_0, Metal", "CC BY 4.0; none"),
}


def load() -> dict[str, dict]:
    out = {}
    for path in sorted(RESULTS.glob("*.json")):
        data = json.loads(path.read_text())
        if isinstance(data, dict) and data.get("model") in MODELS:
            out[data["model"]] = data
    return {name: out[name] for name in MODELS if name in out}


def pct(entry: dict | None) -> str:
    if not entry:
        return "no"
    if "wer" not in entry:
        return "failed"
    return f"{entry['wer'] * 100:.2f}"


def f1(value) -> str:
    return "" if value is None else f"{value:.2f}"


def failures(sets: dict, names: list[str]) -> str:
    parts = []
    for key, label in (("empty", "empty"), ("wrong_script", "wrong alphabet"), ("runaway", "runaway"),
                       ("followed_other_voice", "followed the second voice")):
        count = sum(sets[n].get(key, 0) for n in names if n in sets and "wer" in sets[n])
        if count:
            parts.append(f"{count} {label}")
    return ", ".join(parts) or "none"


def pooled(sets: dict, names: list[str]) -> str:
    entries = [sets[n] for n in names if n in sets and "wer" in sets[n]]
    if len(entries) != len(names):
        return ""
    words = sum(e["reference_words"] for e in entries)
    return f"{sum(e['wer'] * e['reference_words'] for e in entries) / words * 100:.2f}"


def speed(data: dict, names: list[str]) -> str:
    entries = [data["sets"][n] for n in names if n in data["sets"] and data["sets"][n].get("compute_seconds")]
    if not entries:
        return ""
    return f"{sum(e['compute_seconds'] for e in entries) / sum(e['audio_seconds'] for e in entries) * 3600:.0f}"


def size(data: dict) -> str:
    file = data.get("file") or {}
    return f"{file['bytes'] / 1e9:.2f} GB" if file.get("bytes") else ""


def table(models: dict, language: str) -> str:
    order = ORDER[language]
    head = ["model", f"{LABEL[order[0]]}", f"{LABEL[order[0]]} without digits"] + [LABEL[n] for n in order[1:]]
    if language == "ru":
        head.append("4 board sets")
    head += ["punct. F1", "capitals F1", "s per audio hour", "file, run as", "license; output term", "failures"]
    lines = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    rows = []
    for name, data in models.items():
        sets = data["sets"]
        if not any(n in sets for n in SETS_OF[language]):
            continue
        main = sets.get(order[0], {})
        plain = main.get("no_digit_wer")
        row = [MODELS[name][0], pct(main), "" if plain is None else f"{plain * 100:.2f}"]
        row += [pct(sets.get(n)) for n in order[1:]]
        if language == "ru":
            row.append(pooled(sets, BOARD4))
        row += [f1(main.get("punctuation_micro_f1")), f1(main.get("capitalization_f1")) if language != "he" else "",
                speed(data, SETS_OF[language]), f"{size(data)}, {MODELS[name][1]}", MODELS[name][2],
                failures(sets, order)]
        rows.append((main.get("wer", 9), "| " + " | ".join(row) + " |"))
    lines += [line for _, line in sorted(rows)]
    return "\n".join(lines)


PHONE = {  # name: (shown as, languages it covers for us, license)
    "ultra-q4km-cpu": ("**Parakeet Ultra, shipped** (Q4_K_M)", "en ru", "CC BY 4.0"),
    "fluid-speech-mini-onnx": ("Fluid Speech Mini (ONNX, onnxruntime)", "en", "CC BY 4.0"),
    "phone-nemotron-3.5-asr-streaming-0.6b": ("Nemotron 3.5 ASR streaming 0.6B (Q8_0)", "en ru he", "OpenMDW-1.1"),
    "phone-parakeet-tdt_ctc-110m": ("Parakeet TDT-CTC 110M (Q8_0)", "en", "CC BY 4.0"),
    "phone-canary-180m-flash": ("Canary 180M flash (Q8_0)", "en", "CC BY 4.0"),
    "phone-moonshine-streaming-medium": ("Moonshine streaming medium (Q8_0)", "en", "MIT"),
    "phone-moonshine-streaming-small": ("Moonshine streaming small (Q8_0)", "en", "MIT"),
    "phone-moonshine-base": ("Moonshine base (Q8_0)", "en", "MIT"),
    "phone-whisper-small": ("Whisper small (Q8_0)", "en ru he", "Apache-2.0"),
    "phone-whisper-base": ("Whisper base (Q8_0)", "en ru he", "Apache-2.0"),
    "phone-apple-speechtranscriber": ("Apple SpeechTranscriber (macOS 27)", "en", "Apple SDK terms"),
}


def phone_table() -> str:
    head = ["model", "English FLEURS", "pink noise", "second voice", "Russian FLEURS", "4 Russian board sets",
            "Russian noise (pink, voice)", "Hebrew FLEURS", "file", "peak memory",
            "s per audio hour of English FLEURS (processor)",
            "license", "failures"]
    lines = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    rows = []
    for name, (shown, languages, license_) in PHONE.items():
        path = RESULTS / f"{name}.json"
        if not path.exists():
            rows.append((99, f"| {shown} | not measured |" + " |" * (len(head) - 2)))
            continue
        data = json.loads(path.read_text())
        sets = data["sets"]
        again = RESULTS / f"{name}-speed.json"  # Ultra's English FLEURS run again, under the phone class's load
        if again.exists():
            sets = {**sets, "en_fleurs": {**sets["en_fleurs"], **{k: v for k, v in json.loads(again.read_text())[
                "sets"]["en_fleurs"].items() if k in ("compute_seconds", "audio_seconds")}}}
            data = {**data, "sets": sets}
        cell = lambda n, lang: pct(sets.get(n)) if lang in languages.split() else "no"
        peak = max((sets[n].get("peak_footprint_bytes") or sets[n].get("max_rss_bytes") or 0) for n in sets)
        service = OUT / name / "xpc_memory_en_fleurs.json"  # Apple recognizes in a system service
        if service.exists():
            peak += json.loads(service.read_text())["localspeechrecognition_max_rss_kb"] * 1024
        all_sets = [n for n in sets if "wer" in sets[n]]
        row = [shown, cell("en_fleurs", "en"), cell("pink5_en", "en"), cell("voice5_en", "en"),
               cell("ru_fleurs", "ru"), pooled(sets, BOARD4) if "ru" in languages.split() else "no",
               f"{cell('pink5_ru', 'ru')}, {cell('voice5_ru', 'ru')}" if "ru" in languages.split() else "no",
               cell("he_fleurs", "he"),
               "0.38 GB on disk, system asset" if service.exists() else size(data),
               f"{peak / 1e9:.2f} GB" if peak else "", speed(data, ["en_fleurs"]), license_,
               failures(sets, all_sets)]
        rows.append((sets.get("en_fleurs", {}).get("wer", 9), "| " + " | ".join(row) + " |"))
    return "\n".join(lines + [line for _, line in sorted(rows)])


AGREE = [  # result file, shown as
    ("agree-en-qwen3-asr-1.7b+thewhisper-large-v3-turbo", "English: Qwen3-ASR + TheStage Whisper (chosen)"),
    ("agree-en-qwen3-asr-1.7b+canary-qwen-2.5b", "English: Qwen3-ASR + Canary-Qwen"),
    ("agree-en-qwen3-asr-1.7b+fluid-speech-pro", "English: Qwen3-ASR + Fluid Speech Pro"),
    ("agree-en-qwen3-asr-1.7b+whisper-large-v3", "English: Qwen3-ASR + Whisper large-v3"),
    ("agree-en-qwen3-asr-1.7b+whisper-large-v3-turbo", "English: Qwen3-ASR + Whisper large-v3-turbo"),
    ("agree-en-fluid-speech-pro+thewhisper-large-v3-turbo", "English: Fluid Speech Pro + TheStage Whisper"),
    ("agree-ru-gigaam-v3-rnnt+whisper-large-v3-turbo", "Russian: GigaAM RNNT + Whisper large-v3-turbo (chosen)"),
    ("agree-ru-gigaam-v3-rnnt+whisper-large-v3", "Russian: GigaAM RNNT + Whisper large-v3"),
    ("agree-ru-gigaam-v3-rnnt+gigaam-v3-e2e-rnnt", "Russian: GigaAM RNNT + GigaAM e2e"),
    ("agree-ru-gigaam-v3-rnnt+fluid-speech-pro", "Russian: GigaAM RNNT + Fluid Speech Pro"),
    ("agree-ru-gigaam-v3-rnnt+qwen3-asr-1.7b", "Russian: GigaAM RNNT + Qwen3-ASR"),
    ("agree-he-hebrew-parakeet+whisper-large-v3", "Hebrew: Hebrew Parakeet + Whisper large-v3"),
    ("agree-he-hebrew-parakeet+whisper-large-v3-turbo", "Hebrew: Hebrew Parakeet + Whisper large-v3-turbo"),
]
VOTES = [
    ("agree-en-qwen3-asr-1.7b+thewhisper-large-v3-turbo+fluid-speech-pro", "English: Qwen3-ASR, TheStage, Fluid Pro"),
    ("agree-en-qwen3-asr-1.7b+canary-qwen-2.5b+fluid-speech-pro", "English: Qwen3-ASR, Canary-Qwen, Fluid Pro"),
    ("agree-ru-gigaam-v3-rnnt+fluid-speech-pro+whisper-large-v3", "Russian: GigaAM RNNT, Fluid Pro, Whisper large-v3"),
    ("agree-ru-gigaam-v3-e2e-rnnt+gigaam-v3-rnnt+whisper-large-v3", "Russian: GigaAM e2e, GigaAM RNNT, Whisper large-v3"),
]


def percent(value) -> str:
    return "" if value is None else f"{value * 100:.2f}%"


def agreement_table() -> str:
    head = ["pair, all sets of the language", "clips", "kept at 5%", "errors of the first one's labels on kept",
            "of the second one's", "Ultra on kept", "Ultra on all", "kept, labels: FLEURS", "pink noise",
            "second voice"]
    lines = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    for file, shown in AGREE:
        path = RESULTS / f"{file}.json"
        if not path.exists():
            continue
        data = json.loads(path.read_text())["sets"]
        five = data["all"]["pair"]["thresholds"]["0.05"]
        language = file.split("-")[1]
        cells = []
        for prefix in ("fleurs", "pink5", "voice5"):
            name = f"{language}_fleurs" if prefix == "fleurs" else f"{prefix}_{language}"
            if name in data and data[name].get("clips"):
                t = data[name]["pair"]["thresholds"]["0.05"]
                cells.append(f"{t['kept_share'] * 100:.0f}%, {percent((t['kept_a'] or {}).get('wer'))}")
            else:
                cells.append("")
        lines.append("| " + " | ".join([shown, str(data["all"]["clips"]), f"{five['kept_share'] * 100:.0f}%",
                                         percent(five["kept_a"]["wer"]), percent(five["kept_b"]["wer"]),
                                         percent((five.get("kept_student") or {}).get("wer")),
                                         percent((data["all"].get("student_all") or {}).get("wer"))] + cells) + " |")
    return "\n".join(lines)


def thresholds_table() -> str:
    lines = ["| pair | 0% | 5% | 10% | 20% |", "|---|---|---|---|---|"]
    for file, shown in AGREE:
        path = RESULTS / f"{file}.json"
        if not path.exists() or "(chosen)" not in shown and "e2e" not in shown and "Fluid Speech Pro + TheStage" not in shown:
            continue
        t = json.loads(path.read_text())["sets"]["all"]["pair"]["thresholds"]
        lines.append(f"| {shown} | " + " | ".join(f"{t[k]['kept_share'] * 100:.0f}%, {percent(t[k]['kept_a']['wer'])}"
                                                   for k in ("0.00", "0.05", "0.10", "0.20")) + " |")
    return "\n".join(lines)


def vote_table() -> str:
    lines = ["| three teachers | first one alone | vote, every clip | two of three agree at 5%: kept, errors |",
             "|---|---|---|---|"]
    for file, shown in VOTES:
        path = RESULTS / f"{file}.json"
        if not path.exists():
            continue
        data = json.loads(path.read_text())
        entry = data["sets"]["all"]
        first = entry["each"][data["teachers"][0]]["wer"]
        two = entry["two_of_three_5pct"]
        lines.append(f"| {shown} | {percent(first)} | {percent(entry['vote']['wer'])} | "
                     f"{two['kept_share'] * 100:.0f}%, {percent(two['kept']['wer'])} |")
    return "\n".join(lines)


def main() -> None:
    models = load()
    for language, title in (("en", "English"), ("ru", "Russian"), ("he", "Hebrew")):
        print(f"### {title}\n\n{table(models, language)}\n")
    print(f"### Phone class\n\n{phone_table()}\n")
    print(f"### Agreement\n\n{agreement_table()}\n\n{thresholds_table()}\n\n{vote_table()}\n")


if __name__ == "__main__":
    main()
