#!/usr/bin/env python3
"""Carries the desktop app's words to translators and back.

The Windows and Linux app keeps one table per language in
apps/desktop/src-tauri/l10n: `en.json` has every string, `ru.json` is written
by hand beside it, and `notes.json` says what each string is. Nobody types
the other tables: a translator gets one file with everything in it and sends
back one line per string, and this script builds the table from that, so a
missing value or a changed product name is caught here and not by a person
reading the app.

    ./scripts/desktop-l10n.py export [file]
        Write the translators' file: one line per string,
        id<TAB>English<TAB>Russian<TAB>note. Plain text, nothing escaped.
        The default is ~/.openramble/l10n/src/desktop.tsv.

    ./scripts/desktop-l10n.py import <language> <file>
        Build l10n/<language>.json from a translator's file: one line per
        string, the id, then a vertical bar or a tab, then the translation.

    ./scripts/desktop-l10n.py check <language> <file>
        Say what `import` would refuse, and write nothing.

What a translation must keep, and what `import` refuses without:

  {name}   a place the app fills in. Every one in the English appears in
           the translation, spelled the same; their order is free.
  KEEP     a string whose note is KEEP is the same in every language (a
           product name, a phrase a person says aloud). It is never taken
           from a translator: English stands in for it.
  #form    a string that depends on a number has one id per form, named as
           Unicode's plural rules name it: `files#one`, `files#other`, and
           for Russian also `files#few` and `files#many`. A language sends
           the forms its own rules have; `#other` is always one of them.

Quotation marks, backslashes and every other character are written as they
are in the translators' file; this script does the JSON escaping.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TABLES = ROOT / "apps/desktop/src-tauri/l10n"
HANDOFF = pathlib.Path.home() / ".openramble/l10n/src/desktop.tsv"

PLACE = re.compile(r"\{([A-Za-z]+)\}")
ENTRY = re.compile(r'^  "([^"]+)": ')
LINE = re.compile(r"^([A-Za-z0-9.#]+)[|\t](.*)$")
# The forms Unicode's plural rules can name.
FORMS = {"zero", "one", "two", "few", "many", "other"}


def table(name: str) -> dict[str, str]:
    return json.loads((TABLES / f"{name}.json").read_text(encoding="utf-8"))


def places(text: str) -> list[str]:
    return sorted(PLACE.findall(text))


def export(destination: pathlib.Path) -> None:
    english, russian, notes = table("en"), table("ru"), table("notes")
    lines = []
    for key, text in english.items():
        row = [key, text, russian.get(key, ""), notes.get(key, "")]
        for cell in row:
            if "\t" in cell or "\n" in cell:
                sys.exit(f"{key}: a tab or a line break cannot go into the translators' file.")
        lines.append("\t".join(row))
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{len(lines)} strings -> {destination}")


def read_translation(source: pathlib.Path) -> dict[str, str]:
    sent: dict[str, str] = {}
    for number, line in enumerate(source.read_text(encoding="utf-8-sig").splitlines(), start=1):
        if not line.strip():
            continue
        match = LINE.match(line)
        if not match:
            sys.exit(f"{source.name}:{number}: expected an id, a vertical bar or a tab, and the translation.")
        key, text = match.group(1), match.group(2).strip()
        if key in sent:
            sys.exit(f"{source.name}:{number}: {key} is given twice.")
        sent[key] = text
    return sent


def build(language: str, source: pathlib.Path, write: bool = True) -> None:
    english, notes = table("en"), table("notes")
    if language in ("en", "ru", "notes") or not (TABLES / f"{language}.json").exists():
        sys.exit(f"{language}: not a language this script builds. English and Russian are written by hand.")
    sent = read_translation(source)
    kept = {key for key, note in notes.items() if note == "KEEP"}

    problems = []
    for key, text in sent.items():
        whole, _, form = key.partition("#")
        if key not in english and not (form in FORMS and f"{whole}#other" in english):
            problems.append(f"{key}: no such string.")
            continue
        if key in kept:
            continue
        if not text:
            problems.append(f"{key}: empty.")
        source_text = english.get(key, english.get(f"{whole}#other", ""))
        if places(text) != places(source_text):
            problems.append(f"{key}: the English has {places(source_text)}, the translation has {places(text)}.")
    for key in english:
        if key not in kept and key not in sent:
            problems.append(f"{key}: not translated.")
    if problems:
        sys.exit("\n".join(problems) + f"\n{language}.json was not written.")
    if not write:
        print("ok")
        return

    # Laid out as en.json is, group by group, so two tables read side by side.
    extra_forms: dict[str, list[str]] = {}
    for key in sent:
        whole, _, form = key.partition("#")
        if key not in english:
            extra_forms.setdefault(f"{whole}#other", []).append(key)
    lines: list[str] = []
    for line in (TABLES / "en.json").read_text(encoding="utf-8").splitlines():
        match = ENTRY.match(line)
        if not match:
            if line == "" and lines and lines[-1] != "":
                lines.append("")
            continue
        key = match.group(1)
        # A form English does not have goes just before the language's `other`.
        for one in [*extra_forms.get(key, []), key]:
            if one not in kept:
                lines.append(f"  {json.dumps(one)}: {json.dumps(sent[one], ensure_ascii=False)},")
    while lines and lines[-1] == "":
        lines.pop()
    lines[-1] = lines[-1].rstrip(",")
    (TABLES / f"{language}.json").write_text("{\n" + "\n".join(lines) + "\n}\n", encoding="utf-8")
    print(f"{sum(1 for line in lines if line)} strings -> {language}.json")


def main() -> None:
    arguments = sys.argv[1:]
    if arguments[:1] == ["export"] and len(arguments) <= 2:
        export(pathlib.Path(arguments[1]) if len(arguments) == 2 else HANDOFF)
    elif arguments[:1] in (["import"], ["check"]) and len(arguments) == 3:
        build(arguments[1], pathlib.Path(arguments[2]), write=arguments[0] == "import")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
