"""The block hand, redrawn after the review of 3 December 2026.

The kit and its rules are unchanged (blockkit.py is the family as shipped in 0.51.0). What changes:

  one arrow        back, forward, share, download and export carry the same arrow: a head twice as wide as it is
                   long on a 4 unit shaft, which lands on whole pixels at 24 and at 16
  open             a chevron, so it is never play turned on its side
  discs, not rings info and history are solid discs with the letter and the hands cut out, as done is cut, and
                   search has a 4 unit ring: the hand now weighs the same from tool to tool
  export           the page with its corner cut, and the arrow leaving it (the plain slab read as sign out)
  meeting          two people (two speech bubbles read as chat)
  screen recording a solid screen with the record ring cut into it (a frame with a dot read as a webcam)
  paste            a wide clip across the board's top edge (a small nub read as a battery)
  your words       a closed book with its title plate (the ribbon read as bookmarks)
  16 px            every tool that has a straight edge has its own drawing, one unit to the pixel, every straight
                   edge on a whole pixel and every gap 2 pixels; only close and edit, which are all diagonal, are
                   the 24 drawing made small
"""
from blockkit import *
import blockkit as BK


def chevron(cx, top, w, tv):
    """a chevron pointing down: w wide, its arms tv thick measured across the page, its ends cut level"""
    h = w / 2
    return Poly([(cx - h, top), (cx - h + tv, top), (cx, top + h - tv), (cx + h - tv, top), (cx + h, top), (cx, top + h)], 0.5)


# ------------------------------------------------------------------ 24
def T_search():
    c = 9.5
    return draw(add(ring(c, c, 15, 4)), add(turned_block(c + 7.6, c + 7.6, 10, 4, 45)))

def T_paste():
    return draw(add(block(4, 4, 16, 18)), add(block(8, 1, 8, 5, 1), gap=2))

def T_share():
    tray = Poly([(4, 11), (7, 11), (7, 19), (17, 19), (17, 11), (20, 11), (20, 22), (4, 22)], [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 2, 2])
    return draw(add(tray), add(block(10, 7, 4, 10)), add(tri((12, 1), (19, 8), (5, 8))))

def T_back():
    return draw(add(tri((2, 12), (11, 3), (11, 21), 1.5)), add(block(10, 10, 12, 4)))

def T_forward():
    return draw(add(tri((22, 12), (13, 21), (13, 3), 1.5)), add(block(2, 10, 12, 4)))

def T_open():
    return draw(add(chevron(12, 8, 16, 5)))

def T_words():   # a closed book: the spine, and the title plate on its cover
    return draw(add(block(5, 2, 14, 20)), cut(block(8, 0, 2, 24, 0)), cut(block(12, 6, 5, 3, 0.5)))

def T_history():
    hands = Poly([(10.5, 6), (13.5, 6), (13.5, 10.5), (17, 10.5), (17, 13.5), (10.5, 13.5)], [0.5, 0.5, 0, 0.5, 0.5, 0.5])
    return draw(add(disc(12, 12, 18)), cut(hands))

def T_meeting():   # two people: the one behind stands clear of the one in front by the gap
    back = [disc(17, 8, 6), half(17, 21, 12, 180)]
    front = [disc(8, 7, 8), half(8, 21, 16, 180)]
    return draw(add(back), cut([Disc(8, 7, 6), Disc(8, 21, 10)]), add(front))

def T_screen():   # the screen, the record sign cut into it, the foot
    return draw(add(block(2, 3, 20, 14)), cut(ring(12, 10, 10, 3)), add(block(7, 19, 10, 3)))

def T_download():
    return draw(add(block(10, 2, 4, 8)), add(tri((5, 9), (19, 9), (12, 16))), add(block(3, 19, 18, 3)))

def T_export():   # the page with its corner cut; the arrow leaves through its edge
    page = Poly([(3, 2), (10, 2), (14, 6), (14, 22), (3, 22)], [2, 0.5, 0.5, 2, 2])
    return draw(add(page), cut(block(7, 10, 10, 4, 0)), add(tri((16, 5), (23, 12), (16, 19), [0.5, 1, 0.5])))

def T_info():
    return draw(add(disc(12, 12, 18)), cut([disc(12, 7.5, 3.5), block(10.25, 10.5, 3.5, 7, 0.5)]))

def T_phone():   # "on this device", on iPhone
    return draw(add(block(6, 2, 12, 20, 2.5)), cut(block(9.5, 17.5, 5, 1.5, 0.5)))


# ------------------------------------------------------------------ 16, one unit = one pixel
def S_search():
    return draw(add(ring(6.5, 6.5, 11, 3)), add(turned_block(12, 12, 6, 3, 45, 0.5)))

def S_copy():
    return draw(add(block(2, 1, 8, 10, 1)), add(block(6, 5, 8, 10, 1), gap=2))

def S_paste():
    return draw(add(block(2, 3, 12, 12, 1.5)), add(block(6, 1, 4, 4, 1), gap=2))

def S_share():
    tray = Poly([(2, 7), (4, 7), (4, 12), (12, 12), (12, 7), (14, 7), (14, 14), (2, 14)], [0.5, 0.5, 0, 0, 0.5, 0.5, 1.5, 1.5])
    return draw(add(tray), add(block(7, 4, 2, 6, 0)), add(tri((8, 0), (13, 5), (3, 5), 0.5)))

