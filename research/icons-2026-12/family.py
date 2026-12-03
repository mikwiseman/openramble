"""One family = one mark and one hand. This file draws every part of a family as html, for the critics' sheets and
for the options page alike."""
import blockkit as BK
import block2 as B2
import linekit as LK
import line as LINE
import marks as M
from shapes import PAGE, INK, RED, DRED

TOOL_KEYS = [k for k, *_ in BK.TOOLS]
TOOL_NAMES = {k: n for k, n, *_ in BK.TOOLS}
SIGN_KEYS = [k for k, *_ in BK.SIGNS]
SIGN_NAMES = {k: n for k, n, _ in BK.SIGNS}
HANDS = [("block", "block"), ("block2", "block, redrawn"), ("line", "line")]


# ------------------------------------------------------------------ tools and signs
def tool(hand, key, px):
    if hand == "line":
        return LK.svg(LINE.TOOLS[key](), px)
    kit = B2 if hand == "block2" else BK
    fn = dict((k, fn) for k, n, fn, w in kit.TOOLS)[key]
    if px <= 16 and key in kit.TOOLS16:
        return f'<svg viewBox="0 0 16 16" width="{px}" height="{px}" fill="currentColor" aria-hidden="true">{BK.inner(kit.TOOLS16[key](), 16, 16, lambda t: "")}</svg>'
    return f'<svg viewBox="0 0 24 24" width="{px}" height="{px}" fill="currentColor" aria-hidden="true">{BK.inner(fn(), 24, 24, lambda t: "")}</svg>'


def sign(key, px, mono=False):
    """a sign px tall; the wide ones (listening, writing) are a quarter wider"""
    small = px <= 16
    W = (20 if small else 30) if key in BK.WIDE else (16 if small else 24)
    H = 16 if small else 24
    ops = BK.sign(key, not mono, small)
    paint = (lambda t: "") if mono else (lambda t: "" if t == "ink" else f'style="fill:var({BK.TOKEN[t]})"')
    return (f'<svg viewBox="0 0 {W} {H}" width="{px * W / H:g}" height="{px}" fill="currentColor" aria-hidden="true">'
            f'{BK.inner(ops, W, H, paint)}</svg>')


# ------------------------------------------------------------------ parts of a sheet
def part_icon(mark):
    looks = "".join(
        f'<figure class="lk {"wl" if "light" in look or look == "default" else "wd"}">{M.icon(mark, 76, look)}<figcaption>{look}</figcaption></figure>'
        for look in ("default", "dark", "clear light", "clear dark", "tinted light", "tinted dark"))
    sizes = "".join(f'<span class="sz {cls}">{M.icon(mark, 60, look)}{M.icon(mark, 29, look)}{M.icon(mark, 16, look)}</span>'
                    for cls, look in (("wl", "default"), ("wd", "dark")))
    return (f'<div class="p-icon"><div class="hero">{M.icon(mark, 220, cls="shadow")}</div>'
            f'<div class="looks">{looks}</div><div class="sizes">{sizes}</div></div>')


def _neutral(px, tone):
    return f'<i class="nt" style="width:{px}px;height:{px}px;background:{tone}"></i>'


def part_platforms(mark):
    mac = (f'<div class="dock">{_neutral(52, "#C9D3DC")}{_neutral(52, "#B9C7B4")}'
           f'<span class="mac">{M.icon(mark, 52)}</span>{_neutral(52, "#D9C7B8")}{_neutral(52, "#BFC0CC")}</div>')
    phone = (f'<div class="home">{_neutral(60, "#C9D3DC")}{M.icon(mark, 60)}{_neutral(60, "#D9C7B8")}{_neutral(60, "#B9C7B4")}</div>')
    win = "".join(
        f'<div class="taskbar {t}"><i class="wb"></i>{_neutral(24, "#8AA0B8")}{M.icon(mark, 24)}{_neutral(24, "#B8A08A")}'
        f'<span class="tray">{M.glyph(mark, "ready", "tray", INK if t == "l" else PAGE)}<i class="clock"></i></span></div>'
        for t in ("l", "d"))
    gnome = (f'<div class="gnome"><div class="topbar"><i class="act"></i><span class="tray">{M.glyph(mark, "ready", "tray", "#fff")}<i class="clock"></i></span></div>'
             f'<div class="dash">{_neutral(48, "#8AA0B8")}{M.icon(mark, 48)}{_neutral(48, "#B8A08A")}</div></div>')
    return (f'<div class="p-plat"><figure>{phone}<figcaption>iPhone</figcaption></figure><figure>{mac}<figcaption>Mac</figcaption></figure>'
            f'<figure>{win}<figcaption>Windows</figcaption></figure><figure>{gnome}<figcaption>Linux</figcaption></figure></div>')


