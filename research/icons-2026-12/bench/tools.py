#!/usr/bin/env python3
"""Bench: the tools in each hand, at 16, 24 and 32 true pixels and enlarged, on page and on ink.

    python3 bench/tools.py && ./shot.sh bench/tools.html bench/tools.png 1500 1400 1
"""
import pathlib, sys, importlib
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import blockkit as BK
import linekit as LK

HERE = pathlib.Path(__file__).resolve().parent


def block_svg(key, px):
    fn = dict((k, fn) for k, n, fn, w in BK.TOOLS)[key]
    if px == 16 and key in BK.TOOLS16:
        return f'<svg viewBox="0 0 16 16" width="16" height="16" fill="currentColor">{BK.inner(BK.TOOLS16[key](), 16, 16, lambda t: "")}</svg>'
    return f'<svg viewBox="0 0 24 24" width="{px}" height="{px}" fill="currentColor">{BK.inner(fn(), 24, 24, lambda t: "")}</svg>'


def main(hands):
    keys = [k for k, *_ in BK.TOOLS]
    out = []
    for theme in ("light", "dark"):
        out.append(f'<section class="{theme}">')
        for name, fn in hands:
            out.append(f'<h3>{name}</h3><div class=grid>')
            for k in keys:
                out.append(f'<span class=cell><i class=big>{fn(k, 64)}</i><i class=sizes>{fn(k, 32)}{fn(k, 24)}{fn(k, 16)}</i></span>')
            out.append("</div>")
        out.append("</section>")
    html = f"""<!doctype html><meta charset=utf-8><title>tools bench</title>
<style>
body{{margin:0;font:600 12px/1.3 -apple-system,system-ui}}
section{{padding:20px 28px}} .light{{background:#FBFAF6;color:#161616}} .dark{{background:#161616;color:#FBFAF6}}
h3{{margin:6px 0 10px;font-size:13px}}
.grid{{display:grid;grid-template-columns:repeat(15,1fr);gap:18px 6px;margin-bottom:22px}}
.cell{{display:grid;justify-items:center;gap:8px}} .cell i{{display:flex;align-items:center;gap:5px}} svg{{display:block}}
</style>{''.join(out)}"""
    (HERE / "tools.html").write_text(html)


if __name__ == "__main__":
    import line as LINE
    importlib.reload(LINE)
    main([("block (shipped)", block_svg), ("line", lambda k, px: LK.svg(LINE.TOOLS[k](), px))])
