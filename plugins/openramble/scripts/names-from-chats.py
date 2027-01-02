#!/usr/bin/env python3
"""List frequent names from local AI chats (stdlib only, Python 3.9+, zero network)."""

from __future__ import annotations

import argparse, datetime as dt, hashlib, json, multiprocessing, os, re, sys, unicodedata
from collections import Counter
from contextlib import suppress
from pathlib import Path
from typing import Any, Iterator, Mapping

APPS = ("claude", "codex", "antigravity")
MAX_SAID_CHARS, MAX_LINE_BYTES, MAX_WORKERS = 6000, 2_000_000, 4
BATCH_MAX_FILES, BATCH_MAX_BYTES = 24, 16_000_000
MULTIPROC_MIN_FILES, MULTIPROC_MIN_BYTES = 4, 512_000
STATE_VERSION, MAX_DICTIONARY = 4, 250
MAX_LOWER_SINGLE, MAX_LOWER_MULTI = 200_000, 100_000

_MACHINE_BLOCK_RE = re.compile(
    r"<(?P<tag>system-reminder|command-name|command-message|command-args|local-command-stdout|"
    r"local-command-stderr|local-command-caveat|task-notification|ide_opened_file|ide_selection|"
    r"user-prompt-submit-hook|environment_context|INSTRUCTIONS|user_instructions|collaboration_mode|"
    r"app-context|turn_aborted|skill|ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|EPHEMERAL_MESSAGE|"
    r"CONTEXT_SUMMARY)>.*?</(?P=tag)\s*>", re.DOTALL | re.IGNORECASE)
_PERMISSIONS_RE = re.compile(r"<permissions\b[^>]*>.*?</permissions[^>]*>", re.DOTALL | re.IGNORECASE)
_USER_REQUEST_RE = re.compile(r"<USER_REQUEST>(.*?)</USER_REQUEST>", re.DOTALL)
_AGENTS_HEADER_RE = re.compile(r"^\s*#\s*AGENTS\.md\s+instructions\b", re.IGNORECASE)
_ANY_WRAPPER_RE = re.compile(r"</?(?:USER_REQUEST|ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|system-reminder|environment_context|INSTRUCTIONS|user_instructions|context)[^>]*>", re.IGNORECASE)
_FENCED_RE, _FENCED_OPEN_RE = re.compile(r"(?ms)^[ \t]*(?:```|~~~).*?^[ \t]*(?:```|~~~)[ \t]*$"), re.compile(r"(?ms)^[ \t]*(?:```|~~~).*$")
_PEM_RE, _MD_LINK_RE, _INLINE_CODE_RE = re.compile(r"-----BEGIN [A-Z0-9 ]+-----.*?-----END [A-Z0-9 ]+-----", re.DOTALL), re.compile(r"\[([^\]]+)\]\((?:https?|file|mailto|ftp|wss?)://[^)]+\)"), re.compile(r"`[^`\n]+`")
_NEEDS_MASK_RE = re.compile(r"[/\\@:=(\-_0-9]|\.[A-Za-z0-9]|password|passwd|secret|token|пароль|токен|секрет", re.I)
_FAST_MASK_RE = re.compile(
    r"(?:\b(?:sk-[A-Za-z0-9_-]{12,}|AIza[0-9A-Za-z_-]{25,}|xox[baprs]-[A-Za-z0-9-]{10,}|"
    r"glpat-[A-Za-z0-9_-]{15,}|pypi-[A-Za-z0-9_-]{16,}|(?:AKIA|ASIA)[0-9A-Z]{16}|"
    r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]+)?)\b|"
    r"\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{10,}|"
    r"\b(?:password|passwd|pwd|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key|"
    r"auth[_-]?token|client[_-]?secret|passphrase|пароль|токен|секрет|ключ)\s*(?:[:=]|is\b|—|-)\s*[\"']?[^\s\"'`,;]{4,}[\"']?|"
    r"(?:https?|ftp|file|wss?)://\S+|mailto:\S+|\bwww\.\S+|\b[\w.+-]+@[\w-]+(?:\.[\w-]+)+\b|"
    r"\b[\w.-]+\.(?:py|tsx?|jsx?|swift|rs|go|java|kt|cpp|hpp|c|h|cs|rb|php|sh|zsh|bash|jsonl?|ya?ml|toml|xml|"
    r"html|s?css|md|txt|csv|sql|log|env|lock|plist|wav|mp[34]|png|jpe?g|svg|pdf|zip|tar|gz|dmg|pkg|exe|dll|so|"
    r"dylib|whl|cfg|ini|conf|xcodeproj|pbxproj)\b|"
    r"\b[A-Za-z_]\w*(?:::[A-Za-z_]\w+|->[A-Za-z_]\w+|\.[A-Za-z_]\w+)+\b|\b[A-Za-z_]\w*\(|"
    r"(?:(?<=\s)|^)--?[A-Za-z0-9][\w-]*)", re.I)
