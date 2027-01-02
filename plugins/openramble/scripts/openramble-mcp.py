#!/usr/bin/env python3
"""OpenRamble local stdio MCP server — pure Python 3 stdlib, zero network sockets.

Reads local OpenRamble dictation history, meeting recordings, and dictionary data
directly from disk (macOS, Linux, and Windows) and exposes them over JSON-RPC 2.0
on stdin/stdout:
  - last_dictation
  - search_dictations
  - list_meetings
  - get_meeting
  - search_meetings
  - search
  - personalize_verify

`listen` asks the running Mac app for one spoken answer through its command-line tool.
"""

from __future__ import annotations

import datetime as dt
import functools
import json
import math
import os
import plistlib
import re
import struct
import subprocess
import sys
import unicodedata
from pathlib import Path
from typing import Any, Mapping

SERVER_NAME = "openramble"
SERVER_VERSION = "0.5.0"
DEFAULT_PROTOCOL_VERSION = "2025-03-26"
SUPPORTED_PROTOCOL_VERSIONS = {
    "2024-11-05",
    "2025-03-26",
    "2025-06-18",
}

# Swift Foundation JSONEncoder encodes Date as seconds since 2001-01-01T00:00:00Z.
APPLE_REFERENCE_EPOCH_OFFSET = 978307200.0

# Exact Russian case endings from Packages/DictationCore/Sources/DictationCore/DictionaryReplacements.swift
RUSSIAN_CASE_ENDINGS = (
    "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям", "ах", "ях",
    "а", "е", "и", "ы", "у", "ю", "я",
)

# Exact Cyrillic phonetic tables from Packages/DictationCore/Sources/DictationCore/PhoneticMatching.swift
PHONETIC_VOWELS = {
    "а": "а", "о": "а", "ё": "а",
    "е": "е", "и": "е", "э": "е", "ы": "е",
    "у": "у", "ю": "у",
    "я": "я",
}
PHONETIC_PAIRED = {
    "б": "п", "п": "п",
    "в": "ф", "ф": "ф",
    "г": "к", "к": "к",
    "д": "т", "т": "т",
    "ж": "ш", "ш": "ш",
    "з": "с", "с": "с",
}
PHONETIC_OBSTRUENTS = set("бпвфгкдтжшзсхцчщ")
PHONETIC_MIN_LETTERS = 5
PHONETIC_MAX_WINDOW = 3

# Common single words that should never become unguarded spoken triggers.
COMMON_COLLISION_WORDS = frozenset({
    "a", "an", "and", "are", "as", "at", "be", "but", "by", "can", "code", "data",
    "do", "for", "from", "get", "go", "have", "he", "her", "here", "his", "how",
    "i", "if", "in", "into", "is", "it", "its", "just", "like", "main", "make",
    "me", "more", "my", "new", "no", "not", "now", "of", "on", "one", "only",
    "or", "our", "out", "over", "run", "say", "see", "set", "she", "so", "some",
    "take", "test", "than", "that", "the", "their", "them", "then", "there",
    "they", "this", "time", "to", "up", "us", "use", "was", "way", "we", "well",
    "what", "when", "where", "which", "who", "why", "will", "with", "work",
    "would", "you", "your",
    "и", "в", "во", "не", "что", "он", "на", "я", "с", "со", "как", "а", "то",
    "все", "она", "так", "его", "но", "да", "ты", "к", "у", "же", "вы", "за",
    "бы", "по", "только", "ее", "мне", "было", "вот", "от", "меня", "еще",
    "нет", "о", "из", "ему", "теперь", "когда", "даже", "ну", "вдруг", "ли",
    "если", "уже", "или", "ни", "быть", "был", "него", "до", "вас", "нибудь",
    "опять", "уж", "вам", "ведь", "там", "потом", "себя", "ничего", "ей",
    "может", "они", "тут", "где", "есть", "надо", "ней", "для", "мы", "тебя",
    "их", "чем", "была", "сам", "чтоб", "без", "будто", "чего", "раз", "тоже",
    "себе", "под", "будет", "ж", "тогда", "кто", "этот", "того", "потому",
    "этого", "какой", "совсем", "ним", "здесь", "этом", "один", "почти", "мой",
    "тем", "чтобы", "нее", "сейчас", "были", "куда", "зачем", "всех", "никогда",
    "можно", "при", "наконец", "два", "об", "другой", "хоть", "после", "над",
    "больше", "тот", "через", "эти", "нас", "про", "всего", "них", "какая",
    "много", "разве", "три", "эту", "моя", "впрочем", "хорошо", "свою", "этой",
    "перед", "иногда", "лучше", "чуть", "том", "нельзя", "такой", "им", "более",
    "всегда", "конечно", "всю", "между", "центр", "центре", "комета", "тепло",
    "столы",
})


# ---------------------------------------------------------------------------
# Local path resolution & storage readers (100% offline, disk only)
# ---------------------------------------------------------------------------


def support_base(
    platform: str | None = None,
    env: Mapping[str, str] | None = None,
) -> Path:
    env_map = os.environ if env is None else env
    override = env_map.get("OPENRAMBLE_SUPPORT_ROOT", "").strip()
    if override:
        return Path(override).expanduser()
    plat = sys.platform if platform is None else platform
    if plat == "darwin":
        return Path("~/Library/Application Support").expanduser()
    if plat.startswith("win") or plat == "cygwin":
        local = env_map.get("LOCALAPPDATA", "").strip()
        if local:
            return Path(local).expanduser()
        return Path("~/AppData/Local").expanduser()
    xdg = env_map.get("XDG_DATA_HOME", "").strip()
    if xdg:
        return Path(xdg).expanduser()
    return Path("~/.local/share").expanduser()


def app_data_root(
    platform: str | None = None,
    env: Mapping[str, str] | None = None,
) -> Path:
    env_map = os.environ if env is None else env
    base = support_base(platform=platform, env=env_map)
    if env_map.get("OPENRAMBLE_SUPPORT_ROOT", "").strip():
        return base / "OpenRamble"
    plat = sys.platform if platform is None else platform
    if plat == "darwin" or plat.startswith("win") or plat == "cygwin":
        return base / "OpenRamble"
    lower = base / "openramble"
    if lower.is_dir() or not (base / "OpenRamble").is_dir():
        return lower
    return base / "OpenRamble"


def history_directory() -> Path:
    override = os.environ.get("OPENRAMBLE_HISTORY_PATH", "").strip()
    if override:
        path = Path(override).expanduser()
        return path.parent if path.suffix == ".json" else path
    return app_data_root() / "History"


def history_file() -> Path:
    override = os.environ.get("OPENRAMBLE_HISTORY_PATH", "").strip()
    if override:
        path = Path(override).expanduser()
        return path if path.suffix == ".json" else path / "history.json"
    return history_directory() / "history.json"


def recordings_root(
    platform: str | None = None,
    env: Mapping[str, str] | None = None,
) -> Path:
    env_map = os.environ if env is None else env
    override = env_map.get("OPENRAMBLE_RECORDINGS_ROOT", "").strip()
    if override:
        return Path(override).expanduser()
    root = app_data_root(platform=platform, env=env_map)
    preferred = root / "Recordings"
    if preferred.is_dir():
        return preferred
    lowercase = root / "recordings"
    if lowercase.is_dir():
        return lowercase
    return preferred


