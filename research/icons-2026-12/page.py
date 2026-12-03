#!/usr/bin/env python3
"""The options page: the marks side by side, the hands side by side, and the signs that stay either way.

    python3 page.py            writes out/icons.html (the page as published) and photographs it wide and narrow
"""
import pathlib, subprocess
import family as F
import marks as M
from shapes import PAGE, INK, DRED

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / "out"

TODAY = {"mark": "disc", "hand": "block"}
PICK = {"mark": "disc", "hand": "block2"}
SAY = {"disc": "half said, half written", "open": "the lines further apart", "short": "the last line ends early",
       "bubble": "the same disc, speaking"}
SAY_HAND = {"block": "solid parts, like the signs", "block2": "13 tools redrawn, 28 drawn again for 16 px",
            "line": "one line, solid where it is small"}
NAME = dict(M.MARK_NAMES) | dict(F.HANDS)
MARKS = [k for k, _ in M.MARK_NAMES]
HANDS = [k for k, _ in F.HANDS]


def tags(kind, key):
    out = ""
    if PICK[kind] == key:
        out += '<span class="tag pick">my pick</span>'
    if TODAY[kind] == key:
        out += '<span class="tag">today</span>'
    return out


def row(label, cells, cls="", keys=()):
    """one row of evidence; on a narrow screen the columns stack, so every cell carries its option's name"""
    names = [NAME[k] for k in keys] or [""] * len(cells)
    return f'<div class="lab">{label}</div>' + "".join(
        f'<div class="cell {cls}"' + (f' data-n="{n}"' if n else "") + f'>{c}</div>' for c, n in zip(cells, names))


def neutral(px, tone):
    return f'<i class="nt" style="width:{px}px;height:{px}px;background:{tone}"></i>'


# ------------------------------------------------------------------ the marks
def glass(mark):
    return (f'<div class="pair wl">{M.icon(mark, 48, "clear light")}{M.icon(mark, 48, "tinted light")}</div>'
            f'<div class="pair wd">{M.icon(mark, 48, "clear dark")}{M.icon(mark, 48, "tinted dark")}</div>')


def small(mark):
    return "".join(f'<div class="sz {cls}">{M.icon(mark, 60, look)}{M.icon(mark, 29, look)}{M.icon(mark, 16, look)}</div>'
                   for cls, look in (("wl", "default"), ("wd", "dark")))


def dock(mark):
    return (f'<div class="dock">{neutral(48, "#C9D3DC")}{neutral(48, "#B9C7B4")}'
            f'<span class="mac">{M.icon(mark, 48)}</span>{neutral(48, "#D9C7B8")}</div>')


def bars(mark):
    def bar(cls, kind, fg, name):
        return f'<div class="bar {cls}"><b>{name}</b><i class="pill"></i>{M.glyph(mark, "ready", kind, fg)}<i class="pill w"></i></div>'
    return (bar("macl", "mac", INK, "Mac") + bar("macd", "mac", PAGE, "Mac") + bar("winl", "tray", INK, "Windows")
            + bar("gn", "tray", "#fff", "Linux") + f'<div class="zoom">{M.glyph(mark, "ready", "mac", INK, px=72)}</div>')


def named(mark):
    return f'{M.bare(mark, 36)}<b class="wm">openramble</b>'


def taskbars(mark):
    win = "".join(f'<div class="taskbar {t}"><i class="wb"></i>{neutral(24, "#8AA0B8")}{M.icon(mark, 24)}{neutral(24, "#B8A08A")}</div>' for t in ("l", "d"))
    return win + f'<div class="gnome"><div class="dash">{neutral(48, "#8AA0B8")}{M.icon(mark, 48)}{neutral(48, "#B8A08A")}</div></div>'


def dropped():
    cells = "".join(f'<figure>{M.icon(k, 60)}<figcaption>{why}</figcaption></figure>' for k, why in M.DROPPED)
    return f'<div class="dropped"><span class="lab">tried and dropped</span>{cells}</div>'


def marks_board():
    head = "".join(f'<div class="cell head"><h3>{NAME[m]}</h3>{tags("mark", m)}<p>{SAY[m]}</p></div>' for m in MARKS)
    return ('<div class="board" style="--n:4"><div class="lab"></div>' + head
            + row("app icon", [f'<div class="wall wl">{M.icon(m, 200, cls="shadow")}</div>' for m in MARKS], "big", keys=MARKS)
            + row("dark", [f'<div class="wall wd">{M.icon(m, 200, "dark")}</div>' for m in MARKS], "big", keys=MARKS)
            + row("clear, tinted", [glass(m) for m in MARKS], "glass", keys=MARKS)
            + row("60, 29, 16", [small(m) for m in MARKS], "small", keys=MARKS)
            + row("Dock", [dock(m) for m in MARKS], "", MARKS)
            + row("Windows, Linux", [taskbars(m) for m in MARKS], "plat", keys=MARKS)
            + row("menu bar and tray, true size", [bars(m) for m in MARKS], "bars", keys=MARKS)
            + row("with the name", [named(m) for m in MARKS], "named", keys=MARKS)
            + '</div>' + dropped())