def part_menubar(mark):
    def bar(cls, kind, fg, dark, coloured, label):
        cells = "".join(f'<span>{M.glyph(mark, s, kind, fg, coloured, dark)}</span>' for s in M.STATES)
        return f'<div class="mb {cls}"><b>{label}</b>{cells}</div>'
    zoom = "".join(f'<span>{M.glyph(mark, s, "mac", INK, True, False, 56)}</span>' for s in M.STATES)
    heads = "".join(f"<span>{s if s != 'needs' else 'needs you'}</span>" for s in M.STATES)
    return (f'<div class="p-mb"><div class="mb head"><b></b>{heads}</div>'
            + bar("macl", "mac", INK, False, True, "Mac") + bar("macd", "mac", PAGE, True, True, "Mac, dark")
            + bar("winl", "tray", INK, False, True, "Windows") + bar("wind", "tray", PAGE, True, True, "Windows, dark")
            + bar("gn", "tray", "#fff", True, False, "Linux")
            + f'<div class="mb zoom"><b>enlarged</b>{zoom}</div></div>')


def part_signs():
    big = "".join(f'<figure>{sign(k, 44)}<figcaption>{SIGN_NAMES[k]}</figcaption></figure>' for k in SIGN_KEYS)
    small = "".join(sign(k, 24) for k in SIGN_KEYS) + "<i class=sep></i>" + "".join(sign(k, 16) for k in SIGN_KEYS)
    mono = "".join(sign(k, 24, True) for k in SIGN_KEYS) + "<i class=sep></i>" + "".join(sign(k, 16, True) for k in SIGN_KEYS)
    return f'<div class="p-signs"><div class="big">{big}</div><div class="row">{small}</div><div class="row">{mono}</div></div>'


def part_tools(hand, names=True):
    cells = "".join(
        f'<figure>{tool(hand, k, 24)}{tool(hand, k, 16)}' + (f'<figcaption>{TOOL_NAMES[k]}</figcaption>' if names else "") + '</figure>'
        for k in TOOL_KEYS)
    return f'<div class="p-tools">{cells}</div>'


def part_bare(mark, dark=False):
    pal = {"voice": DRED, "words": PAGE} if dark else {"voice": RED, "words": INK}
    return (f'<div class="p-bare">{M.bare(mark, 40, pal=pal)}<b class="wm">openramble</b>'
            f'<i class=sep></i>{M.bare(mark, 24, "currentColor")}{M.bare(mark, 16, "currentColor")}</div>')


