import sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
import family as F
rows = ""
for hand, name in F.HANDS:
    for px in (16, 24):
        rows += f'<div class="r"><b>{name} {px}</b>' + "".join(f'<span>{F.tool(hand, k, px)}</span>' for k in F.TOOL_KEYS) + '</div>'
html = ('<!doctype html><meta charset="utf-8"><style>body{margin:0;font:11px system-ui}'
        '.p{padding:10px;background:#FBFAF6;color:#161616}.d{padding:10px;background:#161616;color:#FBFAF6}'
        '.r{display:flex;align-items:center;gap:8px;height:34px}.r b{width:110px;font-weight:400;opacity:.6}.r span{width:24px;height:24px;display:grid;place-items:center}</style>'
        f'<div class="p">{rows}</div><div class="d">{rows}</div>')
pathlib.Path(__file__).with_name("hands3.html").write_text(html)
