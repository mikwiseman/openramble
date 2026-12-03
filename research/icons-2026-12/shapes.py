"""Path helpers shared by every drawing in this folder. All return SVG path data."""
import math

PAGE, INK = "#FBFAF6", "#161616"
RED, BLUE, GREEN, YEL = "#E03A26", "#2456C8", "#2F8F5B", "#F4C21C"
DRED, DBLUE, DGREEN, DYEL = "#F0503A", "#4C7BEA", "#45AE74", "#F7CD3A"
RIM, DRIM = "#A82616", "#B5382A"


def f(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def squircle(x, y, w, h, R, xi=0.6):
    """Apple's continuous corner: radius R (22.37% of the side), smoothing xi."""
    p = min((1 + xi) * R, min(w, h) / 2)
    am = 90 * (1 - xi)
    arc = math.sin(math.radians(am / 2)) * R * math.sqrt(2)
    alpha = (90 - am) / 2
    p34 = R * math.tan(math.radians(alpha / 2))
    beta = 45 * xi
    c = p34 * math.cos(math.radians(beta))
    d = c * math.tan(math.radians(beta))
    b = (p - arc - c - d) / 3
    a = 2 * b
    F = f
    return (f"M{F(x + w - p)} {F(y)}"
            f"c{F(a)} 0 {F(a + b)} 0 {F(a + b + c)} {F(d)}a{F(R)} {F(R)} 0 0 1 {F(arc)} {F(arc)}c{F(d)} {F(c)} {F(d)} {F(b + c)} {F(d)} {F(a + b + c)}"
            f"L{F(x + w)} {F(y + h - p)}"
            f"c0 {F(a)} 0 {F(a + b)} {F(-d)} {F(a + b + c)}a{F(R)} {F(R)} 0 0 1 {F(-arc)} {F(arc)}c{F(-c)} {F(d)} {F(-(b + c))} {F(d)} {F(-(a + b + c))} {F(d)}"
            f"L{F(x + p)} {F(y + h)}"
            f"c{F(-a)} 0 {F(-(a + b))} 0 {F(-(a + b + c))} {F(-d)}a{F(R)} {F(R)} 0 0 1 {F(-arc)} {F(-arc)}c{F(-d)} {F(-c)} {F(-d)} {F(-(b + c))} {F(-d)} {F(-(a + b + c))}"
            f"L{F(x)} {F(y + p)}"
            f"c0 {F(-a)} 0 {F(-(a + b))} {F(d)} {F(-(a + b + c))}a{F(R)} {F(R)} 0 0 1 {F(arc)} {F(-arc)}c{F(c)} {F(-d)} {F(b + c)} {F(-d)} {F(a + b + c)} {F(-d)}Z")


def circle(cx, cy, r):
    return f"M{f(cx - r)} {f(cy)}a{f(r)} {f(r)} 0 1 0 {f(2 * r)} 0a{f(r)} {f(r)} 0 1 0 {f(-2 * r)} 0Z"


def rrect(x0, y0, x1, y1, r=0):
    r = max(0, min(r, (x1 - x0) / 2, (y1 - y0) / 2))
    if r < 0.01:
        return f"M{f(x0)} {f(y0)}H{f(x1)}V{f(y1)}H{f(x0)}Z"
    return (f"M{f(x0 + r)} {f(y0)}H{f(x1 - r)}A{f(r)} {f(r)} 0 0 1 {f(x1)} {f(y0 + r)}V{f(y1 - r)}"
            f"A{f(r)} {f(r)} 0 0 1 {f(x1 - r)} {f(y1)}H{f(x0 + r)}A{f(r)} {f(r)} 0 0 1 {f(x0)} {f(y1 - r)}"
            f"V{f(y0 + r)}A{f(r)} {f(r)} 0 0 1 {f(x0 + r)} {f(y0)}Z")


def _pt(cx, cy, r, a):
    a = math.radians(a)
    return cx + r * math.cos(a), cy + r * math.sin(a)


def sector(cx, cy, ro, ri, a0, a1):
    """Part of a ring (ri > 0) or of a disc (ri = 0), from angle a0 to a1 clockwise on screen (0 = right, 90 = down)."""
    big = 1 if (a1 - a0) > 180 else 0
    p0, p1 = _pt(cx, cy, ro, a0), _pt(cx, cy, ro, a1)
    if ri <= 0:
        return f"M{f(cx)} {f(cy)}L{f(p0[0])} {f(p0[1])}A{f(ro)} {f(ro)} 0 {big} 1 {f(p1[0])} {f(p1[1])}Z"
    q0, q1 = _pt(cx, cy, ri, a0), _pt(cx, cy, ri, a1)
    return (f"M{f(p0[0])} {f(p0[1])}A{f(ro)} {f(ro)} 0 {big} 1 {f(p1[0])} {f(p1[1])}"
            f"L{f(q1[0])} {f(q1[1])}A{f(ri)} {f(ri)} 0 {big} 0 {f(q0[0])} {f(q0[1])}Z")


def _arc(r, p, sweep):
    return f"A{f(r)} {f(r)} 0 0 {sweep} {f(p[0])} {f(p[1])}" if r > 0 else f"L{f(p[0])} {f(p[1])}"


def voice_half(cx, cy, R, a, p=0):
    """The part of a disc left of x = a, its two corners rounded by p."""
    dx = a - p - cx
    dy = math.sqrt(max(0.0, (R - p) ** 2 - dx * dx))
    q = R / (R - p)
    ct, cb = (cx + dx * q, cy - dy * q), (cx + dx * q, cy + dy * q)
    return f"M{f(a)} {f(cy + dy)}V{f(cy - dy)}" + _arc(p, ct, 0) + _arc(R, cb, 0) + _arc(p, (a, cy + dy), 0) + "Z"


def line_slice(cx, cy, R, a, y0, y1, p=0):
    """The part of a disc right of x = a and between y0 and y1, every corner rounded by p."""
    s = math.sqrt(max(0.0, R * R - (a - cx) ** 2))
    q = R / (R - p)
    on = lambda x, y: (cx + (x - cx) * q, cy + (y - cy) * q)
    if y0 <= cy - s:
        yc = cy - math.sqrt(max(0.0, (R - p) ** 2 - (a + p - cx) ** 2))
        d = f"M{f(a)} {f(yc)}" + _arc(p, on(a + p, yc), 1)
    else:
        xc = cx + math.sqrt(max(0.0, (R - p) ** 2 - (y0 + p - cy) ** 2))
        d = f"M{f(a)} {f(y0 + p)}" + _arc(p, (a + p, y0), 1) + f"H{f(xc)}" + _arc(p, on(xc, y0 + p), 1)
    if y1 >= cy + s:
        yc = cy + math.sqrt(max(0.0, (R - p) ** 2 - (a + p - cx) ** 2))
        return d + _arc(R, on(a + p, yc), 1) + _arc(p, (a, yc), 1) + "Z"
    xc = cx + math.sqrt(max(0.0, (R - p) ** 2 - (y1 - p - cy) ** 2))
    return d + _arc(R, on(xc, y1 - p), 1) + _arc(p, (xc, y1), 1) + f"H{f(a + p)}" + _arc(p, (a, y1 - p), 1) + "Z"


def clip_disc_rect(cx, cy, R, x0, y0, x1, y1, steps=180):
    """A disc cut to a box, as a polygon path (good enough for a bench; the chosen mark gets exact arcs)."""
    pts = [(cx + R * math.cos(2 * math.pi * k / steps), cy + R * math.sin(2 * math.pi * k / steps)) for k in range(steps)]

    def clip(poly, inside, cut):
        out = []
        for i in range(len(poly)):
            p, q = poly[i - 1], poly[i]
            if inside(q):
                if not inside(p):
                    out.append(cut(p, q))
                out.append(q)
            elif inside(p):
                out.append(cut(p, q))
        return out
    xcut = lambda v: (lambda p, q: (v, p[1] + (q[1] - p[1]) * (v - p[0]) / (q[0] - p[0])))
    ycut = lambda v: (lambda p, q: (p[0] + (q[0] - p[0]) * (v - p[1]) / (q[1] - p[1]), v))
    for inside, cut in ((lambda p: p[0] >= x0, xcut(x0)), (lambda p: p[0] <= x1, xcut(x1)),
                        (lambda p: p[1] >= y0, ycut(y0)), (lambda p: p[1] <= y1, ycut(y1))):
        pts = clip(pts, inside, cut)
        if not pts:
            return ""
    return "M" + "L".join(f"{f(x)} {f(y)}" for x, y in pts) + "Z"


def wave(x0, yc, r, s, n, first_up=True):
    """A thick line of n half rings, alternately above and below the line yc: centre-line radius r, thickness s.
    Starts with its left end at x0. Returns one path."""
    out = []
    for i in range(n):
        cx = x0 + s / 2 + r + i * 2 * r
        up = (i % 2 == 0) == first_up
        out.append(sector(cx, yc, r + s / 2, r - s / 2, 180, 360) if up else sector(cx, yc, r + s / 2, r - s / 2, 0, 180))
    return "".join(out)