# ------------------------------------------------------------------ the hands
def tools(hand, names):
    cells = "".join(f'<figure>{F.tool(hand, k, 24)}{F.tool(hand, k, 16)}'
                    + (f'<figcaption>{F.TOOL_NAMES[k]}</figcaption>' if names else "") + '</figure>' for k in F.TOOL_KEYS)
    return f'<div class="tools">{cells}</div>'


def in_use(hand, mark, dark=False):
    """the parts where they meet: a window's top edge and one row of history, at true size"""
    t = lambda k: f'<span class="btn">{F.tool(hand, k, 16)}</span>'
    pal = {"voice": DRED, "words": PAGE} if dark else None
    top = (f'<div class="top">{M.bare(mark, 20, pal=pal)}<b>openramble</b><span class="sp"></span>{t("search")}{t("history")}{t("words")}{t("settings")}</div>')
    rec = f'<div class="rec">{F.sign("rec", 16)}<b>record</b><span class="sp"></span>{t("microphone")}{t("key")}</div>'
    one = (f'<div class="item">{F.sign("done", 16)}<span class="txt"><i></i><i class="s"></i></span>{t("copy")}{t("share")}{t("delete")}{t("more")}</div>')
    two = (f'<div class="item">{F.sign("need", 16)}<span class="txt"><i class="m"></i><i class="s"></i></span>{t("play")}{t("edit")}{t("more")}</div>')
    return f'<div class="win">{top}{rec}{one}{two}</div>'


def hands_board():
    head = "".join(f'<div class="cell head"><h3>{NAME[h]}</h3>{tags("hand", h)}<p>{SAY_HAND[h]}</p></div>' for h in HANDS)
    return ('<div class="board" style="--n:3"><div class="lab"></div>' + head
            + row("24 and 16", [tools(h, True) for h in HANDS], "", HANDS)
            + row("on ink", [f'<div class="ink dark">{tools(h, False)}</div>' for h in HANDS], "", HANDS)
            + row("in a window", [in_use(h, PICK["mark"]) + f'<div class="dark">{in_use(h, PICK["mark"], True)}</div>' for h in HANDS], "wins", keys=HANDS)
            + '</div>')


# ------------------------------------------------------------------ what stays
def signs_board():
    big = "".join(f'<figure>{F.sign(k, 40)}<figcaption>{F.SIGN_NAMES[k]}</figcaption></figure>' for k in F.SIGN_KEYS)
    def bar(cls, kind, fg, dark, coloured, name):
        cells = "".join(f'<span>{M.glyph(PICK["mark"], s, kind, fg, coloured, dark)}</span>' for s in M.STATES[1:])
        return f'<div class="bar states {cls}"><b>{name}</b>{cells}</div>'
    states = (bar("macl", "mac", INK, False, True, "Mac") + bar("macd", "mac", PAGE, True, True, "Mac")
              + bar("winl", "tray", INK, False, True, "Windows") + bar("gn", "tray", "#fff", True, False, "Linux"))
    return ('<div class="board" style="--n:1"><div class="lab">six signs</div>'
            f'<div class="cell signs">{big}</div>'
            '<div class="lab">menu bar while it listens, writes, needs you</div>'
            f'<div class="cell bars states-wrap">{states}</div></div>')