_LINE_SKIP_RE = re.compile(r"^(?:\s*#{1,6}\s+|\s*\|?[\s:|-]+\|?\s*$|\+\+\+\s|---\s|@@\s|\s*[$%]\s+\S|(?: {4}|\t)\S|\s*Traceback \(|\s*File \".*\", line \d+|\s*at [A-Za-z0-9_.]+\()")
_LINE_PREFIX_RE = re.compile(r"^\s*(?:>+\s*|[-*•–—]\s+|\d+[.)]\s+|\[[ xX]\]\s+)+")
_TOKEN_RE = re.compile(r"[\w/\\]+(?:['’\-][\w/\\]+)*|\n|\S")
_SENT_SEPS = frozenset(".!?…\n:;()[]\"«»—–|")
_APOS_TRANS = str.maketrans({"’": "'", "‘": "'", "ʼ": "'", "‛": "'", "′": "'"})
_CONTRACTION_RE = re.compile(r"^(?:[A-Za-z]+(?:'ll|'ve|'re|'d|'m|n't)|(?:it|that|there|here|what|who|where|when|how|he|she|let|one|everyone|someone|anyone|nothing|everything)'s)$", re.I)
_TWO_DIGITS_RE = re.compile(r"\d{2,}")

_mtime_day = lambda mt: dt.datetime.fromtimestamp(mt, tz=dt.timezone.utc).strftime("%Y-%m-%d")
_file_key = lambda app, p: hashlib.sha256(f"{app}:{p}".encode("utf-8")).hexdigest()[:24]
_low_key = lambda s: hashlib.blake2b(s.encode("utf-8"), digest_size=8).hexdigest()
_empty_app = lambda: {"chats": 0, "files": {}, "names": {}, "lower": {}}

def _norm_key(text: str) -> str:
    s = " ".join(text.strip().split())
    return s.lower() if s.isascii() else unicodedata.normalize("NFKC", s).lower()

def _parse_day(raw: Any) -> str | None:
    if isinstance(raw, str) and len(raw) >= 10:
        p = raw.strip()[:10]
        if p[4:5] == "-" and p[7:8] == "-" and p[:4].isdigit() and p[5:7].isdigit() and p[8:10].isdigit(): return p
    return None

def names_state_dir(platform: str | None = None, env: Mapping[str, str] | None = None, home: Path | None = None) -> Path:
    env_map, plat = (os.environ if env is None else env), (sys.platform if platform is None else platform)
    if home is None and env_map.get("OPENRAMBLE_SUPPORT_ROOT", "").strip():
        return Path(env_map["OPENRAMBLE_SUPPORT_ROOT"].strip()).expanduser() / "OpenRamble" / "Names"
    h = Path.home() if home is None else home
    if plat == "darwin": return h / "Library" / "Application Support" / "OpenRamble" / "Names"
    if plat.startswith("win") or plat == "cygwin":
        return (Path(env_map["LOCALAPPDATA"].strip()).expanduser() if (home is None and env_map.get("LOCALAPPDATA", "").strip()) else (h / "AppData" / "Local")) / "OpenRamble" / "Names"
    base = Path(env_map["XDG_DATA_HOME"].strip()).expanduser() if (home is None and env_map.get("XDG_DATA_HOME", "").strip()) else (h / ".local" / "share")
    return (base / "openramble" / "Names") if ((base / "openramble").is_dir() or not (base / "OpenRamble").is_dir()) else (base / "OpenRamble" / "Names")