def parse_timestamp_iso(raw: Any) -> str:
    if isinstance(raw, str) and raw.strip():
        return raw.strip()
    if isinstance(raw, (int, float)):
        value = float(raw)
        # Apple Reference Date for years 1970..2038 sits well below 1.2e9.
        # Unix epoch for years >= 2008 sits above 1.2e9.
        unix_ts = value if value >= 1_200_000_000 else value + APPLE_REFERENCE_EPOCH_OFFSET
        return dt.datetime.fromtimestamp(unix_ts, tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return ""


def wav_duration_seconds(path: Path) -> float | None:
    if not path.is_file():
        return None
    try:
        size = path.stat().st_size
        if size < 44:
            return None
        with open(path, "rb") as handle:
            header = handle.read(44)
        if len(header) < 44 or header[0:4] != b"RIFF" or header[8:12] != b"WAVE":
            return None
        byte_rate = struct.unpack("<I", header[28:32])[0]
        if byte_rate == 0:
            return None
        header_data_size = struct.unpack("<I", header[40:44])[0]
        if header[36:40] == b"data" and header_data_size > 0:
            data_bytes = header_data_size
        else:
            data_bytes = max(0, size - 44)
        return round(data_bytes / float(byte_rate), 3)
    except OSError:
        return None


def load_history_entries() -> list[dict[str, Any]]:
    path = history_file()
    if not path.is_file():
        return []
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return []
    if not isinstance(raw, list):
        return []
    base_dir = path.parent
    results: list[dict[str, Any]] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        audio_name = item.get("audioFileName")
        audio_path: Path | None = None
        if isinstance(audio_name, str) and audio_name:
            candidate = base_dir / audio_name
            if candidate.is_file():
                audio_path = candidate
        duration = item.get("durationSeconds")
        if duration is None and audio_path is not None:
            duration = wav_duration_seconds(audio_path)
        app_category = item.get("appCategory")
        app_name = item.get("appName") or item.get("app") or app_category
        results.append(
            {
                "id": str(item.get("id", "")),
                "text": str(item.get("text", "")),
                "timestamp": parse_timestamp_iso(item.get("date") if "date" in item else item.get("timestamp")),
                "durationSeconds": float(duration) if isinstance(duration, (int, float)) else None,
                "language": item.get("language") if isinstance(item.get("language"), str) else None,
                "app": app_name if isinstance(app_name, str) else None,
                "appCategory": app_category if isinstance(app_category, str) else None,
                "isKept": bool(item.get("isKept", False)),
                "audioPath": str(audio_path) if audio_path is not None else None,
            }
        )
    return results


def load_meetings() -> list[dict[str, Any]]:
    root = recordings_root()
    if not root.is_dir():
        return []
    rows: list[dict[str, Any]] = []
    for entry in root.iterdir():
        if not entry.is_dir() or entry.name.startswith("."):
            continue
        meta_path = entry / "meta.json"
        if not meta_path.is_file():
            continue
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except Exception:
            continue
        if not isinstance(meta, dict):
            continue
        rec_id = str(meta.get("id") or entry.name)
        raw_started = meta.get("startedAt")
        if raw_started is None:
            raw_started = meta.get("createdAt")
        if raw_started is None:
            raw_started = meta.get("created_at")
        is_imported = bool(meta.get("isImported", False)) or (meta.get("importLanguage") is not None)
        rows.append(
            {
                "id": rec_id,
                "title": meta.get("title"),
                "startedAt": parse_timestamp_iso(raw_started),
                "durationSeconds": _safe_float(meta.get("duration"), 0.0),
                "isMeeting": bool(meta.get("isMeeting", False)),
                "isImported": is_imported,
                "captureKind": str(meta.get("captureKind", "audio")),
                "transcriptionState": str(meta.get("transcriptionState", "none")),
                "hasSummary": meta.get("summary") is not None,
                "speakerNames": meta.get("speakerNames") if isinstance(meta.get("speakerNames"), dict) else {},
                "directory": str(entry),
                "_rawMeta": meta,
            }
        )
    rows.sort(key=lambda item: item.get("id", ""))
    rows.sort(key=lambda item: item.get("startedAt", ""), reverse=True)
    return rows


def _safe_float(raw: Any, default: float = 0.0) -> float:
    if isinstance(raw, bool) or raw is None:
        return default
    try:
        value = float(raw)
    except (TypeError, ValueError):
        return default
    if not math.isfinite(value):
        return default
    return value


def _normalize_search_text(text: str) -> str:
    folded = unicodedata.normalize("NFC", text).casefold().replace("ё", "е")
    return re.sub(r"\s+", " ", folded).strip()


def _search_tokens(text: str) -> list[str]:
    return re.findall(r"[^\W_]+", _normalize_search_text(text))


def _parse_iso_date(raw: Any, field_name: str) -> dt.date | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise ValueError(f"{field_name} must be an ISO date string (YYYY-MM-DD)")
    cleaned = raw.strip()
    if not cleaned:
        return None
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", cleaned):
        raise ValueError(f"{field_name} must be an ISO date (YYYY-MM-DD)")
    try:
        return dt.date.fromisoformat(cleaned)
    except ValueError as exc:
        raise ValueError(f"Invalid {field_name}: '{cleaned}'") from exc


def _timestamp_date(iso_ts: str) -> dt.date | None:
    text = iso_ts.strip()
    if not text:
        return None
    try:
        parsed = dt.datetime.fromisoformat(text.replace("Z", "+00:00"))
        if parsed.tzinfo is not None:
            parsed = parsed.astimezone(dt.timezone.utc)
        return parsed.date()
    except ValueError:
        pass
    if len(text) >= 10:
        try:
            return dt.date.fromisoformat(text[:10])
        except ValueError:
            return None
    return None


def _resolve_utterance_speaker(
    utt: dict[str, Any],
    speaker_names: dict[str, Any],
    show_speakers: bool,
) -> str:
    speaker_id = utt.get("speakerID")
    if isinstance(speaker_id, str) and speaker_id.strip():
        mapped = speaker_names.get(speaker_id)
        if isinstance(mapped, str) and mapped.strip():
            return mapped.strip()
        return speaker_id.strip()
    explicit = utt.get("speaker")
    if isinstance(explicit, str) and explicit.strip():
        return explicit.strip()
    if not show_speakers:
        return "Speaker"
    channel = str(utt.get("channel") or "").strip().lower()
    if channel == "microphone":
        return "You"
    if channel == "system":
        return "Others"
    return "Speaker"


def _speaker_matches_filter(
    utt: dict[str, Any],
    resolved_speaker: str,
    show_speakers: bool,
    speaker_filter: str | None,
) -> bool:
    if not speaker_filter:
        return True
    needle = _normalize_search_text(speaker_filter)
    if not needle:
        return True
    display_norm = _normalize_search_text(resolved_speaker)
    if needle in display_norm:
        return True
    raw_id = utt.get("speakerID")
    if isinstance(raw_id, str) and raw_id.strip():
        if needle in _normalize_search_text(raw_id):
            return True
    if show_speakers:
        channel = str(utt.get("channel") or "").strip().lower()
        if needle in ("you", "microphone") and channel == "microphone":
            return True
        if needle in ("them", "others", "system") and (
            channel == "system" or display_norm in ("them", "others")
        ):
            return True
    return False


def _match_utterance_rank(text: str, norm_query: str, query_tokens: list[str]) -> int | None:
    norm_text = _normalize_search_text(text)
    if not norm_text:
        return None
    if norm_query in norm_text:
        return 0
    if len(query_tokens) > 1 and all(tok in norm_text for tok in query_tokens):
        return 1
    return None


def _clip_left(text: str, max_chars: int = 140) -> str:
    cleaned = re.sub(r"\s+", " ", text).strip()
    if len(cleaned) <= max_chars:
        return cleaned
    tail = cleaned[-max_chars:]
    space = tail.find(" ")
    if 0 < space < max_chars // 2:
        tail = tail[space + 1 :]
    return "..." + tail


def _clip_right(text: str, max_chars: int = 140) -> str:
    cleaned = re.sub(r"\s+", " ", text).strip()
    if len(cleaned) <= max_chars:
        return cleaned
    head = cleaned[:max_chars]
    space = head.rfind(" ")
    if space > max_chars // 2:
        head = head[:space]
    return head + "..."


def _clip_around_match(text: str, norm_query: str, max_chars: int = 320) -> str:
    cleaned = re.sub(r"\s+", " ", text).strip()
    if len(cleaned) <= max_chars:
        return cleaned
    norm_cleaned = _normalize_search_text(cleaned)
    pos = norm_cleaned.find(norm_query)
    if pos < 0:
        tokens = _search_tokens(norm_query)
        for tok in tokens:
            pos = norm_cleaned.find(tok)
            if pos >= 0:
                break
    if pos < 0:
        return _clip_right(cleaned, max_chars)
    half = max_chars // 2
    start = max(0, min(pos, len(cleaned)) - half)
    end = min(len(cleaned), start + max_chars)
    start = max(0, end - max_chars)
    snippet = cleaned[start:end]
    if start > 0:
        space = snippet.find(" ")
        if 0 < space < 40:
            snippet = snippet[space + 1 :]
        snippet = "..." + snippet
    if end < len(cleaned):
        space = snippet.rfind(" ")
        if space > len(snippet) - 40 and space > 0:
            snippet = snippet[:space]
        snippet = snippet + "..."
    return snippet


def _build_match_passage(
    entries: list[tuple[str, str]],
    index: int,
    norm_query: str,
    include_speaker_prefix: bool,
) -> str:
    lines: list[str] = []
    if index > 0:
        prev_speaker, prev_text = entries[index - 1]
        snippet = _clip_left(prev_text)
        lines.append(f"{prev_speaker}: {snippet}" if include_speaker_prefix else snippet)
    curr_speaker, curr_text = entries[index]
    curr_snippet = _clip_around_match(curr_text, norm_query)
    lines.append(f"{curr_speaker}: {curr_snippet}" if include_speaker_prefix else curr_snippet)
    if index + 1 < len(entries):
        next_speaker, next_text = entries[index + 1]
        snippet = _clip_right(next_text)
        lines.append(f"{next_speaker}: {snippet}" if include_speaker_prefix else snippet)
    return "\n".join(lines)


def format_clock(seconds: float) -> str:
    total = max(0, int(round(seconds)))
    hours, rem = divmod(total, 3600)
    minutes, secs = divmod(rem, 60)
    if hours > 0:
        return f"{hours}:{minutes:02d}:{secs:02d}"
    return f"{minutes:02d}:{secs:02d}"


def format_speaker(utt: dict[str, Any], speaker_names: dict[str, str], show_speakers: bool) -> str | None:
    if not show_speakers:
        return None
    speaker_id = utt.get("speakerID")
    if isinstance(speaker_id, str) and speaker_id:
        return str(speaker_names.get(speaker_id, speaker_id))
    channel = utt.get("channel")
    if channel == "microphone":
        return "You"
    if channel == "system":
        return "Others"
    return "Speaker"


def format_meeting_markdown(meta: dict[str, Any], utterances: list[dict[str, Any]]) -> str:
    title = (meta.get("title") or "").strip() or "Untitled recording"
    started = parse_timestamp_iso(meta.get("startedAt"))
    duration = float(meta.get("duration", 0.0) or 0.0)
    speaker_names = meta.get("speakerNames") if isinstance(meta.get("speakerNames"), dict) else {}
    show_speakers = not bool(meta.get("isImported", False))

    lines = [
        f"# {title}",
        "",
        f"- ID: {meta.get('id', '')}",
        f"- Started: {started}",
        f"- Duration: {format_clock(duration)}",
        f"- Segments: {len(utterances)}",
    ]
    summary = meta.get("summary")
    if isinstance(summary, dict):
        overview = str(summary.get("overview", "")).strip()
        if overview:
            lines.extend(["", "## Summary", "", overview])
        for heading, key in (("Decisions", "decisions"), ("Action items", "actionItems"), ("Open questions", "openQuestions")):
            items = [str(x).strip() for x in (summary.get(key) or []) if str(x).strip()]
            if items:
                lines.extend(["", f"### {heading}", ""])
                lines.extend(f"- {item}" for item in items)

    lines.extend(["", "## Transcript", ""])
    if not utterances:
        lines.append("(No transcript segments)")
    else:
        for utt in utterances:
            text = str(utt.get("text", "")).strip()
            if not text:
                continue
            ts = format_clock(float(utt.get("start", 0.0) or 0.0))
            speaker = format_speaker(utt, speaker_names, show_speakers)
            if speaker:
                lines.append(f"**[{ts}] {speaker}:** {text}")
            else:
                lines.append(f"**[{ts}]** {text}")
    return "\n".join(lines) + "\n"


def format_meeting_text(meta: dict[str, Any], utterances: list[dict[str, Any]]) -> str:
    speaker_names = meta.get("speakerNames") if isinstance(meta.get("speakerNames"), dict) else {}
    show_speakers = not bool(meta.get("isImported", False))
    lines: list[str] = []
    for utt in utterances:
        text = str(utt.get("text", "")).strip()
        if not text:
            continue
        speaker = format_speaker(utt, speaker_names, show_speakers)
        lines.append(f"{speaker}: {text}" if speaker else text)
    return "\n".join(lines)


def load_installed_dictionary() -> list[dict[str, Any]]:
    override = os.environ.get("OPENRAMBLE_DICTIONARY_PATH", "").strip()
    if override:
        path = Path(override).expanduser()
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                return _normalize_replacement_list(data.get("replacements") if isinstance(data, dict) else data)
            except Exception:
                return []
        return []

    suite = os.environ.get("OPENRAMBLE_DEFAULTS_SUITE", "").strip() or "is.waiwai.dictation"
    plist_path = Path("~/Library/Preferences").expanduser() / f"{suite}.plist"
    raw_bytes: bytes | None = None
    if plist_path.is_file():
        try:
            raw_bytes = plist_path.read_bytes()
        except OSError:
            raw_bytes = None
    if raw_bytes is None:
        try:
            proc = subprocess.run(
                ["/usr/bin/defaults", "export", suite, "-"],
                capture_output=True,
                check=False,
                timeout=3,
            )
            if proc.returncode == 0 and proc.stdout:
                raw_bytes = proc.stdout
        except Exception:
            raw_bytes = None
    if not raw_bytes:
        return []
    try:
        plist = plistlib.loads(raw_bytes)
        encoded = plist.get("replacements")
        if isinstance(encoded, bytes):
            decoded = json.loads(encoded.decode("utf-8"))
            if isinstance(decoded, dict) and isinstance(decoded.get("items"), list):
                return _normalize_replacement_list(decoded["items"])
            if isinstance(decoded, list):
                return _normalize_replacement_list(decoded)
    except Exception:
        return []
    return []


# ---------------------------------------------------------------------------
# OpenRamble two-pass dictionary engine port for `personalize_verify`
# ---------------------------------------------------------------------------


def _normalize_replacement_list(items: Any) -> list[dict[str, Any]]:
    if not isinstance(items, list):
        return []
    normalized: list[dict[str, Any]] = []
    for raw in items:
        if not isinstance(raw, dict):
            continue
        written = str(raw.get("written", "")).strip()
        spoken = str(raw.get("spoken", written)).strip()
        if not spoken or not written:
            continue
        normalized.append(
            {
                "spoken": spoken,
                "written": written,
                "inflects": bool(raw.get("inflects", True)),
                "noAcousticBoost": bool(raw.get("noAcousticBoost", False)),
                "allowsPhoneticMatching": bool(raw.get("allowsPhoneticMatching", True)),
            }
        )
    return normalized


def _is_cyrillic_char(ch: str) -> bool:
    code = ord(ch)
    return 0x0400 <= code <= 0x04FF


def _is_inflectable(needle: str) -> bool:
    parts = [p for p in needle.split(" ") if p]
    if not parts or len(parts[-1]) < 4:
        return False
    return all(ch in (" ", "-") or _is_cyrillic_char(ch) for ch in needle)


def _exact_pattern(needle: str, inflected: bool) -> str:
    leading = r"(?<![^\W_])"
    trailing = r"(?![^\W_])"
    words = [w for w in needle.split(" ") if w]
    if not words or not inflected or not _is_inflectable(needle):
        return leading + re.escape(needle) + trailing

    last = words[-1]
    has_short_i = last.endswith("й")
    stem = last[:-1] if has_short_i else last
    tails_list = (("й",) + RUSSIAN_CASE_ENDINGS) if has_short_i else RUSSIAN_CASE_ENDINGS
    tails = "|".join(re.escape(t) for t in tails_list)
    head = r"\s+".join(re.escape(w) for w in words[:-1])
    prefix = (head + r"\s+") if head else ""
    return leading + prefix + re.escape(stem) + f"(?:{tails})?" + trailing


WORD_SPAN_RE = re.compile(r"[^\W_]+")


@functools.lru_cache(maxsize=65536)
def _phonetic_key(word: str) -> str:
    lowered = word.lower()
    squeezed: list[str] = []
    for ch in lowered:
        if not squeezed or squeezed[-1] != ch:
            squeezed.append(ch)
    out: list[str] = []
    n = len(squeezed)
    for idx, ch in enumerate(squeezed):
        is_last = idx == n - 1
        if ch in PHONETIC_VOWELS:
            out.append(ch if is_last else PHONETIC_VOWELS[ch])
            continue
        if ch in PHONETIC_PAIRED:
            if is_last or squeezed[idx + 1] in PHONETIC_OBSTRUENTS:
                out.append(PHONETIC_PAIRED[ch])
                continue
        out.append(ch)
    return "".join(out)


def _compact_cyrillic(phrase: str) -> str | None:
    letters: list[str] = []
    for ch in phrase.lower():
        if ch in (" ", "-"):
            continue
        if not _is_cyrillic_char(ch):
            return None
        letters.append(ch)
    return "".join(letters) if letters else None


class CompiledDictionary:
    """Pre-compiled two-pass OpenRamble replacement engine shared by verify tools."""

    def __init__(self, replacements: list[dict[str, Any]]) -> None:
        self.exact_rules: list[tuple[re.Pattern[str], str, tuple[str, ...]]] = []
        self.phonetic_exact_idx: dict[str, str] = {}
        self.phonetic_inflected_idx: dict[str, str] = {}

        ordered = sorted(replacements, key=lambda r: len(r["spoken"]), reverse=True)
        for rep in ordered:
            spoken = rep["spoken"].strip()
            if not spoken:
                continue
            inflected = bool(rep.get("inflects", True))
            pattern = _exact_pattern(spoken, inflected)
            written = rep["written"]
            try:
                compiled = re.compile(pattern, re.IGNORECASE)
            except re.error:
                continue
            if inflected and _is_inflectable(spoken):
                words = [w.lower() for w in spoken.split(" ") if w]
                last = words[-1]
                stem = last[:-1] if last.endswith("й") else last
                needles = tuple(words[:-1] + [stem])
            else:
                needles = (spoken.lower(),)
            self.exact_rules.append((compiled, written, needles))

        for rep in replacements:
            if not rep.get("allowsPhoneticMatching", True):
                continue
            compacted = _compact_cyrillic(rep["spoken"])
            if not compacted or len(compacted) < PHONETIC_MIN_LETTERS:
                continue
            key = _phonetic_key(compacted)
            self.phonetic_exact_idx.setdefault(key, rep["written"])
            if rep.get("inflects", True):
                stem = compacted[:-1] if compacted.endswith("й") else compacted
                self.phonetic_inflected_idx.setdefault(_phonetic_key(stem), rep["written"])

    def apply_exact(self, text: str) -> str:
        if not self.exact_rules or not text:
            return text
        result = text
        result_lower = text.lower()
        for compiled, written, needles in self.exact_rules:
            if not all(needle in result_lower for needle in needles):
                continue
            updated = compiled.sub(lambda _m, w=written: w, result)
            if updated != result:
                result = updated
                result_lower = result.lower()
        return result

    def apply_phonetic(self, text: str) -> str:
        if not self.phonetic_exact_idx or not text:
            return text
        words = [(m.start(), m.end(), m.group(0)) for m in WORD_SPAN_RE.finditer(text)]
        if not words:
            return text

        exact_idx = self.phonetic_exact_idx
        inflected_idx = self.phonetic_inflected_idx
        out: list[str] = []
        cursor = 0
        i = 0
        num_words = len(words)
        while i < num_words:
            matched = False
            max_size = min(PHONETIC_MAX_WINDOW, num_words - i)
            for size in range(max_size, 0, -1):
                window_start = words[i][0]
                window_end = words[i + size - 1][1]
                raw_slice = text[window_start:window_end]
                compacted = _compact_cyrillic(raw_slice)
                if not compacted or len(compacted) < PHONETIC_MIN_LETTERS:
                    continue
                written = exact_idx.get(_phonetic_key(compacted))
                if written is None and inflected_idx:
                    for ending in RUSSIAN_CASE_ENDINGS:
                        if compacted.endswith(ending) and len(compacted) - len(ending) >= 4:
                            stem = compacted[: -len(ending)]
                            candidate = inflected_idx.get(_phonetic_key(stem))
                            if candidate is not None:
                                written = candidate
                                break
                if written is not None:
                    out.append(text[cursor:window_start])
                    out.append(written)
                    cursor = window_end
                    i += size
                    matched = True
                    break
            if not matched:
                i += 1
        out.append(text[cursor:])
        return "".join(out)

    def apply(self, text: str) -> str:
        return self.apply_phonetic(self.apply_exact(text))

    def apply_with_changes(self, text: str) -> tuple[str, list[tuple[str, str, str]]]:
        """Apply both passes and record every changed span as (pass_name, before, after)."""
        changes: list[tuple[str, str, str]] = []
        result = text
        if self.exact_rules and result:
            result_lower = result.lower()
            for compiled, written, needles in self.exact_rules:
                if not all(needle in result_lower for needle in needles):
                    continue

                def _replace_exact(match: re.Match[str], w: str = written) -> str:
                    found = match.group(0)
                    if found != w:
                        changes.append(("exact", found, w))
                    return w

                updated = compiled.sub(_replace_exact, result)
                if updated != result:
                    result = updated
                    result_lower = result.lower()

        if self.phonetic_exact_idx and result:
            words = [(m.start(), m.end(), m.group(0)) for m in WORD_SPAN_RE.finditer(result)]
            if words:
                exact_idx = self.phonetic_exact_idx
                inflected_idx = self.phonetic_inflected_idx
                out: list[str] = []
                cursor = 0
                i = 0
                num_words = len(words)
                while i < num_words:
                    matched = False
                    max_size = min(PHONETIC_MAX_WINDOW, num_words - i)
                    for size in range(max_size, 0, -1):
                        window_start = words[i][0]
                        window_end = words[i + size - 1][1]
                        raw_slice = result[window_start:window_end]
                        compacted = _compact_cyrillic(raw_slice)
                        if not compacted or len(compacted) < PHONETIC_MIN_LETTERS:
                            continue
                        written = exact_idx.get(_phonetic_key(compacted))
                        if written is None and inflected_idx:
                            for ending in RUSSIAN_CASE_ENDINGS:
                                if compacted.endswith(ending) and len(compacted) - len(ending) >= 4:
                                    stem = compacted[: -len(ending)]
                                    candidate = inflected_idx.get(_phonetic_key(stem))
                                    if candidate is not None:
                                        written = candidate
                                        break
                        if written is not None:
                            if raw_slice != written:
                                changes.append(("phonetic", raw_slice, written))
                            out.append(result[cursor:window_start])
                            out.append(written)
                            cursor = window_end
                            i += size
                            matched = True
                            break
                    if not matched:
                        i += 1
                out.append(result[cursor:])
                result = "".join(out)

        return result, changes


def _apply_exact(replacements: list[dict[str, Any]], text: str) -> str:
    if not replacements or not text:
        return text
    return CompiledDictionary(replacements).apply_exact(text)


def _apply_phonetic(replacements: list[dict[str, Any]], text: str) -> str:
    if not replacements or not text:
        return text
    return CompiledDictionary(replacements).apply_phonetic(text)


def apply_dictionary(replacements: list[dict[str, Any]], text: str) -> str:
    if not replacements or not text:
        return text
    return CompiledDictionary(replacements).apply(text)


def count_term_occurrences(term: str, texts: list[str]) -> int:
    if not term:
        return 0
    pattern = re.compile(r"(?<![^\W_])" + re.escape(term) + r"(?![^\W_])")
    return sum(len(pattern.findall(t)) for t in texts)


def audit_candidate_safety(
    candidates: list[dict[str, Any]],
    collision_corpus: list[str],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Identify ambiguous/common spoken triggers and recommend safe gated flags."""
    unsafe: list[dict[str, Any]] = []
    collisions: list[dict[str, Any]] = []

    for rep in candidates:
        spoken = rep["spoken"].strip()
        written = rep["written"].strip()
        lowered = spoken.lower()
        tokens = [t for t in re.split(r"\s+", lowered) if t]
        reasons: list[str] = []

        if len(tokens) == 1 and lowered != written.lower():
            if lowered in COMMON_COLLISION_WORDS:
                reasons.append("spoken trigger is a common everyday word")
            elif len(lowered) <= 3:
                reasons.append("short single-token spoken trigger (<= 3 chars)")

        if reasons:
            unsafe.append(
                {
                    "spoken": spoken,
                    "written": written,
                    "reasons": reasons,
                    "recommended": {
                        "spoken": spoken,
                        "written": written,
                        "inflects": False,
                        "noAcousticBoost": True,
                        "allowsPhoneticMatching": False,
                    },
                }
            )

        compiled_rep = CompiledDictionary([rep]) if collision_corpus else None
        for sentence in collision_corpus:
            assert compiled_rep is not None
            rewritten = compiled_rep.apply(sentence)
            if rewritten != sentence and written not in sentence:
                collisions.append(
                    {
                        "spoken": spoken,
                        "written": written,
                        "before": sentence,
                        "after": rewritten,
                    }
                )

    return unsafe, collisions


# ---------------------------------------------------------------------------
# MCP Tool implementations
# ---------------------------------------------------------------------------


def tool_last_dictation(args: dict[str, Any]) -> dict[str, Any]:
    include_empty = bool(args.get("include_empty", False))
    entries = load_history_entries()
    if not entries:
        return {"found": False, "message": "No dictations found in local history."}
    chosen = entries[0] if include_empty else next((e for e in entries if e["text"].strip()), entries[0])
    return {"found": True, **chosen}


def tool_search_dictations(args: dict[str, Any]) -> dict[str, Any]:
    query = str(args.get("query", "")).strip()
    if not query:
        raise ValueError("query must be a non-empty string")
    raw_limit = args.get("limit", 10)
    limit = max(1, min(100, int(raw_limit))) if isinstance(raw_limit, (int, float)) else 10

    lowered = query.lower()
    tokens = [t for t in lowered.split() if t]
    entries = load_history_entries()

    exact_matches: list[dict[str, Any]] = []
    token_matches: list[dict[str, Any]] = []
    for entry in entries:
        haystack = " ".join(
            part for part in (entry.get("text") or "", entry.get("app") or "", entry.get("appCategory") or "") if part
        ).lower()
        if lowered in haystack:
            exact_matches.append(entry)
        elif len(tokens) > 1 and all(tok in haystack for tok in tokens):
            token_matches.append(entry)

    combined = exact_matches + token_matches
    sliced = combined[:limit]
    return {
        "query": query,
        "count": len(sliced),
        "totalMatches": len(combined),
        "results": sliced,
    }


def tool_list_meetings(args: dict[str, Any]) -> dict[str, Any]:
    raw_limit = args.get("limit", 20)
    limit = max(1, min(100, int(raw_limit))) if isinstance(raw_limit, (int, float)) else 20
    completed_only = bool(args.get("completed_only", False))

    meetings = load_meetings()
    if completed_only:
        meetings = [m for m in meetings if m.get("transcriptionState") == "complete"]
    cleaned = [{k: v for k, v in m.items() if k != "_rawMeta"} for m in meetings[:limit]]
    return {
        "count": len(cleaned),
        "total": len(meetings),
        "meetings": cleaned,
    }


def tool_get_meeting(args: dict[str, Any]) -> dict[str, Any]:
    query = str(args.get("id", "")).strip()
    if not query:
        raise ValueError("id is required (pass a recording UUID, unique prefix, or 'latest')")
    fmt = str(args.get("format", "markdown")).strip().lower()
    if fmt not in ("markdown", "json", "txt"):
        raise ValueError("format must be one of: markdown, json, txt")

    meetings = load_meetings()
    if query.lower() == "latest":
        if not meetings:
            raise ValueError("No local recordings found.")
        target = meetings[0]
    else:
        lowered = query.lower()
        matches = [m for m in meetings if m["id"].lower().startswith(lowered)]
        if not matches:
            raise ValueError(f"No recording matches '{query}'.")
        if len(matches) > 1:
            raise ValueError(f"Prefix '{query}' matches {len(matches)} recordings; provide more characters.")
        target = matches[0]

    rec_dir = Path(target["directory"])
    meta = target["_rawMeta"]
    utterances: list[dict[str, Any]] = []
    transcript_path = rec_dir / "transcript.json"
    if transcript_path.is_file():
        try:
            t_data = json.loads(transcript_path.read_text(encoding="utf-8"))
            if isinstance(t_data, dict) and isinstance(t_data.get("utterances"), list):
                utterances = t_data["utterances"]
        except Exception:
            utterances = []

    if fmt == "markdown":
        content: Any = format_meeting_markdown(meta, utterances)
    elif fmt == "txt":
        content = format_meeting_text(meta, utterances)
    else:
        content = {"metadata": meta, "utterances": utterances}

    return {
        "id": target["id"],
        "title": target.get("title"),
        "startedAt": target.get("startedAt"),
        "durationSeconds": target.get("durationSeconds"),
        "format": fmt,
        "utteranceCount": len(utterances),
        "content": content,
    }


def tool_search_meetings(args: dict[str, Any]) -> dict[str, Any]:
    query = str(args.get("query", "")).strip()
    if not query:
        raise ValueError("query must be a non-empty string")
    norm_query = _normalize_search_text(query)
    if not norm_query:
        raise ValueError("query must be a non-empty string")
    query_tokens = _search_tokens(query)

    raw_speaker = args.get("speaker")
    speaker_filter: str | None = None
    if raw_speaker is not None:
        if not isinstance(raw_speaker, str):
            raise ValueError("speaker must be a string")
        speaker_filter = raw_speaker.strip() or None

    date_from = _parse_iso_date(args.get("date_from"), "date_from")
    date_to = _parse_iso_date(args.get("date_to"), "date_to")

    raw_limit = args.get("limit", 20)
    if isinstance(raw_limit, (int, float)) and not isinstance(raw_limit, bool):
        limit = max(1, min(100, int(raw_limit)))
    else:
        limit = 20

    meetings = load_meetings()
    recordings_scanned = 0
    scored_matches: list[tuple[int, str, str, float, int, dict[str, Any]]] = []

    for meeting in meetings:
        created_at = str(meeting.get("startedAt") or "")
        if date_from is not None or date_to is not None:
            rec_date = _timestamp_date(created_at)
            if rec_date is None:
                continue
            if date_from is not None and rec_date < date_from:
                continue
            if date_to is not None and rec_date > date_to:
                continue

        recordings_scanned += 1
        transcript_path = Path(meeting["directory"]) / "transcript.json"
        if not transcript_path.is_file():
            continue
        try:
            t_data = json.loads(transcript_path.read_text(encoding="utf-8"))
        except Exception:
            continue
        if not isinstance(t_data, dict):
            continue
        raw_utterances = t_data.get("utterances")
        if not isinstance(raw_utterances, list) or not raw_utterances:
            continue

        speaker_names = meeting.get("speakerNames") if isinstance(meeting.get("speakerNames"), dict) else {}
        show_speakers = not bool(meeting.get("isImported", False))

        valid_rows: list[tuple[dict[str, Any], str, str, float, float]] = []
        for utt in raw_utterances:
            if not isinstance(utt, dict):
                continue
            text = str(utt.get("text") or "").strip()
            if not text:
                continue
            speaker = _resolve_utterance_speaker(utt, speaker_names, show_speakers)
            start_sec = max(0.0, _safe_float(utt.get("start"), 0.0))
            end_sec = max(start_sec, _safe_float(utt.get("end"), start_sec))
            valid_rows.append((utt, speaker, text, start_sec, end_sec))

        if not valid_rows:
            continue

        context_entries = [(speaker, text) for _, speaker, text, _, _ in valid_rows]
        include_prefix = show_speakers or any(
            isinstance(utt.get("speakerID"), str) and utt["speakerID"].strip()
            or isinstance(utt.get("speaker"), str) and utt["speaker"].strip()
            for utt, _, _, _, _ in valid_rows
        )

        for idx, (utt, speaker, text, start_sec, end_sec) in enumerate(valid_rows):
            if not _speaker_matches_filter(utt, speaker, show_speakers, speaker_filter):
                continue
            rank = _match_utterance_rank(text, norm_query, query_tokens)
            if rank is None:
                continue
            passage = _build_match_passage(context_entries, idx, norm_query, include_prefix)
            match_obj = {
                "recording_id": meeting["id"],
                "title": meeting.get("title"),
                "created_at": created_at,
                "speaker": speaker,
                "start_seconds": round(start_sec, 3),
                "end_seconds": round(end_sec, 3),
                "passage": passage,
            }
            scored_matches.append((rank, created_at, meeting["id"], start_sec, idx, match_obj))

    # Deterministic order: exact phrase before split-token, newest recording first,
    # recording_id ascending on timestamp ties, chronological within a recording.
    scored_matches.sort(key=lambda item: (item[3], item[4]))
    scored_matches.sort(key=lambda item: item[2])
    scored_matches.sort(key=lambda item: item[1], reverse=True)
    scored_matches.sort(key=lambda item: item[0])

    all_matches = [item[5] for item in scored_matches]
    sliced = all_matches[:limit]
    return {
        "query": query,
        "count": len(sliced),
        "total_matches": len(all_matches),
        "recordings_scanned": recordings_scanned,
        "matches": sliced,
    }


def _find_openramble_cli() -> str | None:
    override = os.environ.get("OPENRAMBLE_CLI", "").strip()
    if override and os.path.isfile(override) and os.access(override, os.X_OK):
        return override
    for candidate in (
        "~/.local/bin/openramble",
        "/Applications/OpenRamble.app/Contents/MacOS/openramble-cli",
        "/Applications/Ramble.app/Contents/MacOS/openramble-cli",
    ):
        expanded = os.path.expanduser(candidate)
        if os.path.isfile(expanded) and os.access(expanded, os.X_OK):
            return expanded
    for name in ("openramble", "openramble-cli"):
        for directory in os.environ.get("PATH", "").split(os.pathsep):
            if not directory:
                continue
            path = os.path.join(directory, name)
            if os.path.isfile(path) and os.access(path, os.X_OK):
                return path
    return None


def tool_search(args: dict[str, Any]) -> dict[str, Any]:
    query = str(args.get("query") or "").strip()
    if not query:
        raise ValueError("query must be a non-empty string")
    raw_limit = args.get("limit", 20)
    limit = max(1, min(int(raw_limit), 100))

    dictations = tool_search_dictations({"query": query, "limit": limit})
    meetings = tool_search_meetings({"query": query, "limit": limit})

    combined: list[dict[str, Any]] = []
    for item in dictations.get("results", []):
        combined.append(
            {
                "kind": "dictation",
                "id": item.get("id"),
                "timestamp": item.get("timestamp"),
                "durationSeconds": item.get("durationSeconds"),
                "app": item.get("app"),
                "text": item.get("text"),
            }
        )
    for item in meetings.get("matches", []):
        combined.append(
            {
                "kind": "meeting",
                "id": item.get("recording_id"),
                "title": item.get("title"),
                "timestamp": item.get("created_at"),
                "speaker": item.get("speaker"),
                "startSeconds": item.get("start_seconds"),
                "endSeconds": item.get("end_seconds"),
                "text": item.get("passage"),
            }
        )
    combined.sort(key=lambda row: str(row.get("timestamp") or ""), reverse=True)
    sliced = combined[:limit]
    return {
        "query": query,
        "count": len(sliced),
        "dictationCount": dictations.get("count", 0),
        "meetingCount": meetings.get("count", 0),
        "results": sliced,
    }


def tool_listen(args: dict[str, Any]) -> dict[str, Any]:
    cli = _find_openramble_cli()
    if not cli:
        raise RuntimeError(
            "OpenRamble CLI not found. Install it from Settings → Advanced → Terminal command."
        )
    raw_timeout = args.get("timeout_seconds", 120)
    timeout_seconds = max(1, min(int(round(float(raw_timeout))), 600))
    cmd = [cli, "listen", "--json", "--timeout", str(timeout_seconds)]
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        timeout=timeout_seconds + 15,
        check=False,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        raise RuntimeError(detail or f"openramble listen exited with status {proc.returncode}")
    raw = proc.stdout.strip()
    if not raw:
        raise RuntimeError("openramble listen returned no transcript.")
    try:
        payload = json.loads(raw)
        if isinstance(payload, dict):
            return payload
    except json.JSONDecodeError:
        pass
    return {"text": raw}


def tool_personalize_verify(args: dict[str, Any]) -> dict[str, Any]:
    candidates = _normalize_replacement_list(args.get("replacements", []))
    if "baseline_replacements" in args and args["baseline_replacements"] is not None:
        baseline = _normalize_replacement_list(args.get("baseline_replacements"))
    else:
        baseline = load_installed_dictionary() if candidates else []

    if not candidates and not baseline:
        baseline = []
        candidates = load_installed_dictionary()

    # Load takes: explicit array if provided, otherwise local saved history (+ optional meetings).
    takes: list[str]
    source_kind: str
    if isinstance(args.get("takes"), list):
        takes = [str(t) for t in args["takes"] if str(t).strip()]
        source_kind = "explicit"
    else:
        takes = [e["text"] for e in load_history_entries() if e["text"].strip()]
        source_kind = "history"
        if bool(args.get("include_meetings", False)):
            for m in load_meetings():
                t_path = Path(m["directory"]) / "transcript.json"
                if not t_path.is_file():
                    continue
                try:
                    t_data = json.loads(t_path.read_text(encoding="utf-8"))
                    for utt in t_data.get("utterances", []):
                        txt = str(utt.get("text", "")).strip()
                        if txt:
                            takes.append(txt)
                except Exception:
                    continue
            source_kind = "history+meetings"

    # Expected terms: explicit list or unique `written` terms in candidate replacements.
    expected_terms: list[str] = []
    seen_terms: set[str] = set()
    raw_expected = args.get("expected_terms")
    if isinstance(raw_expected, list) and raw_expected:
        for item in raw_expected:
            term = str(item).strip()
            if term and term not in seen_terms:
                seen_terms.add(term)
                expected_terms.append(term)
    else:
        for rep in candidates:
            term = rep["written"]
            if term and term not in seen_terms:
                seen_terms.add(term)
                expected_terms.append(term)

    combined = baseline + candidates
    compiled_baseline = CompiledDictionary(baseline)
    compiled_combined = CompiledDictionary(combined)
    before_takes = [compiled_baseline.apply(take) for take in takes]
    after_takes = [compiled_combined.apply(take) for take in takes]
    changed_takes = sum(1 for b, a in zip(before_takes, after_takes) if b != a)

    per_term: list[dict[str, Any]] = []
    before_matched = 0
    after_matched = 0
    newly_fixed = 0

    for term in expected_terms:
        occ_before = count_term_occurrences(term, before_takes)
        occ_after = count_term_occurrences(term, after_takes)
        was_present = occ_before > 0
        is_present = occ_after > 0
        if was_present:
            before_matched += 1
        if is_present:
            after_matched += 1
        fixed = (not was_present and is_present) or (occ_after > occ_before)
        if not was_present and is_present:
            newly_fixed += 1
        per_term.append(
            {
                "term": term,
                "occurrencesBefore": occ_before,
                "occurrencesAfter": occ_after,
                "status": "fixed" if (not was_present and is_present) else ("already_correct" if is_present else "not_seen"),
                "improved": fixed,
            }
        )

    collision_corpus = [str(s) for s in (args.get("collision_corpus") or []) if str(s).strip()]
    unsafe_candidates, collisions = audit_candidate_safety(candidates, collision_corpus)

    total_terms = len(expected_terms)
    summary = f"{after_matched} of {total_terms} terms come out right, {before_matched} did before"

    return {
        "summary": summary,
        "source": source_kind,
        "takesReplayed": len(takes),
        "changedTakes": changed_takes,
        "totalTerms": total_terms,
        "beforeMatched": before_matched,
        "afterMatched": after_matched,
        "newlyFixed": newly_fixed,
        "perTerm": per_term,
        "unsafeCandidates": unsafe_candidates,
        "collisions": collisions,
        "safeToImport": len(unsafe_candidates) == 0 and len(collisions) == 0,
    }


TOOLS: list[dict[str, Any]] = [
    {
        "name": "last_dictation",
        "description": "Return the most recent local OpenRamble dictation from history.json (text, timestamp, duration, language, app).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "include_empty": {
                    "type": "boolean",
                    "description": "Include empty unrecognized takes if the newest entry has no words.",
                    "default": False,
                }
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "search_dictations",
        "description": "Search local OpenRamble dictation history (case-insensitive substring and token match).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "Search query (substring or space-separated tokens).",
                },
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 100,
                    "default": 10,
                },
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "list_meetings",
        "description": "List local OpenRamble meeting and screen recordings from Application Support.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 100,
                    "default": 20,
                },
                "completed_only": {
                    "type": "boolean",
                    "default": False,
                },
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "get_meeting",
        "description": "Read a local OpenRamble meeting recording transcript and summary by UUID, unique prefix, or 'latest'.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {
                    "type": "string",
                    "description": "Recording UUID, unique prefix, or 'latest'.",
                },
                "format": {
                    "type": "string",
                    "enum": ["markdown", "json", "txt"],
                    "default": "markdown",
                },
            },
            "required": ["id"],
            "additionalProperties": False,
        },
    },
    {
        "name": "search_meetings",
        "description": "Search across local OpenRamble meeting transcripts (case-insensitive word/phrase match across Latin, Cyrillic, and Greek) with optional speaker and ISO date range filters.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "Search word or phrase (case-insensitive across Latin, Cyrillic, and Greek).",
                },
                "speaker": {
                    "type": "string",
                    "description": "Optional speaker filter (substring or role such as 'You', 'Them', 'Others', or a speaker name).",
                },
                "date_from": {
                    "type": "string",
                    "description": "Optional inclusive start date in ISO format (YYYY-MM-DD).",
                },
                "date_to": {
                    "type": "string",
                    "description": "Optional inclusive end date in ISO format (YYYY-MM-DD).",
                },
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 100,
                    "default": 20,
                },
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "search",
        "description": "Search both local OpenRamble dictation history and meeting transcripts offline in one call.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "Search query (case-insensitive substring or tokens).",
                },
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 100,
                    "default": 20,
                },
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "listen",
        "description": "Trigger interactive local spoken capture via `openramble listen` (Darwin distributed notification, zero sockets) and return the spoken answer.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "timeout_seconds": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 600,
                    "default": 120,
                },
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "personalize_verify",
        "description": "Replay local saved dictation takes before and after candidate dictionary entries and count the terms that come out right (e.g. '18 of 18 terms come out right, 4 did before') and audit false-positive collisions.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "replacements": {
                    "type": "array",
                    "description": "Candidate OpenRamble dictionary entries ({spoken, written, inflects?, noAcousticBoost?, allowsPhoneticMatching?}).",
                    "items": {
                        "type": "object",
                        "properties": {
                            "spoken": {"type": "string"},
                            "written": {"type": "string"},
                            "inflects": {"type": "boolean"},
                            "noAcousticBoost": {"type": "boolean"},
                            "allowsPhoneticMatching": {"type": "boolean"},
                        },
                        "required": ["spoken", "written"],
                    },
                },
                "baseline_replacements": {
                    "type": "array",
                    "description": "Optional baseline dictionary before adding candidates (defaults to installed dictionary or empty).",
                    "items": {"type": "object"},
                },
                "takes": {
                    "type": "array",
                    "description": "Optional explicit take strings to replay (defaults to local history.json).",
                    "items": {"type": "string"},
                },
                "expected_terms": {
                    "type": "array",
                    "description": "Optional target project terms to score (defaults to unique written forms in replacements).",
                    "items": {"type": "string"},
                },
                "include_meetings": {
                    "type": "boolean",
                    "description": "Also replay local meeting transcript utterances when takes is omitted.",
                    "default": False,
                },
                "collision_corpus": {
                    "type": "array",
                    "description": "Optional ordinary sentences to verify candidate entries do not rewrite everyday speech.",
                    "items": {"type": "string"},
                },
            },
            "additionalProperties": False,
        },
    },
]

TOOL_HANDLERS = {
    "last_dictation": tool_last_dictation,
    "search_dictations": tool_search_dictations,
    "list_meetings": tool_list_meetings,
    "get_meeting": tool_get_meeting,
    "search_meetings": tool_search_meetings,
    "search": tool_search,
    "listen": tool_listen,
    "personalize_verify": tool_personalize_verify,
}


# ---------------------------------------------------------------------------
# Stdio JSON-RPC 2.0 server loop (newline-delimited + Content-Length framing)
# ---------------------------------------------------------------------------


def handle_message(message: dict[str, Any]) -> dict[str, Any] | None:
    req_id = message.get("id")
    method = message.get("method")
    params = message.get("params") if isinstance(message.get("params"), dict) else {}

    # JSON-RPC notification (no id): never emit a response.
    if req_id is None and isinstance(method, str) and method.startswith("notifications/"):
        return None
    if req_id is None and method == "initialized":
        return None

    def ok(result: Any) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "result": result}

    def err(code: int, msg: str) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": msg}}

    if method == "initialize":
        requested = params.get("protocolVersion")
        version = requested if requested in SUPPORTED_PROTOCOL_VERSIONS else DEFAULT_PROTOCOL_VERSION
        return ok(
            {
                "protocolVersion": version,
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            }
        )

    if method == "ping":
        return ok({})

    if method == "tools/list":
        return ok({"tools": TOOLS})

    if method == "tools/call":
        tool_name = params.get("name")
        arguments = params.get("arguments")
        if arguments is None:
            arguments = {}
        if not isinstance(tool_name, str) or tool_name not in TOOL_HANDLERS:
            return err(-32602, f"Unknown tool: {tool_name}")
        if not isinstance(arguments, dict):
            return err(-32602, "Tool arguments must be a JSON object")
        try:
            payload = TOOL_HANDLERS[tool_name](arguments)
            return ok(
                {
                    "content": [{"type": "text", "text": json.dumps(payload, indent=2, ensure_ascii=False)}],
                    "structuredContent": payload,
                    "isError": False,
                }
            )
        except Exception as exc:
            return ok(
                {
                    "content": [{"type": "text", "text": str(exc)}],
                    "isError": True,
                }
            )

    if req_id is None:
        return None
    return err(-32601, f"Method not found: {method}")


def read_stdio_message(stream: Any) -> tuple[dict[str, Any] | None, str]:
    """Read one JSON-RPC message (either newline-delimited or Content-Length framed)."""
    while True:
        line = stream.readline()
        if not line:
            return None, "jsonl"
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.lower().startswith(b"content-length:"):
            try:
                length = int(stripped.split(b":", 1)[1].strip())
            except ValueError as exc:
                raise json.JSONDecodeError("Invalid Content-Length header", stripped.decode("utf-8", "replace"), 0) from exc
            while True:
                header_line = stream.readline()
                if not header_line or header_line in (b"\r\n", b"\n"):
                    break
            body = stream.read(length)
            return json.loads(body.decode("utf-8")), "lsp"
        return json.loads(stripped.decode("utf-8")), "jsonl"


def write_stdio_message(stream: Any, payload: dict[str, Any], framing: str) -> None:
    encoded = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if framing == "lsp":
        header = f"Content-Length: {len(encoded)}\r\n\r\n".encode("ascii")
        stream.write(header + encoded)
    else:
        stream.write(encoded + b"\n")
    stream.flush()


def serve_stdio(stdin: Any = None, stdout: Any = None) -> int:
    in_stream = stdin if stdin is not None else sys.stdin.buffer
    out_stream = stdout if stdout is not None else sys.stdout.buffer
    while True:
        try:
            message, framing = read_stdio_message(in_stream)
        except json.JSONDecodeError as exc:
            write_stdio_message(
                out_stream,
                {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"Parse error: {exc.msg}"}},
                "jsonl",
            )
            continue
        if message is None:
            return 0
        if not isinstance(message, dict):
            write_stdio_message(
                out_stream,
                {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid Request"}},
                framing,
            )
            continue
        response = handle_message(message)
        if response is not None:
            write_stdio_message(out_stream, response, framing)


if __name__ == "__main__":
    raise SystemExit(serve_stdio())