CSS = """
:root{--page:#FBFAF6;--ink:#161616;--grey:#615F59;--soft:#E9E5DA;--soft-3:#D0CABC;--red:#E03A26;--blue:#2456C8;--green:#2F8F5B;--yellow:#F4C21C;--yellow-edge:#161616;--on-yellow:#161616;
  --face:'Geologica',system-ui,sans-serif;--text:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,sans-serif}
.dark{--page:#161616;--ink:#FBFAF6;--grey:#A5A29A;--soft:#302F2B;--soft-3:#474641;--red:#F0503A;--blue:#4C7BEA;--green:#45AE74;--yellow:#F7CD3A;--yellow-edge:#F7CD3A}
svg{display:block;flex:none}
figure{margin:0} figcaption{font:400 12px/16px var(--text);color:var(--grey)}
.p-icon{display:grid;grid-template-columns:auto 1fr;gap:20px 32px;align-items:center}
.p-icon .hero{grid-row:span 2;padding:28px;border-radius:28px;background:linear-gradient(160deg,#EEEAE0,#DDD6C6)}
.shadow{filter:drop-shadow(0 10px 18px rgba(40,30,10,.18))}
.looks{display:grid;grid-template-columns:repeat(6,auto);gap:10px;justify-content:start}
.lk{display:grid;gap:6px;justify-items:center;padding:14px 12px 8px;border-radius:16px}
.wl{background:linear-gradient(150deg,#E9D8C4,#B9CBD8 60%,#D8C7DE)} .wd{background:linear-gradient(150deg,#3A2B3F,#1D2A3A 60%,#402A22)}
.wd figcaption{color:#CFCBC2} .wl figcaption{color:#3B3935}
.sizes{display:flex;gap:10px}
.sz{display:flex;align-items:flex-end;gap:14px;padding:12px 16px;border-radius:14px}
.nt{display:block;border-radius:22.37%;flex:none}
.p-plat{display:flex;flex-wrap:wrap;gap:16px 28px;align-items:flex-end}
.p-plat figure{display:grid;gap:8px}
.home{display:flex;gap:18px;padding:16px 18px;border-radius:22px;background:linear-gradient(150deg,#E9D8C4,#B9CBD8 60%,#D8C7DE)}
.dock{display:flex;gap:8px;padding:8px 10px;border-radius:20px;background:rgba(255,255,255,.55);box-shadow:inset 0 0 0 1px rgba(255,255,255,.8),0 0 0 1px rgba(0,0,0,.08);background-color:#D9DDE0}
.dock .mac svg{filter:drop-shadow(0 1px 2px rgba(0,0,0,.3))}
.dock .nt,.dock .mac{display:block}
.taskbar{display:flex;align-items:center;gap:10px;height:40px;padding:0 12px;width:290px;box-sizing:border-box}
.taskbar.l{background:#EEF1F5;color:#161616} .taskbar.d{background:#202124;color:#FBFAF6}
.taskbar .nt{border-radius:5px} .wb{width:18px;height:18px;border-radius:3px;background:#3B82D6;flex:none}
.tray{margin-left:auto;display:flex;align-items:center;gap:10px} .clock{width:34px;height:8px;border-radius:2px;background:currentColor;opacity:.55}
.gnome{display:grid;gap:8px;width:230px}
.topbar{display:flex;align-items:center;height:24px;padding:0 10px;background:#000;color:#fff;border-radius:6px 6px 0 0}
.act{width:44px;height:8px;border-radius:4px;background:#fff;opacity:.8}
.dash{display:flex;gap:10px;justify-content:center;padding:8px;border-radius:18px;background:#3B3B3F} .dash .nt{border-radius:22.37%}
.p-mb{display:grid;gap:4px;justify-content:start}
.mb{display:grid;grid-template-columns:108px repeat(4,78px);align-items:center;height:26px;border-radius:6px;padding:0 4px 0 10px}
.mb b{font:400 12px/16px var(--text)} .mb span{display:flex;justify-content:center;align-items:center}
.mb.head{height:20px} .mb.head span{font:400 12px/16px var(--text);color:var(--grey)}
.macl{background:#E6E3DC;color:#161616} .macd{background:#2B2A2D;color:#FBFAF6}
.winl{background:#EEF1F5;color:#161616} .wind{background:#202124;color:#FBFAF6} .gn{background:#000;color:#fff}
.mb.zoom{height:auto;padding:14px 4px 14px 10px;background:#E6E3DC;color:#161616;margin-top:8px;grid-template-columns:108px repeat(4,96px)}
.p-signs{display:grid;gap:22px}
.p-signs .big{display:grid;grid-template-columns:repeat(6,112px);align-items:end}
.p-signs .big figure{display:grid;gap:10px;justify-items:start}
.p-signs .big figcaption{font:700 14px/18px var(--face);color:var(--ink)}
.p-signs .row{display:flex;align-items:center;gap:18px} .sep{display:block;width:1px;height:24px;background:var(--soft-3);margin:0 10px}
.p-tools{display:grid;grid-template-columns:repeat(10,minmax(0,1fr));gap:26px 8px}
.p-tools figure{display:grid;grid-template-columns:24px 16px;gap:4px 12px;align-items:center;justify-content:start}
.p-tools figcaption{grid-column:1/-1}
.p-bare{display:flex;align-items:center;gap:14px} .wm{font:800 34px/40px var(--face);letter-spacing:-.01em}
"""
