#!/usr/bin/env python3
"""Builds en-words.bloom, the list of ordinary English words.

    scripts/build_en_words.py SCOWL_DIRECTORY \
        Packages/DictationCore/Sources/DictationCore/Resources/en-words.bloom

A word that stands in a window with a capital is taken for a name only if
English does not know it, so `WindowNames.swift` asks this file first. The input
is the directory `final` of SCOWL (http://wordlist.aspell.net), its lower case
words up to size 50, British and American.

The file has the form of ru-words.bloom: 'RUW1', the number of probes (one
byte), the number of bits (four, little-endian), then the bits.
"""

import os
import re
import struct
import sys

SIZES = (10, 20, 35, 40, 50)
PARTS = ("english", "american", "british")
SHORTEST_WORD = 3
BITS_PER_WORD = 10
PROBES = 7

# Words of today's windows that SCOWL leaves out or puts among the rare ones.
OF_WINDOWS = """
    analytics app attendee attendees auntie apps async autocomplete backend backlog bool backlink blog blogs boolean bot bots branding
    changelog chatbot checkbox checkboxes checklist checklists clickable codebase config configs dataset
    datasets deliverable deliverables deploy deployed deploys deployment dev devs diff diffs dropdown ebook
    ecommerce emoji emojis enum env faq favorites favourites feed feedback feeds filename finalized frontend
    fullscreen gif gifs github handover handovers hashtag hashtags homepage hotfix html huddle huddles inbox int iframe intro intros jpeg json
    keynote laptop laptops lifecycle lint localhost login logins logout logs lookup markdown metadata middleware
    minimap mockup mockups multiplayer newsletter newsletters npm offline offsite online onboarding onsite
    outage outages paywall pdf permalink placeholder placeholders plugin plugins podcast podcasts popup popups
    preview previews pricing profiler readme recap refactor refactored refactoring refactors reminders repo
    repos retry rollback rollout rollouts roadmap roadmaps runtime saas schema schemas screenshot screenshots
    scrollable selfie semver sidebar signup signups smartphone spam spreadsheet stderr stdout src standup
    standups stakeholder stakeholders startup startups struct subfolder subtask subtasks sync synced syncing
    tbd todo todos toggles tooltip tooltips undo unread unsubscribe unsnooze upload uploaded uploading uploads
    upvote url urls username usernames utils vlog voicemail walkthrough webhook webhooks webinar webinars webpage
    website websites whitespace widget widgets wifi wiki workflow workflows workspace workspaces yaml
""".split()


def fnv1a(text):
    value = 0xCBF29CE484222325
    for byte in text.encode():
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def main(source, target):
    known = set(OF_WINDOWS)
    for part in PARTS:
        for size in SIZES:
            path = os.path.join(source, f"{part}-words.{size}")
            if not os.path.exists(path):
                continue
            with open(path, encoding="latin-1") as lines:
                words = (line.strip() for line in lines)
                known.update(w for w in words if len(w) >= SHORTEST_WORD and re.fullmatch("[a-z]+", w))
    size = (len(known) * BITS_PER_WORD + 7) // 8 * 8
    bits = bytearray(size // 8)
    for word in known:
        value = fnv1a(word)
        low, high = value & 0xFFFFFFFF, (value >> 32) | 1
        for probe in range(PROBES):
            place = (low + probe * high) % size
            bits[place >> 3] |= 1 << (place & 7)
    with open(target, "wb") as out:
        out.write(b"RUW1" + struct.pack("<BI", PROBES, size) + bytes(bits))
    print(f"{len(known)} words, {len(bits)} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
