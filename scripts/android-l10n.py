#!/usr/bin/env python3
"""Builds the Android app's translated strings from the translators' files.

    ./scripts/android-l10n.py [language ...]

English (res/values) and Russian (res/values-ru) are written by hand. Every
other language comes from ~/.openramble/l10n/out/<language>/android.tsv, one
line per string: the id, a tab, the translation, as plain text. A string that
depends on a number has one line per plural form of that language, named as
Unicode names them: `name#one`, `name#few`, `name#other`. With no language
given, every translators' file there is built.

The result is res/values-<language>/strings.xml, laid out as res/values is:
the same order and section headings, without the notes for translators and
without the names that are the same in every language. Hebrew goes to
values-iw, the code Android's resources and this app's locale filters use.

Android's escaping is done here: backslash, apostrophe and quotation mark get
a backslash, `&` and `<` become entities, a line break becomes `\\n`, and a
leading `@` or `?` gets a backslash. In a string with places to fill in
(`%1$s`, `%2$d`), every other `%` is doubled, as the English file stores
"Writing · %1$d%%", so "45 %" with a space before it formats too.

A file with a missing, unknown or empty string, or with different places to
fill in than the English, is refused and nothing is written for it.
"""
from __future__ import annotations

import html
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RES = ROOT / "apps/android/app/src/main/res"
SOURCE = pathlib.Path.home() / ".openramble/l10n/out"

PLACE = re.compile(r"%\d+\$[sd]")
LONE_PERCENT = re.compile(r"%(?!\d+\$[sd])")
SECTION = re.compile(r"^\s*<!-- ===== .* ===== -->$")
STRING = re.compile(r'^\s*<string name="([a-z0-9_]+)"( translatable="false")?>(.*)</string>$')
PLURALS = re.compile(r'^\s*<plurals name="([a-z0-9_]+)">$')
ITEM = re.compile(r'^\s*<item quantity="([a-z]+)">(.*)</item>$')
FORMS = ["zero", "one", "two", "few", "many", "other"]
FOLDER = {"he": "iw"}


def english() -> tuple[list[tuple[str, list[str]]], dict[str, str], set[str]]:
    """The sections of res/values in order, each with its string ids, the
    English text of each id (a plural by its `other` form), and the plural ids."""
    sections: list[tuple[str, list[str]]] = []
    texts: dict[str, str] = {}
    plurals: set[str] = set()
    current_plural = None
    for line in (RES / "values/strings.xml").read_text(encoding="utf-8").splitlines():
        if SECTION.match(line):
            sections.append((line.strip(), []))
        elif match := STRING.match(line):
            name, untranslatable, text = match.groups()
            if not untranslatable:
                sections[-1][1].append(name)
                texts[name] = html.unescape(text)
        elif match := PLURALS.match(line):
            current_plural = match.group(1)
            sections[-1][1].append(current_plural)
            plurals.add(current_plural)
        elif (match := ITEM.match(line)) and current_plural and match.group(1) == "other":
            texts[current_plural] = html.unescape(match.group(2))
    return [(header, ids) for header, ids in sections if ids], texts, plurals


def escape(text: str, formatted: bool) -> str:
    text = (
        text.replace("\\", "\\\\")
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace("'", "\\'")
        .replace('"', '\\"')
        .replace("\n", "\\n")
    )
    if formatted:
        text = LONE_PERCENT.sub("%%", text)
    if text[:1] in ("@", "?"):
        text = "\\" + text
    return text


def read(path: pathlib.Path) -> dict[str, str]:
    sent: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), start=1):
        if not line.strip():
            continue
        if "\t" not in line:
            sys.exit(f"{path}:{number}: expected id<TAB>translation.")
        key, text = line.split("\t", 1)
        if key in sent:
            sys.exit(f"{path}:{number}: {key} is given twice.")
        sent[key] = text.strip()
    return sent


def build(language: str) -> None:
    sections, texts, plurals = english()
    sent = read(SOURCE / language / "android.tsv")

    problems: list[str] = []
    forms: dict[str, dict[str, str]] = {}
    plain: dict[str, str] = {}
    for key, text in sent.items():
        name, _, form = key.partition("#")
        if name not in texts or (name in plurals) != bool(form):
            problems.append(f"{key}: no such string.")
            continue
        if form and form not in FORMS:
            problems.append(f"{key}: “{form}” is not a plural form.")
            continue
        if not text:
            problems.append(f"{key}: empty.")
        if sorted(PLACE.findall(text)) != sorted(PLACE.findall(texts[name])):
            problems.append(f"{key}: the English has {sorted(PLACE.findall(texts[name]))}, the translation has {sorted(PLACE.findall(text))}.")
        if form:
            forms.setdefault(name, {})[form] = text
        else:
            plain[name] = text
    for name in texts:
        if name in plurals and "other" not in forms.get(name, {}):
            problems.append(f"{name}#other: not translated.")
        elif name not in plurals and name not in plain:
            problems.append(f"{name}: not translated.")
    if problems:
        sys.exit("\n".join(problems) + f"\n{language}: nothing was written.")

    lines = ['<?xml version="1.0" encoding="utf-8"?>', "<resources>"]
    for index, (header, ids) in enumerate(sections):
        if index:
            lines.append("")
        lines.append(f"    {header}")
        for name in ids:
            formatted = bool(PLACE.search(texts[name]))
            if name in plurals:
                lines.append(f'    <plurals name="{name}">')
                for form in FORMS:
                    if form in forms[name]:
                        lines.append(f'        <item quantity="{form}">{escape(forms[name][form], formatted)}</item>')
                lines.append("    </plurals>")
            else:
                lines.append(f'    <string name="{name}">{escape(plain[name], formatted)}</string>')
    lines.append("</resources>")

    folder = RES / f"values-{FOLDER.get(language, language)}"
    folder.mkdir(exist_ok=True)
    (folder / "strings.xml").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{language}: {len(plain)} strings, {len(forms)} plurals -> {folder.relative_to(ROOT)}/strings.xml")


def main() -> None:
    languages = sys.argv[1:] or sorted(path.parent.name for path in SOURCE.glob("*/android.tsv"))
    for language in languages:
        if language in ("en", "ru"):
            sys.exit(f"{language}: written by hand, not built.")
        build(language)


if __name__ == "__main__":
    main()
