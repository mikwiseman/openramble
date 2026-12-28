#!/usr/bin/env python3
"""Post release to Sparkle update feed.

Feed (appcast) - a regular RSS file with a list of versions. Sparkle downloads it,
looks at the most recent entry and checks the image signature against the public key
from Info.plist. Everything else in the file is for people reading the feed.

Why a separate script, and not generate_appcast from Sparkle: it collects the feed
from the folder with images and writes its own release descriptions. We need
English "what's new" text and exactly one entry per version.

It is launched from scripts/release.sh and scripts/early.py, the parameters come from
environment variables.

An early version (CHANNEL=early) is an entry with a channel, which Sparkle offers
only to an app that asks for it. Its number is that of a normal version with a
second part, 153.1, so the next normal one, 154, is newer for everybody. The normal
entry stays, and stays first: other scripts read it there. TAKE_OUT=153.1 removes an
early entry and does nothing else.
"""

from __future__ import annotations

import html
import os
import re
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE_NS)
# One that is taken out again leaves the one before it for those who come new.
KEEP_EARLY = 3


def required(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        sys.exit(f"update-appcast: {name} variable not set")
    return value


def sparkle(tag: str) -> str:
    return f"{{{SPARKLE_NS}}}{tag}"


def inline(text: str) -> str:
    """Bold is the one mark inside a line."""
    line = html.escape(text)
    while line.count("**") > 1:
        line = line.replace("**", "<strong>", 1).replace("**", "</strong>", 1)
    return line


def notes_to_html(text: str) -> str:
    """Turn notes into simple markup.

    Markdown headings become HTML headings, lines starting with “-” become lists,
    the rest become paragraphs, and **bold** stays bold.
    Nothing else is intentionally supported: the release notes are not the place for
    layout, and full-fledged markdown would entail a dependency.
    """
    blocks: list[str] = []
    bullets: list[str] = []

    def flush() -> None:
        if bullets:
            items = "".join(f"<li>{inline(item)}</li>" for item in bullets)
            blocks.append(f"<ul>{items}</ul>")
            bullets.clear()

    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            flush()
        elif line.startswith(("- ", "* ")):
            bullets.append(line[2:].strip())
        elif line.startswith("# "):
            flush()
            blocks.append(f"<h2>{html.escape(line[2:].strip())}</h2>")
        else:
            flush()
            blocks.append(f"<p>{inline(line)}</p>")
    flush()

    return "".join(blocks)


Build = tuple[int, ...]


def parse_build(text: str) -> Build:
    """153 is a normal version, 153.2 the second early one after it."""
    if not re.fullmatch(r"[0-9]+(\.[0-9]+)?", text):
        raise ValueError(f"not a build number: {text}")
    return tuple(int(part) for part in text.split("."))


def build_number(item: ET.Element) -> Build:
    """Record build number. It’s also the key: one version - one record."""
    try:
        return parse_build((item.findtext(sparkle("version")) or "").strip())
    except ValueError:
        return (-1,)


def is_early(item: ET.Element) -> bool:
    return item.find(sparkle("channel")) is not None


def in_order(items: list[ET.Element], keep: int) -> list[ET.Element]:
    """The normal versions, then the early ones that are newer than all of them."""
    normal = [item for item in items if not is_early(item)][:keep]
    newest = max((build_number(item) for item in normal), default=(-1,))
    early = [item for item in items if is_early(item) and build_number(item) > newest]
    return normal + early[:KEEP_EARLY]


def write(tree: ET.ElementTree, channel: ET.Element, items: list[ET.Element], appcast: Path) -> None:
    for old in channel.findall("item"):
        channel.remove(old)
    channel.extend(items)
    ET.indent(tree, space="  ")
    appcast.parent.mkdir(parents=True, exist_ok=True)
    tree.write(appcast, encoding="utf-8", xml_declaration=True)
    with appcast.open("a", encoding="utf-8") as handle:
        handle.write("\n")


def load_channel(path: Path, title: str, feed_url: str) -> tuple[ET.ElementTree, ET.Element]:
    if path.exists():
        tree = ET.parse(path)
        channel = tree.getroot().find("channel")
        if channel is None:
            sys.exit(f"update-appcast: there is no <channel> in {path} - fix the file manually")
        return tree, channel

    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = title
    ET.SubElement(channel, "link").text = feed_url
    ET.SubElement(channel, "description").text = f"Updates {title}"
    ET.SubElement(channel, "language").text = "en"
    return ET.ElementTree(rss), channel


def take_out(appcast: Path, text: str) -> None:
    tree, channel = load_channel(appcast, "", "")
    items = channel.findall("item")
    left = [item for item in items if not (is_early(item) and build_number(item) == parse_build(text))]
    if len(left) == len(items):
        sys.exit(f"update-appcast: there is no early version {text} in {appcast}")
    write(tree, channel, left, appcast)
    print(f" took early version {text} out of {appcast}")


def main() -> None:
    appcast = Path(required("APPCAST"))
    if os.environ.get("TAKE_OUT"):
        take_out(appcast, os.environ["TAKE_OUT"])
        return
    notes_path = Path(required("NOTES_PATH"))
    version = required("VERSION")
    build = parse_build(required("BUILD"))
    minimum_os = required("MIN_OS")
    feed_url = required("FEED_URL")
    dmg_url = required("DMG_URL")
    length = required("LENGTH")
    signature = required("SIGNATURE")
    app_name = required("APP_NAME")
    keep = int(os.environ.get("KEEP_ITEMS", "10"))
    channel_name = os.environ.get("CHANNEL", "")
    hardware = os.environ.get("HARDWARE", "")

    written = ".".join(map(str, build))
    if bool(channel_name) != (len(build) == 2):
        sys.exit(f"update-appcast: {written} - an early version has a second number, a normal one has none.")

    tree, channel = load_channel(appcast, app_name, feed_url)
    items = channel.findall("item")

    # The build number must increase: Sparkle compares it, and the version
    # with a lower number simply won’t arrive for anyone.
    newest = max((build_number(item) for item in items), default=(-1,))
    if build < newest:
        sys.exit(
            f"update-appcast: build {written} is smaller than already published {'.'.join(map(str, newest))}.\n"
            "Raise CURRENT_PROJECT_VERSION in apps/macos/project.yml."
        )
    if build == newest:
        print(f" assembly {written} is already in the feed - I’m replacing the entry")

    item = ET.Element("item")
    ET.SubElement(item, "title").text = version
    ET.SubElement(item, "pubDate").text = format_datetime(
        datetime.now(timezone.utc).astimezone()
    )
    ET.SubElement(item, sparkle("version")).text = written
    ET.SubElement(item, sparkle("shortVersionString")).text = version
    ET.SubElement(item, sparkle("minimumSystemVersion")).text = minimum_os
    if channel_name:
        ET.SubElement(item, sparkle("channel")).text = channel_name
    if hardware:
        ET.SubElement(item, sparkle("hardwareRequirements")).text = hardware
    ET.SubElement(item, "description").text = notes_to_html(
        notes_path.read_text(encoding="utf-8")
    )
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": dmg_url,
            "length": length,
            "type": "application/octet-stream",
            sparkle("edSignature"): signature,
        },
    )

    # Fresh first. Re-release of the same assembly should not leave a duplicate.
    write(tree, channel, in_order([item] + [old for old in items if build_number(old) != build], keep), appcast)
    print(f" wrote version {version} (build {written}) to {appcast}")


if __name__ == "__main__":
    main()
