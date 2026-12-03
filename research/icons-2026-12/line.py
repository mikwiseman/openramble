"""The line hand: the 30 tools drawn as one line, 2 units on a 16 unit canvas.

One rule decides solid or line: a shape that can hold a 2 unit hole is drawn as a line around it; a shape too small
for that is solid. Ends are cut square, corners are round by the line's own half width."""
from linekit import *
from shapes import f


def tri(pts, r=0.5):
    return fill(P(pts, True, r))


def search():
    return [ring(7, 7, 5), seg(10.6, 10.6, 14.4, 14.4)]

def copy():
    return [box(6, 5, 14, 14), line(P([(4, 11), (2, 11), (2, 2), (10, 2), (10, 3)], r=1))]

def paste():
    return [box(3, 3, 13, 14), cut(rrect(5, 0, 11, 6, 0)), block(6, 1, 10, 5, 1)]

def share():
    return [line(P([(3, 9), (3, 14), (13, 14), (13, 9)], r=1)), seg(8, 2, 8, 11), line(P([(4.5, 5.5), (8, 2), (11.5, 5.5)]))]

def delete():
    return [seg(2, 4, 14, 4), block(6, 1, 10, 3.5, 0.5), line(P([(4, 6.5), (4, 14), (12, 14), (12, 6.5)], r=1)), seg(8, 7.5, 8, 11.5)]

def more():
    return [block(7, 2, 9, 4, 0.5), block(7, 7, 9, 9, 0.5), block(7, 12, 9, 14, 0.5)]

def close():
    return [seg(3, 3, 13, 13), seg(13, 3, 3, 13)]

def back():
    return [seg(3.5, 8, 14, 8), line(P([(8, 3), (3, 8), (8, 13)]))]

def forward():
    return [seg(2, 8, 12.5, 8), line(P([(8, 3), (13, 8), (8, 13)]))]

def open_():
    return [line(P([(3, 6), (8, 11), (13, 6)]))]

def play():
    return [line(P([(5, 3), (13, 8), (5, 13)], True))]

def pause():
    return [seg(5, 3, 5, 13), seg(11, 3, 11, 13)]

def settings():
    teeth = []
    for k in range(6):
        a = math.radians(60 * k + 30)
        teeth.append(seg(8 + 4 * math.cos(a), 8 + 4 * math.sin(a), 8 + 7 * math.cos(a), 8 + 7 * math.sin(a)))
    return [ring(8, 8, 3)] + teeth

def microphone():
    return [block(5, 1, 11, 9, 3), line(arc(8, 6, 5, 0, 180)), seg(8, 11, 8, 14), seg(5, 14, 11, 14)]

def sound():
    return [fill(P([(1, 6), (4, 6), (8, 2.5), (8, 13.5), (4, 10), (1, 10)], True, 0.5)), line(arc(8, 8, 5, -50, 50))]

def key():   # the key cap as the apps draw it: a face standing on its rim
    return [box(2, 2, 14, 10, 2), line(P([(2, 9), (2, 14), (14, 14), (14, 9)], r=2)), block(6, 5, 10, 7, 0.5)]

def keyboard():   # three keys and the space bar in a wide board, every gap 2 (two keys in a square read as a face)
    return [box(1, 3, 15, 13), block(3, 5, 5, 7, 0), block(7, 5, 9, 7, 0), block(11, 5, 13, 7, 0), block(5, 9, 11, 11, 0)]

def words():
    ribbon = P([(8, 1), (10, 1), (10, 8), (9, 7), (8, 8)], True)
    return [box(3, 2, 13, 14), cut(rrect(7, 0, 11, 4, 0)), fill(ribbon)]

def snippets():
    def mark(cx):
        return [disc(cx, 6, 3), fill(P([(cx + 3, 6), (cx, 6), (cx - 2, 13), (cx, 13)], True))]
    return mark(4) + mark(12)

def history():
    return [ring(8, 8, 6), line(P([(8, 4.5), (8, 8), (11, 8)]))]

def meeting():
    return [box(2, 2, 9, 5), block(6, 8, 15, 13, 1), tri([(15, 13), (11, 13), (15, 15.5)], 0.25)]

def screen():
    return [box(2, 2, 14, 11), disc(8, 6.5, 1.5), seg(8, 12, 8, 13), seg(5, 14, 11, 14)]

def camera():
    return [box(2, 4, 10, 12), tri([(11.5, 8), (15, 4.5), (15, 11.5)])]

def file():
    return [line(P([(3, 2), (9, 2), (13, 6), (13, 14), (3, 14)], True, 1)), line(P([(9, 2), (9, 6), (13, 6)])), fill(P([(9, 2), (9, 6), (13, 6)], True))]

def folder():
    return [line(P([(2, 3), (6, 3), (8, 5), (14, 5), (14, 13), (2, 13)], True, 1))]

def download():
    return [seg(8, 1, 8, 10), line(P([(4, 6.5), (8, 10.5), (12, 6.5)])), seg(3, 14, 13, 14)]

def export():
    return [line(P([(8, 2), (3, 2), (3, 14), (8, 14)], r=1)), seg(6.5, 8, 14, 8), line(P([(10.5, 4.5), (14, 8), (10.5, 11.5)]))]

def keep():
    return [seg(4.5, 2, 11.5, 2), line(P([(6, 2), (6, 6.5), (4, 10), (12, 10), (10, 6.5), (10, 2)])), seg(8, 11, 8, 15)]

def edit():   # too narrow to hold a hole, so it is solid: the body, a cut, the point
    return [fill(P([(10.5, 1.5), (14.5, 5.5), (6, 14), (1.5, 14.5), (2, 10)], True, 0.5)), cut(P([(3.2, 8.8), (7.2, 12.8)]), 1.6)]

def device():
    return [box(3, 3, 13, 10), seg(1, 13, 15, 13)]

def info():
    return [ring(8, 8, 6), disc(8, 4.75, 1.25), block(7, 7, 9, 12, 0.5)]


TOOLS = {"search": search, "copy": copy, "paste": paste, "share": share, "delete": delete, "more": more, "close": close,
         "back": back, "forward": forward, "open": open_, "play": play, "pause": pause, "settings": settings,
         "microphone": microphone, "sound": sound, "key": keyboard, "words": words, "snippets": snippets, "history": history,
         "meeting": meeting, "screen": screen, "camera": camera, "file": file, "folder": folder, "download": download,
         "export": export, "keep": keep, "edit": edit, "device": device, "info": info}
