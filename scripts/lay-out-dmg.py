#!/usr/bin/env python3
"""How the window of the disk image looks: the app, an arrow, Applications.

  scripts/lay-out-dmg.py /Volumes/OpenRamble

Run on a Mac on a writable image that is mounted under the name it ships with
and holds `.background/background.png`. It writes the `.DS_Store` of that
volume. The one in `apps/macos/DiskImage` came from here and is copied by
`build-dmg.sh`, so a release needs neither this script nor its two packages:

  pip install ds_store==1.3.4 mac_alias==2.2.4
"""

import sys
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias, Bookmark

# The picture is 640 by 400 points, and the title bar stands above it.
WIDTH, HEIGHT, BAR = 640, 400, 28
LINE = 172
PLACES = {"OpenRamble.app": (180, LINE), "Applications": (460, LINE)}

volume = Path(sys.argv[1])
picture = volume / ".background" / "background.png"
with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
    store["."]["vSrn"] = ("long", 1)
    store["."]["bwsp"] = {
        "WindowBounds": f"{{{{240, 160}}, {{{WIDTH}, {HEIGHT + BAR}}}}}",
        "ShowSidebar": False,
        "ContainerShowSidebar": False,
        "ShowToolbar": False,
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
        "PreviewPaneVisibility": False,
        "SidebarWidth": 180,
    }
    store["."]["icvp"] = {
        "viewOptionsVersion": 1,
        "arrangeBy": "none",
        "iconSize": 128.0,
        "textSize": 13.0,
        "labelOnBottom": True,
        "showIconPreview": True,
        "showItemInfo": False,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "backgroundType": 2,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "backgroundImageAlias": Alias.for_file(str(picture)).to_bytes(),
    }
    store["."]["pBBk"] = Bookmark.for_file(str(picture))
    store["."]["icvl"] = (b"type", b"icnv")
    for name, place in PLACES.items():
        store[name]["Iloc"] = place
