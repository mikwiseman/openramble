#!/usr/bin/env python3
"""Bench: the block hand today against the redrawn one. Every tool: the 24 drawing and the 16 drawing enlarged,
then 32, 24 and 16 true pixels. Photograph at 1x; enlarge by point to read the pixels."""
import pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import blockkit as BK, block2 as B2

def svg(mod, key, px):
    fn = dict((k, fn) for k, n, fn, w in mod.TOOLS)[key]
    if px <= 16 and key in mod.TOOLS16:
        return f'<svg viewBox="0 0 16 16" width="{px}" height="{px}" fill="currentColor">{BK.inner(mod.TOOLS16[key](), 16, 16, lambda t: "")}</svg>'
    return f'<svg viewBox="0 0 24 24" width="{px}" height="{px}" fill="currentColor">{BK.inner(fn(), 24, 24, lambda t: "")}</svg>'

def big16(mod, key):
    if key in mod.TOOLS16:
        return f'<svg viewBox="0 0 16 16" width="64" height="64" fill="currentColor">{BK.inner(mod.TOOLS16[key](), 16, 16, lambda t: "")}</svg>'
    return svg(mod, key, 64)

keys = [k for k, *_ in BK.TOOLS]
def sheet(theme):
    out = f'<section class="{theme}">'
    for k in keys:
        out += (f'<div class=c><b>{k}</b>'
                f'<span>{svg(BK, k, 72)}{big16(BK, k)}{svg(BK, k, 32)}{svg(BK, k, 24)}{svg(BK, k, 16)}</span>'
                f'<span>{svg(B2, k, 72)}{big16(B2, k)}{svg(B2, k, 32)}{svg(B2, k, 24)}{svg(B2, k, 16)}</span></div>')
    return out + "</section>"

def strip(theme):   # true size only, in rows, for reading pixels
    out = f'<section class="strip {theme}">'
    for mod in (BK, B2):
        out += "<div>" + "".join(svg(mod, k, 16) for k in keys) + "</div><div>" + "".join(svg(mod, k, 24) for k in keys) + "</div>"
    return out + "</section>"

CSS = """body{margin:0;font:600 12px/1.3 -apple-system,system-ui} section{padding:14px 20px;display:grid;grid-template-columns:repeat(5,1fr);gap:14px 18px}
.l{background:#FBFAF6;color:#161616} .d{background:#161616;color:#FBFAF6}
.c{display:grid;gap:5px} .c span{display:flex;gap:8px;align-items:flex-end} svg{display:block;flex:none}
.strip{display:block;padding:6px} .strip div{display:flex;gap:4px;margin:4px 0}"""
here = pathlib.Path(__file__).parent
(here / "block2.html").write_text(f"<!doctype html><meta charset=utf-8><style>{CSS}</style>{sheet('l')}")
(here / "block2-strip.html").write_text(f"<!doctype html><meta charset=utf-8><style>{CSS}</style>{strip('l')}{strip('d')}")