CSS = """
/* layout: rows of evidence, one column per option, the row's name in a narrow rail on the left */
html{background:var(--page)}
body{background:var(--page);color:var(--ink);font:400 14px/20px var(--text);padding-block:40px 72px;
  padding-left:max(16px,env(safe-area-inset-left,0px));padding-right:max(16px,env(safe-area-inset-right,0px))}
main{max-width:1200px;margin:0 auto;display:grid;gap:72px}
.kicker{font:700 13px/18px var(--face);color:var(--grey);margin:0 0 6px}
h1{font:800 clamp(34px,6vw,56px)/1 var(--face);letter-spacing:-.02em;margin:0;text-wrap:balance}
h2{font:800 clamp(26px,4vw,36px)/1.05 var(--face);letter-spacing:-.015em;margin:0 0 28px}
h3{font:800 22px/26px var(--face);margin:0;display:inline-block;vertical-align:middle}
.board{display:grid;grid-template-columns:104px repeat(var(--n),minmax(0,1fr));gap:26px 22px;align-items:start}
.lab{font:400 12px/16px var(--text);color:var(--grey);padding-top:4px}
.cell{min-width:0;display:flex;flex-wrap:wrap;gap:10px;align-items:center}
.head{display:block}
.head p{margin:6px 0 0;color:var(--grey);font:400 13px/18px var(--text)}
.tag{display:inline-block;vertical-align:middle;margin-left:8px;padding:2px 8px;border-radius:999px;font:700 11px/16px var(--face);
  box-shadow:inset 0 0 0 1px var(--soft-3);color:var(--grey)}
.tag.pick{background:var(--ink);color:var(--page);box-shadow:none}
.wall{border-radius:22px;padding:11%;width:100%;box-sizing:border-box}
.big svg{width:100%;height:auto;max-width:220px;margin:0 auto}
.pair{display:flex;gap:8px;padding:10px;border-radius:14px}
.sz{display:flex;align-items:flex-end;gap:12px;padding:10px 12px;border-radius:14px}
.dock{max-width:100%;overflow:hidden;box-sizing:border-box}
.bars{display:grid;gap:4px;align-items:stretch}
.bar{display:flex;align-items:center;gap:10px;height:26px;padding:0 10px;border-radius:6px}
.bar b{font:400 12px/16px var(--text);margin-right:auto;opacity:.7}
.pill{display:block;width:14px;height:8px;border-radius:2px;background:currentColor;opacity:.32} .pill.w{width:30px}
.zoom{display:flex;justify-content:center;padding:16px;border-radius:6px;background:#E6E3DC;color:#161616}
.named{gap:12px;flex-wrap:nowrap} .wm{font:800 clamp(20px,2.4vw,30px)/36px var(--face);letter-spacing:-.01em}
.named svg{width:36px;height:36px}
.tools{display:grid;grid-template-columns:repeat(auto-fill,minmax(78px,1fr));gap:22px 6px;width:100%}
.tools figure{display:grid;grid-template-columns:24px 16px;gap:4px 12px;align-items:center;justify-content:start}
.tools figcaption{grid-column:1/-1}
.ink{background:var(--page);color:var(--ink);border-radius:16px;padding:22px 20px;width:100%;box-sizing:border-box}
.wins{align-items:stretch} .wins>*{flex:1 1 260px;min-width:0}
.win{background:var(--page);color:var(--ink);border-radius:12px;box-shadow:0 0 0 1px var(--soft-3);overflow:hidden}
.win>div{display:flex;align-items:center;gap:6px;padding:0 10px 0 12px;height:40px}
.win>div+div{box-shadow:inset 0 1px 0 var(--soft)}
.win b{font:700 13px/18px var(--face)} .win .top b{font-weight:800;font-size:15px;margin-left:2px}
.sp{flex:1} .btn{display:grid;place-items:center;width:28px;height:28px;border-radius:7px}
.txt{flex:1;display:grid;gap:5px;margin:0 8px 0 4px} .txt i{display:block;height:5px;border-radius:2px;background:var(--soft-3);width:92%}
.txt i.s{width:48%} .txt i.m{width:70%}
.plat{display:grid;gap:4px} .plat .taskbar,.plat .gnome{width:100%;box-sizing:border-box}
.dropped{display:flex;flex-wrap:wrap;align-items:center;gap:14px 28px;margin-top:40px;padding-top:22px;box-shadow:inset 0 1px 0 var(--soft)}
.dropped .lab{width:104px;padding:0} .dropped figure{display:flex;align-items:center;gap:12px}
.dropped svg{width:44px;height:44px} .dropped figcaption{font:400 13px/18px var(--text);color:var(--grey)}
.signs{gap:14px 0}
.signs figure{display:grid;gap:10px;justify-items:start;width:112px}
.signs figcaption{font:700 14px/18px var(--face);color:var(--ink)}
.states-wrap{max-width:420px;width:100%}
.states span{display:flex;justify-content:center;width:64px}
@media (max-width:760px){
  main{gap:56px}
  .board{grid-template-columns:repeat(min(var(--n),2),minmax(0,1fr));gap:18px 12px}
  .board[style*="--n:3"],.board[style*="--n:1"]{grid-template-columns:minmax(0,1fr)}
  .lab{grid-column:1/-1;padding-top:10px}
  .lab:empty{display:none}
  .cell[data-n]::before{content:attr(data-n);flex:0 0 100%;grid-column:1/-1;font:700 12px/16px var(--face);color:var(--ink)}
  .dock .nt:first-child{display:none}
  .signs figure{width:33.33%}
}
"""


def page():
    head = ('<title>OpenRamble Icons</title><meta name="claude:viewport-fit-sides" content="cover">'
            '<link rel="preconnect" href="https://fonts.googleapis.com">'
            '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Geologica:wght,CRSV@700..800,1&display=swap">'
            f'<style>{F.CSS}{CSS}</style>')
    body = ('<main><header><p class="kicker">openramble icons</p><h1>one mark, one hand</h1></header>'
            f'<section><h2>pick a mark</h2>{marks_board()}</section>'
            f'<section><h2>pick a hand for the tools</h2>{hands_board()}</section>'
            f'<section><h2>these stay</h2>{signs_board()}</section></main>')
    return head + body


def main():
    OUT.mkdir(exist_ok=True)
    html = page()
    (OUT / "icons.html").write_text(html)
    local = OUT / "icons-local.html"
    local.write_text('<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
                     '<style>body{margin:0}img{max-width:100%}</style></head><body>' + html + '</body></html>')
    jobs = [subprocess.Popen([str(HERE / "shot.sh"), str(local), str(OUT / "icons-wide.png"), "1280", "4300", "1"]),
            subprocess.Popen([str(HERE / "shot.sh"), str(local), str(OUT / "icons-phone.png"), "400", "11000", "1"])]
    for j in jobs:
        j.wait()
    print("page:", len(html) // 1024, "KB")


if __name__ == "__main__":
    main()