def S_delete():
    return draw(add(block(2, 3, 12, 2, 0.5)), add(block(6, 1, 4, 2, 0.5)), add(block(3, 7, 10, 8, 1.5)))

def S_more():
    return draw(add([disc(7.5, 2.5, 3), disc(7.5, 7.5, 3), disc(7.5, 12.5, 3)]))

def S_back():
    return draw(add(tri((1, 8), (7, 2), (7, 14), 1)), add(block(6, 7, 9, 2, 0.5)))

def S_forward():
    return draw(add(tri((15, 8), (9, 14), (9, 2), 1)), add(block(1, 7, 9, 2, 0.5)))

def S_open():
    return draw(add(chevron(8, 5, 12, 3)))

def S_play():
    return draw(add(tri((4, 2), (14, 8), (4, 14), 1)))

def S_pause():
    return draw(add([block(3, 2, 4, 12, 1), block(9, 2, 4, 12, 1)]))

def S_settings():
    return draw(add([turned_block(8, 8, 2, 14, a, 0) for a in (0, 60, 120)]), add(disc(8, 8, 10)), cut(disc(8, 8, 4)))

def S_microphone():
    return draw(add(block(6, 1, 4, 8, 2)), add(Arc(8, 6, 6, 4, 0, 180)), add(block(7, 11, 2, 3, 0)), add(block(4, 13, 8, 2, 0.5)))

def S_sound():
    return draw(add([block(1, 5, 4, 6, 0.5), tri((9, 2), (9, 14), (2, 8), 0.5)]), add(Arc(6, 8, 8, 6, -40, 40)))

def S_key():   # three keys and the space bar: holes and bridges 2 pixels each
    keys = [block(3 + 4 * i, 6, 2, 2, 0) for i in range(3)]
    return draw(add(block(1, 4, 14, 10, 1.5)), cut(keys), cut(block(5, 10, 6, 2, 0)))

def S_words():
    return draw(add(block(2, 1, 12, 14, 1.5)), cut(block(4, 0, 2, 16, 0)), cut(block(8, 4, 4, 2, 0)))

def S_history():
    hands = Poly([(7, 4), (9, 4), (9, 7), (12, 7), (12, 9), (7, 9)], 0)
    return draw(add(disc(8, 8, 14)), cut(hands))

def S_meeting():
    back = [disc(13, 6, 4), half(12, 15, 8, 180)]
    front = [disc(6, 5, 6), half(6, 15, 10, 180)]
    return draw(add(back), cut([Disc(6, 5, 5), Disc(6, 15, 7)]), add(front))

def S_screen():
    return draw(add(block(1, 1, 14, 10, 1.5)), cut(disc(8, 6, 6)), add(disc(8, 6, 2)), add(block(4, 13, 8, 2, 0.5)))

def S_file():
    return draw(add(Poly([(3, 1), (9, 1), (13, 5), (13, 15), (3, 15)], [1.5, 0, 0, 1.5, 1.5])))

def S_folder():
    back = Poly([(2, 2), (7, 2), (8, 3), (14, 3), (14, 5), (2, 5)], [1, 0.5, 0, 1, 0, 0])
    return draw(add(back), add(block(2, 7, 12, 7, 1.5)))

def S_download():
    return draw(add(block(7, 1, 2, 6, 0.5)), add(tri((3, 6), (13, 6), (8, 11), 0.5)), add(block(2, 13, 12, 2, 0.5)))

def S_export():
    page = Poly([(1, 1), (6, 1), (9, 4), (9, 15), (1, 15)], [1.5, 0, 0, 1.5, 1.5])
    return draw(add(page), cut(block(4, 8, 8, 2, 0)), add(tri((11, 4), (16, 9), (11, 14), [0, 0.75, 0])))

def S_keep():
    needle = Poly([(7, 9), (9, 9), (9, 13), (8, 15), (7, 13)], 0)
    return draw(add(block(5, 1, 6, 2, 0.5)), add(block(6, 3, 4, 4, 0)), add(block(3, 7, 10, 2, 0.5)), add(needle))

def S_device():
    return draw(add(block(3, 2, 10, 7, 1)), add(block(1, 11, 14, 2, 0.5)))

def S_info():
    return draw(add(disc(8, 8, 14)), cut([block(7, 4, 2, 2, 0), block(7, 7, 2, 5, 0)]))


CHANGED = {"search": T_search, "paste": T_paste, "share": T_share, "back": T_back, "forward": T_forward, "open": T_open,
           "words": T_words, "history": T_history, "meeting": T_meeting, "screen": T_screen, "download": T_download,
           "export": T_export, "info": T_info}
TOOLS = [(k, n, CHANGED.get(k, fn), w) for k, n, fn, w in BK.TOOLS]
TOOLS16 = {"search": S_search, "copy": S_copy, "paste": S_paste, "share": S_share, "delete": S_delete, "more": S_more,
           "back": S_back, "forward": S_forward, "open": S_open, "play": S_play, "pause": S_pause,
           "settings": S_settings, "microphone": S_microphone, "sound": S_sound, "key": S_key, "words": S_words,
           "snippets": BK.S_snippets, "history": S_history, "meeting": S_meeting, "screen": S_screen,
           "camera": BK.S_camera, "file": S_file, "folder": S_folder, "download": S_download, "export": S_export,
           "keep": S_keep, "device": S_device, "info": S_info}