def write_owner_only(path: Path, payload: bytes, *, private_parent: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if private_parent and os.name == "posix":
        with suppress(OSError): os.chmod(path.parent, 0o700)
    tmp, fd = path.with_name(f".{path.name}.tmp-{os.getpid()}"), None
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        if os.name == "posix":
            with suppress(OSError): os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as fh: fh.write(payload)
    except BaseException:
        with suppress(OSError): tmp.unlink()
        raise
    os.replace(str(tmp), str(path))

def load_state(path: Path) -> dict[str, Any]:
    with suppress(OSError, ValueError):
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and data.get("version") == STATE_VERSION and isinstance(data.get("apps"), dict): return data
    return {"version": STATE_VERSION, "apps": {}, "lastPrinted": [], "lastDictCount": 0}

def load_dictionary(path_str: str | None) -> tuple[frozenset[str], int]:
    if not path_str: return frozenset(), 0
    data = json.loads(Path(path_str).expanduser().read_text(encoding="utf-8"))
    items = (data.get("replacements") if isinstance(data.get("replacements"), list) else data.get("items", [])) if isinstance(data, dict) else data
    if not isinstance(items, list): raise ValueError("dictionary replacements must be a list")
    keys, names = set(), set()
    for it in items:
        if not isinstance(it, dict): continue
        wr, sp = str(it.get("written") or "").strip(), str(it.get("spoken") or "").strip()
        if wr or sp:
            # Ramble listens for names, not rules: ten ways to mishear one name count once.
            names.add(_norm_key(wr or sp))
            if wr: keys.add(_norm_key(wr))
            if sp: keys.add(_norm_key(sp))
    return frozenset(keys), len(names)

def _scan_dir_jsonl(root: Path, cutoff_ts: float | None, cutoff_date: dt.date | None = None) -> list[tuple[Path, os.stat_result]]:
    files: list[tuple[Path, os.stat_result]] = []
    if not root.is_dir(): return files
    stack: list[tuple[Path, tuple[int, ...]]] = [(root, ())]
    while stack:
        cur, dp = stack.pop()
        with suppress(OSError):
            with os.scandir(cur) as it:
                for entry in it:
                    with suppress(OSError):
                        if entry.is_dir(follow_symlinks=False):
                            np = dp + ((int(entry.name),) if (cutoff_date and entry.name.isdigit() and len(dp) < 3) else ())
                            if not (cutoff_date and np and np < (cutoff_date.year, cutoff_date.month, cutoff_date.day)[: len(np)]):
                                stack.append((Path(entry.path), np))
                        elif entry.is_file(follow_symlinks=False) and entry.name.endswith(".jsonl"):
                            st = entry.stat(follow_symlinks=False)
                            if cutoff_ts is None or st.st_mtime >= cutoff_ts: files.append((Path(entry.path), st))
    return files

def started_by_another_ai(app: str, path: Path) -> bool:
    if app == "claude": return "subagents" in path.parts
    try:
        with open(path, "rb") as fh:
            if app == "antigravity": return b'"USER_INPUT"' not in fh.read(65536)
            first = json.loads(fh.readline(MAX_LINE_BYTES))
    except (OSError, ValueError, UnicodeDecodeError):
        return False
    pl = first.get("payload") if isinstance(first, dict) else None
    src = pl.get("source") if isinstance(pl, dict) else None
    return src == "exec" or (isinstance(src, dict) and "subagent" in src)

def discover_app_files(app: str, home: Path, cutoff_ts: float | None) -> list[tuple[Path, os.stat_result]]:
    files: list[tuple[Path, os.stat_result]] = []
    if app == "claude": files = _scan_dir_jsonl(home / ".claude" / "projects", cutoff_ts)
    elif app == "codex":
        cdate = (dt.datetime.fromtimestamp(cutoff_ts, tz=dt.timezone.utc) - dt.timedelta(days=14)).date() if cutoff_ts is not None else None
        files = _scan_dir_jsonl(home / ".codex" / "sessions", cutoff_ts, cutoff_date=cdate) + _scan_dir_jsonl(home / ".codex" / "archived_sessions", cutoff_ts)
    elif app == "antigravity":
        for folder in ("antigravity", "antigravity-cli"):
            brain = home / ".gemini" / folder / "brain"
            if not brain.is_dir(): continue
            with suppress(OSError):
                for conv in os.scandir(brain):
                    if not conv.is_dir(follow_symlinks=False): continue
                    tr = Path(conv.path) / ".system_generated" / "logs" / "transcript.jsonl"
                    with suppress(OSError):
                        st = tr.stat()
                        if tr.is_file() and (cutoff_ts is None or st.st_mtime >= cutoff_ts): files.append((tr, st))
    return [it for it in files if not started_by_another_ai(app, it[0])]

def _iter_bounded_lines(fh: Any, max_bytes: int = MAX_LINE_BYTES) -> Iterator[bytes]:
    while True:
        line = fh.readline(max_bytes + 1)
        if not line: break
        if len(line) > max_bytes and not line.endswith(b"\n"):
            while True:
                chunk = fh.readline(65536)
                if not chunk or chunk.endswith(b"\n"): break
            continue
        if len(line) >= 20: yield line

def _clean_wrappers(text: str, *, agy_user: bool = False) -> str:
    if not text: return ""
    if agy_user:
        m = _USER_REQUEST_RE.search(text)
        if m: text = m.group(1)
    if "<" in text: text = _ANY_WRAPPER_RE.sub(" ", _MACHINE_BLOCK_RE.sub(" ", _PERMISSIONS_RE.sub(" ", text)))
    return "" if ("AGENTS.md" in text and text.splitlines() and _AGENTS_HEADER_RE.match(text.splitlines()[0])) else text.strip()

def _content_text(c: Any, *, typed_only: bool = False) -> str:
    if isinstance(c, str): return c
    return "\n".join(p["text"] for p in c if isinstance(p, dict) and isinstance(p.get("text"), str) and (not typed_only or p.get("type") == "text")) if isinstance(c, list) else ""

def iter_user_messages(app: str, fh: Any) -> Iterator[tuple[str, str | None]]:
    for raw in _iter_bounded_lines(fh):
        if app == "claude":
            if b'"user"' not in raw or (b'"tool_result"' in raw and b'"text"' not in raw): continue
            if b'"isMeta"' in raw and (b'"isMeta":true' in raw or b'"isMeta": true' in raw): continue
            if b'"isSidechain"' in raw and (b'"isSidechain":true' in raw or b'"isSidechain": true' in raw): continue
        elif app == "codex":
            if b'"user"' not in raw or b'"message"' not in raw or b'"response_item"' not in raw: continue
        elif b'"USER_INPUT"' not in raw: continue
        try: obj = json.loads(raw)
        except (ValueError, UnicodeDecodeError): continue
        if not isinstance(obj, dict): continue
        if app == "claude":
            msg = obj.get("message")
            if obj.get("type") != "user" or obj.get("isMeta") is True or obj.get("isSidechain") is True or not isinstance(msg, dict): continue
            txt, day = _clean_wrappers(_content_text(msg.get("content"), typed_only=True)), _parse_day(obj.get("timestamp"))
        elif app == "codex":
            pl = obj.get("payload")
            if obj.get("type") != "response_item" or not isinstance(pl, dict) or pl.get("type") != "message" or pl.get("role") != "user": continue
            txt, day = _clean_wrappers(_content_text(pl.get("content"))), _parse_day(obj.get("timestamp")) or _parse_day(pl.get("timestamp"))
        else:
            if obj.get("type") != "USER_INPUT" or not isinstance(obj.get("content"), str): continue
            txt, day = _clean_wrappers(obj["content"], agy_user=True), _parse_day(obj.get("created_at"))
        if txt and len(txt) <= MAX_SAID_CHARS: yield txt, day

def _token_script(tok: str) -> str:
    if tok.isascii(): return "latin" if any(c.isalpha() for c in tok) else ""
    found = ""
    for ch in tok:
        if not ch.isalpha(): continue
        o = ord(ch)
        sc = "latin" if ((0x0041 <= o <= 0x024F) or (0x1E00 <= o <= 0x1EFF)) else ("cyrillic" if 0x0400 <= o <= 0x052F else ("greek" if ((0x0370 <= o <= 0x03FF) or (0x1F00 <= o <= 0x1FFF)) else "other"))
        if not found: found = sc
        elif found != sc: return ""
    return found

def _looks_like_secret(tok: str) -> bool:
    if len(tok) < 8 or tok.isalpha(): return False
    if len(tok) >= 10:
        prev, trans, flags = "", 0, set()
        for ch in tok:
            cls = "d" if ch.isdigit() else ("u" if ch.isupper() else ("l" if ch.islower() else "o"))
            flags.add(cls); trans += int(bool(prev and cls != prev)); prev = cls
        if {"d", "u", "l"}.issubset(flags) and trans >= 4: return True
    return all(c in "0123456789abcdefABCDEF" for c in tok) and any(c.isdigit() for c in tok) and any(c.isalpha() for c in tok)

def strip_non_prose(text: str) -> str:
    text = text.translate(_APOS_TRANS)
    if "```" in text or "~~~" in text: text = _FENCED_OPEN_RE.sub("\n", _FENCED_RE.sub("\n", text))
    if "-----BEGIN" in text: text = _PEM_RE.sub("\n", text)
    if "](" in text: text = _MD_LINK_RE.sub(r"\1", text)
    if "`" in text: text = _INLINE_CODE_RE.sub(" . ", text)
    if "\n" in text or (text and text[0] in "#|>*-•–— \t$%0123456789[") or "*" in text or "__" in text:
        text = "\n".join("" if not ln.strip() else _LINE_PREFIX_RE.sub("", ln).replace("**", "").replace("*", "").replace("__", "") for ln in text.splitlines() if not ln.strip() or not _LINE_SKIP_RE.match(ln))
    return _FAST_MASK_RE.sub(" . ", text) if _NEEDS_MASK_RE.search(text) is not None else text

def extract_names(text: str, lowers: dict[str, int], lowers_m: dict[str, int]) -> list[str]:
    cleaned = strip_non_prose(text)
    if not cleaned: return []
    caps, low_run, span = [], [], []
    span_sc, span_prev_in, span_at_start, at_start = "", False, True, True
    def _flush() -> None:
        # Every sentence starts with a capital letter, so that alone does not make a word a name.
        if 1 <= len(span) <= 3 and not (span_at_start and span[0][1:].islower()): caps.append(" ".join(span))
        span.clear()
    def _add_low(lw: str) -> None:
        lowers[lw] = lowers.get(lw, 0) + 1; low_run.append(lw)
        if len(low_run) >= 2:
            k2 = low_run[-2] + " " + lw; lowers_m[k2] = lowers_m.get(k2, 0) + 1
            if len(low_run) >= 3:
                k3 = low_run[-3] + " " + k2; lowers_m[k3] = lowers_m.get(k3, 0) + 1
    for raw in _TOKEN_RE.findall(cleaned):
        if raw.islower() and raw.isalpha() and raw.isascii():
            if span: _flush()
            if len(raw) >= 2: _add_low(raw)
            else: low_run.clear()
            at_start = False; continue
        if raw == "\n" or (len(raw) == 1 and not raw.isalnum()) or "_" in raw or "/" in raw or "\\" in raw or ("'" in raw and _CONTRACTION_RE.match(raw)):
            if span: _flush()
            low_run.clear(); at_start = raw in _SENT_SEPS; continue
        tok = (raw[:-2] if raw.endswith(("'s", "'S")) else raw).strip("'-")
        if len(tok) < 2 or (not tok.isalpha() and (_TWO_DIGITS_RE.search(tok) or _looks_like_secret(tok))):
            if span: _flush()
            low_run.clear(); at_start = False; continue
        if tok.islower():
            if span: _flush()
            _add_low(_norm_key(tok)); at_start = False
        elif any(c.isupper() for c in tok):
            low_run.clear(); sc = _token_script(tok)
            if not sc:
                if span: _flush()
                at_start = False; continue
            nin = any(c.isupper() for c in tok[1:])
            if span and (sc != span_sc or tok.lower() == span[-1].lower() or (span_prev_in and nin) or (span_at_start and len(span) == 1 and not span_prev_in and nin)):
                _flush()
            if not span: span_sc, span_at_start = sc, at_start
            span.append(tok); span_prev_in, at_start = nin, False
        else:
            if span: _flush()
            low_run.clear(); at_start = False
    if span: _flush()
    return caps

def _prune_counts(counts: dict[str, int], limit: int) -> None:
    if len(counts) <= limit: return
    for k in [k for k, v in counts.items() if v < 2]: del counts[k]
    if len(counts) > limit * 4 // 5:
        keep = sorted(counts.items(), key=lambda kv: kv[1], reverse=True)[: limit // 2]
        counts.clear(); counts.update(keep)

def _process_batch(payload: tuple[list[Any], bool]) -> dict[str, Any]:
    items, nice = payload
    if nice and hasattr(os, "nice"):
        with suppress(OSError): os.nice(10)
    out: dict[str, Any] = {}
    for app, path_str, st_size, st_mtime_ns, st_mtime, start_off in items:
        st_app = out.setdefault(app, {"new_chats": 0, "names": {}, "lower": {}, "lower_m": {}, "files": {}})
        names_map, lowers, lowers_m, f_day, end_off = st_app["names"], st_app["lower"], st_app["lower_m"], _mtime_day(st_mtime), start_off
        try:
            with open(path_str, "rb") as fh:
                if start_off > 0: fh.seek(start_off)
                for text, day in iter_user_messages(app, fh):
                    d = day or f_day
                    for phrase in extract_names(text, lowers, lowers_m):
                        k = _norm_key(phrase); rec = names_map.get(k)
                        if rec is None: names_map[k] = [1, {d}, Counter({phrase: 1})]
                        else: rec[0] += 1; rec[1].add(d); rec[2][phrase] += 1
                    if len(lowers) > MAX_LOWER_SINGLE: _prune_counts(lowers, MAX_LOWER_SINGLE)
                    if len(lowers_m) > MAX_LOWER_MULTI: _prune_counts(lowers_m, MAX_LOWER_MULTI)
                end_off = fh.tell()
        except OSError: continue
        if start_off == 0: st_app["new_chats"] += 1
        st_app["files"][_file_key(app, path_str)] = {"s": st_size, "m": st_mtime_ns, "o": end_off}
    for st_app in out.values():
        st_app["names"] = {k: [r[0], sorted(r[1]), dict(r[2])] for k, r in st_app["names"].items()}
        hashed: dict[str, int] = {}
        for src in (st_app.pop("lower"), st_app.pop("lower_m")):
            for w, cnt in src.items(): hk = _low_key(w); hashed[hk] = hashed.get(hk, 0) + cnt
        st_app["lower"] = hashed
    return out

def _merge_batch(app_st: dict[str, Any], batch: dict[str, Any]) -> None:
    app_st["chats"] += int(batch["new_chats"]); app_st["files"].update(batch["files"])
    st_n = app_st["names"]
    for k, rec in batch["names"].items():
        if k not in st_n: st_n[k] = rec
        else:
            dst = st_n[k]; dst[0] += rec[0]; dst[1] = sorted(set(dst[1]) | set(rec[1]))
            for sp, cnt in rec[2].items(): dst[2][sp] = dst[2].get(sp, 0) + cnt
    dst_l = app_st.setdefault("lower", {})
    for hk, cnt in batch["lower"].items(): dst_l[hk] = dst_l.get(hk, 0) + cnt
    if len(dst_l) > MAX_LOWER_SINGLE + MAX_LOWER_MULTI: _prune_counts(dst_l, MAX_LOWER_SINGLE + MAX_LOWER_MULTI)

def _make_batches(work_items: list[Any]) -> list[list[Any]]:
    batches, cur, cur_bytes = [], [], 0
    for it in sorted(work_items, key=lambda x: x[2] - x[5], reverse=True):
        rem = max(1, it[2] - it[5])
        if cur and (len(cur) >= BATCH_MAX_FILES or cur_bytes + rem > BATCH_MAX_BYTES):
            batches.append(cur); cur, cur_bytes = [], 0
        cur.append(it); cur_bytes += rem
    if cur: batches.append(cur)
    return batches

def _pick_spelling(spellings: Mapping[str, int]) -> str:
    return max(spellings.items(), key=lambda kv: (kv[1], int(any(c.isupper() for c in kv[0][1:]) and any(c.islower() for c in kv[0])), int(any(c.isupper() for c in kv[0]) and any(c.islower() for c in kv[0])), kv[0]))[0]

def _run_import_file(args: argparse.Namespace, full_state: dict[str, Any]) -> int:
    allowed = set(full_state.get("lastPrinted") or ())
    try: raw_text = sys.stdin.read() if args.take == "-" else Path(args.take).expanduser().read_text(encoding="utf-8")
    except OSError as exc: print(f"error reading --take: {exc}", file=sys.stderr); return 1
    taken = list(dict.fromkeys(ln.strip() for ln in raw_text.splitlines() if ln.strip()))
    unknown = [n for n in taken if n not in allowed]
    if unknown: print(f"refused: not in last printed list: {', '.join(unknown[:5])}", file=sys.stderr); return 1
    try: existing_keys, existing_count = load_dictionary(args.dictionary) if args.dictionary else (frozenset(), int(full_state.get("lastDictCount", 0)))
    except (OSError, ValueError) as exc: print(f"error reading --dictionary: {exc}", file=sys.stderr); return 1
    new_names = [n for n in taken if _norm_key(n) not in existing_keys]
    if new_names and existing_count + len(new_names) > MAX_DICTIONARY:
        print(f"refused: {len(new_names)} new names do not fit (the dictionary has {existing_count} different names, the limit is {MAX_DICTIONARY})", file=sys.stderr); return 1
    payload = {"openRambleDictionary": 1, "replacements": [{"spoken": n, "written": n, "allowsPhoneticMatching": False} for n in new_names], "snippets": []}
    write_owner_only(Path(args.import_file).expanduser(), (json.dumps(payload, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    print(f"wrote {len(new_names)} names", file=sys.stderr); return 0

def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="List frequent names from local AI chats.")
    p.add_argument("--days", type=int, default=90); p.add_argument("--all", action="store_true")
    p.add_argument("--app", action="append", choices=APPS); p.add_argument("--new", action="store_true")
    p.add_argument("--history", type=str, default=None); p.add_argument("--home", type=str, default=None)
    p.add_argument("--out", type=str, default=None); p.add_argument("--dictionary", type=str, default=None)
    p.add_argument("--top", type=int, default=300)
    p.add_argument("--import-file", type=str, default=None); p.add_argument("--take", type=str, default=None)
    return p.parse_args(argv)

def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    home_ov = Path(args.home).expanduser() if args.home else None
    home, state_dir = (home_ov if home_ov is not None else Path.home()), names_state_dir(home=home_ov)
    full_state = load_state(state_dir / "state.json")
    if args.import_file is not None or args.take is not None:
        if not args.import_file or not args.take:
            print("error: --import-file and --take must be used together", file=sys.stderr); return 2
        return _run_import_file(args, full_state)
    try: existing_keys, existing_count = load_dictionary(args.dictionary)
    except (OSError, ValueError) as exc: print(f"error reading --dictionary: {exc}", file=sys.stderr); return 1

    selected_apps = tuple(dict.fromkeys(args.app)) if args.app else APPS
    cutoff_ts = None if args.all else dt.datetime.now(dt.timezone.utc).timestamp() - max(0, args.days) * 86400.0
    work_items, app_states, read_counts = [], {}, {}
    for app in selected_apps:
        files, prior = discover_app_files(app, home, cutoff_ts), (full_state["apps"].get(app) if args.new else None)
        app_st = prior if (isinstance(prior, dict) and isinstance(prior.get("files"), dict)) else _empty_app()
        app_states[app], sched = app_st, 0
        for path, st in files:
            prev = app_st["files"].get(_file_key(app, str(path))) if args.new else None
            if prev and prev.get("s") == st.st_size and prev.get("m") == st.st_mtime_ns: continue
            off = int(prev.get("o", 0)) if prev else 0
            work_items.append((app, str(path), st.st_size, st.st_mtime_ns, st.st_mtime, off if 0 < off < st.st_size else 0)); sched += 1
        read_counts[app] = sched

    if work_items:
        batches, total_bytes = _make_batches(work_items), sum(max(0, it[2] - it[5]) for it in work_items)
        n_workers = min(MAX_WORKERS, os.cpu_count() or 1, len(batches))
        if n_workers >= 2 and len(work_items) >= MULTIPROC_MIN_FILES and total_bytes >= MULTIPROC_MIN_BYTES:
            with multiprocessing.Pool(processes=n_workers) as pool:
                for res in pool.imap_unordered(_process_batch, [(b, True) for b in batches]):
                    for app, bd in res.items(): _merge_batch(app_states[app], bd)
        else:
            for b in batches:
                for app, bd in _process_batch((b, False)).items(): _merge_batch(app_states[app], bd)

    merged, lowers = {}, Counter()
    for app in selected_apps:
        st = app_states[app]
        print(f"{app}: {st['chats']} chats ({read_counts[app]} read)", file=sys.stderr)
        for k, rec in st["names"].items():
            m = merged.get(k)
            if m is None: merged[k] = [rec[0], set(rec[1]), {app}, Counter(rec[2])]
            else: m[0] += rec[0]; m[1].update(rec[1]); m[2].add(app); m[3].update(rec[2])
        lowers.update(st.get("lower", {}))

    # Days first: a real name comes back day after day, while a prompt a script sends 400 times stands on one or two.
    rows = [(bp, max(1, len(ds)), len(ap), _pick_spelling(sp))
            for k, (bp, ds, ap, sp) in merged.items() if bp > 0 and k not in existing_keys and lowers.get(_low_key(k), 0) <= bp]
    rows.sort(key=lambda r: (-r[1], -r[0], -r[2], r[3].lower(), r[3]))
    top_rows = rows[: max(0, args.top)]

    for app in selected_apps: full_state["apps"][app] = app_states[app]
    full_state["lastPrinted"], full_state["lastDictCount"] = [r[3] for r in top_rows], existing_count
    with suppress(OSError):
        write_owner_only(state_dir / "state.json", json.dumps(full_state, ensure_ascii=False, separators=(",", ":")).encode("utf-8"), private_parent=True)

    out_text = "".join(f"{name}\t{bp}\t{days}\t{n_apps}\n" for bp, days, n_apps, name in top_rows)
    if args.out and args.out != "-": write_owner_only(Path(args.out).expanduser(), out_text.encode("utf-8"))
    else: sys.stdout.write(out_text)
    print(f"printed: {len(top_rows)} names", file=sys.stderr)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
