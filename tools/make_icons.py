#!/usr/bin/env python3
"""Generate PalNav's PNG art. Standard library only.

Every image is drawn with 4x4 supersampling, so edges are antialiased.
White parts are meant to be tinted in game (UMG multiplies the brush by
ColorAndOpacity); dark outlines stay dark under any tint.

Usage: make_icons.py <output dir>
"""
import math
import struct
import sys
import zlib
from pathlib import Path

SS = 4  # supersampling factor per axis


def write_png(path, w, h, pixels):
    """pixels: list of rows, each a list of (r, g, b, a) floats 0..1"""
    raw = bytearray()
    for row in pixels:
        raw.append(0)
        for r, g, b, a in row:
            raw += bytes(max(0, min(255, round(c * 255))) for c in (r, g, b, a))

    def chunk(kind, data):
        c = kind + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    Path(path).write_bytes(png)


_JOB = None   # (size, shade, ss) for forked workers


def _rows(span):
    size, shade, ss = _JOB
    return render_rows(size, shade, ss, *span)


def render(size, shade):
    """shade(x, y) -> (r, g, b, a), x/y in 0..1 (centre .5). Rows are split
    across every CPU core (fork: the shade functions need no pickling).
    Large images use less supersampling: their pixels are already small."""
    global _JOB
    ss = SS if size <= 512 else (3 if size <= 1024 else 2)
    if size < 128:
        return render_rows(size, shade, ss, 0, size)
    import multiprocessing as mp
    _JOB = (size, shade, ss)
    n = mp.cpu_count()
    step = max(1, size // (n * 4))
    spans = [(y, min(size, y + step)) for y in range(0, size, step)]
    with mp.get_context("fork").Pool(n) as pool:
        parts = pool.map(_rows, spans)
    return [row for part in parts for row in part]


def render_rows(size, shade, SS, y0, y1):
    rows = []
    n = SS * SS
    for py in range(y0, y1):
        row = []
        for px in range(size):
            ar = ag = ab = aa = 0.0
            for sy in range(SS):
                for sx in range(SS):
                    x = (px + (sx + 0.5) / SS) / size
                    y = (py + (sy + 0.5) / SS) / size
                    r, g, b, a = shade(x, y)
                    ar += r * a
                    ag += g * a
                    ab += b * a
                    aa += a
            if aa > 0:
                row.append((ar / aa, ag / aa, ab / aa, aa / n))
            else:
                row.append((0, 0, 0, 0))
        rows.append(row)
    return rows


def over(top, bottom):
    """composite two straight-alpha colours"""
    tr, tg, tb, ta = top
    br, bg, bb, ba = bottom
    a = ta + ba * (1 - ta)
    if a <= 0:
        return (0, 0, 0, 0)
    mix = lambda t, b: (t * ta + b * ba * (1 - ta)) / a
    return (mix(tr, br), mix(tg, bg), mix(tb, bb), a)


def lerp(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


# synthwave palette
PINK = (1.00, 0.18, 0.62)
PURPLE = (0.55, 0.22, 1.00)
CYAN = (0.10, 0.90, 1.00)
ORANGE = (1.00, 0.45, 0.20)
DARK = (0.03, 0.02, 0.08)


def gradient(t):
    """0..1 around the ring: pink -> purple -> cyan -> purple -> pink"""
    t = t % 1.0
    stops = [PINK, PURPLE, CYAN, PURPLE, PINK]
    f = t * 4
    i = int(f)
    return lerp(stops[i], stops[min(i + 1, 4)], f - i)


def ring(x, y):
    """round bezel: transparent centre, slim glowing gradient ring.
    Its inner edge (0.93 of the half-size) is the visible edge of the map
    and must cover the stair-step of the terrain strips (render.lua keeps
    every strip corner within 1.03 x the map radius, inside the band)."""
    dx, dy = x - 0.5, y - 0.5
    r = math.hypot(dx, dy) * 2  # 0 centre, 1 at the image edge
    ang = (math.atan2(dx, -dy) / (2 * math.pi)) % 1.0
    col = gradient(ang)
    inner, outer = 0.93, 0.968
    out = (0, 0, 0, 0)
    if r > outer:                       # soft outer glow
        g = max(0.0, 1 - (r - outer) / 0.032)
        out = (*col, 0.45 * g * g)
    if inner <= r <= outer:             # the band, with a bright core line
        t = (r - inner) / (outer - inner)
        core = math.exp(-((t - 0.5) ** 2) / 0.03)
        c = lerp(lerp(DARK, col, 0.9), (1, 1, 1), 0.3 * core)
        out = (*c, 1.0)
    if inner - 0.008 <= r < inner:      # hairline for contrast on bright terrain
        out = (*DARK, 0.85)
    if inner - 0.045 < r < inner - 0.008:  # faint inner glow
        g = 1 - (inner - 0.008 - r) / 0.037
        out = (*col, 0.18 * g * g)
    return out


def dot(x, y):
    """filled disc, white core (tinted in game), dark outline"""
    r = math.hypot(x - 0.5, y - 0.5) * 2
    if r <= 0.62:
        return (1, 1, 1, 1)
    if r <= 0.86:
        return (*DARK, 0.95)
    if r <= 1.0:
        return (*DARK, 0.35 * (1 - (r - 0.86) / 0.14))
    return (0, 0, 0, 0)


def disc(x, y):
    """plain antialiased disc, tinted in game: the round map's backdrop"""
    r = math.hypot(x - 0.5, y - 0.5) * 2
    return (1, 1, 1, 1) if r <= 0.93 else (0, 0, 0, 0)


def handle(x, y):
    """resize grip: dark disc with a white diagonal double arrow"""
    r = math.hypot(x - 0.5, y - 0.5) * 2
    if r > 1:
        return (0, 0, 0, 0)
    d = dist_seg(x, y, 0.3, 0.3, 0.7, 0.7)
    heads = min(
        dist_seg(x, y, 0.28, 0.28, 0.48, 0.28), dist_seg(x, y, 0.28, 0.28, 0.28, 0.48),
        dist_seg(x, y, 0.72, 0.72, 0.52, 0.72), dist_seg(x, y, 0.72, 0.72, 0.72, 0.52))
    if min(d, heads) < 0.05:
        return (1, 1, 1, 1)
    if r > 0.88:
        return (1, 1, 1, 1)
    return (*DARK, 0.85)


def badge(x, y):
    """backing disc for point-of-interest glyphs: dark fill, white rim"""
    r = math.hypot(x - 0.5, y - 0.5) * 2
    if r <= 0.80:
        return (*DARK, 0.82)
    if r <= 0.92:
        return (1, 1, 1, 1)
    if r <= 1.0:
        return (*DARK, 0.6)
    return (0, 0, 0, 0)


def inside_poly(px, py, pts):
    c = False
    j = len(pts) - 1
    for i in range(len(pts)):
        xi, yi = pts[i]
        xj, yj = pts[j]
        if (yi > py) != (yj > py) and px < (xj - xi) * (py - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c


def dist_seg(px, py, ax, ay, bx, by):
    vx, vy = bx - ax, by - ay
    t = max(0, min(1, ((px - ax) * vx + (py - ay) * vy) / (vx * vx + vy * vy)))
    return math.hypot(px - (ax + t * vx), py - (ay + t * vy))


ARROW = [(0.5, 0.08), (0.84, 0.86), (0.5, 0.68), (0.16, 0.86)]


def arrow(x, y):
    """player chevron pointing up: white fill, dark outline, soft shadow"""
    edge = min(dist_seg(x, y, *ARROW[i], *ARROW[(i + 1) % 4]) for i in range(4))
    if inside_poly(x, y, ARROW):
        return (1, 1, 1, 1) if edge > 0.045 else (*DARK, 1)
    if edge < 0.045:
        return (*DARK, 1)
    if edge < 0.11:
        return (*DARK, 0.45 * (1 - (edge - 0.045) / 0.065))
    return (0, 0, 0, 0)


def glyph(inside, edge):
    """white shape, dark outline, soft shadow; edge = distance to the outline"""
    if inside:
        return (1, 1, 1, 1) if edge > 0.05 else (*DARK, 1)
    if edge < 0.05:
        return (*DARK, 1)
    if edge < 0.11:
        return (*DARK, 0.45 * (1 - (edge - 0.05) / 0.06))
    return (0, 0, 0, 0)


def poly_glyph(pts):
    def f(x, y):
        edge = min(dist_seg(x, y, *pts[i], *pts[(i + 1) % len(pts)]) for i in range(len(pts)))
        return glyph(inside_poly(x, y, pts), edge)
    return f


def pin(x, y):
    """map pin: round head on a point, with a hole"""
    cx, cy, rr = 0.5, 0.38, 0.27
    d = math.hypot(x - cx, y - cy)
    tri = [(0.27, 0.48), (0.73, 0.48), (0.5, 0.93)]
    in_c, in_t = d <= rr, inside_poly(x, y, tri)
    hole = d <= 0.10
    tri_edge = min(dist_seg(x, y, *tri[i], *tri[(i + 1) % 3]) for i in (1, 2))
    if hole:
        return (*DARK, 1) if d > 0.07 else (*DARK, 0.9)
    if in_c or in_t:
        e = min(abs(d - rr) if not in_t else 1, tri_edge if not in_c else 1, abs(d - 0.10))
        return glyph(True, e)
    e = min(abs(d - rr), tri_edge)
    return glyph(False, e)


FLAG_POLE = [(0.18, 0.08), (0.34, 0.08), (0.34, 0.92), (0.18, 0.92)]
FLAG_CLOTH = [(0.30, 0.10), (0.86, 0.26), (0.30, 0.56)]


def flag(x, y):
    """guild flag: pole and pennant"""
    shapes = [FLAG_POLE, FLAG_CLOTH]
    ins = any(inside_poly(x, y, sh) for sh in shapes)
    edge = min(dist_seg(x, y, *sh[i], *sh[(i + 1) % len(sh)])
               for sh in shapes for i in range(len(sh)))
    if ins and inside_poly(x, y, FLAG_CLOTH) and x > 0.36:
        # the seam between pole and cloth is not an outline
        edge = min(dist_seg(x, y, *FLAG_CLOTH[i], *FLAG_CLOTH[(i + 1) % 3]) for i in (0, 1))
    return glyph(ins, edge)


def star_pts():
    pts = []
    for i in range(10):
        a = math.pi / 2 + i * math.pi / 5
        r = 0.44 if i % 2 == 0 else 0.19
        pts.append((0.5 + r * math.cos(a), 0.53 - r * math.sin(a)))
    return pts


star = poly_glyph(star_pts())
diamond = poly_glyph([(0.5, 0.08), (0.88, 0.5), (0.5, 0.92), (0.12, 0.5)])


def cross(x, y):
    """X: death chest"""
    d = min(dist_seg(x, y, 0.22, 0.22, 0.78, 0.78), dist_seg(x, y, 0.78, 0.22, 0.22, 0.78))
    w = 0.12
    return glyph(d <= w, abs(d - w))


def excl(x, y):
    """exclamation mark: tracked quest"""
    bar = dist_seg(x, y, 0.5, 0.14, 0.5, 0.60)
    dotd = math.hypot(x - 0.5, y - 0.82)
    w, rd = 0.10, 0.09
    ins = bar <= w or dotd <= rd
    return glyph(ins, min(abs(bar - w), abs(dotd - rd)))


def cone(x, y):
    """view cone from the centre, pointing up, 80 degrees wide, fading out"""
    dx, dy = x - 0.5, y - 0.5
    r = math.hypot(dx, dy) * 2
    if r > 1 or r < 0.02:
        return (0, 0, 0, 0)
    ang = abs(math.degrees(math.atan2(dx, -dy)))
    half = 40
    if ang > half:
        return (0, 0, 0, 0)
    side = 1 - max(0, (ang - (half - 8)) / 8)
    fade = (1 - r) ** 1.4
    return (1, 1, 1, 0.55 * fade * side)


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "icons")
    out.mkdir(parents=True, exist_ok=True)
    # Every image comes in several resolutions, named name@SIZE.png. The
    # mod picks, per image, the smallest one that is at least as large as
    # it is drawn on screen in real pixels (map size x DPI scale), so
    # nothing is ever stretched up, at any size, zoom or resolution.
    GLYPH = (64, 128, 256)
    BIG = (512, 1024, 2048)
    jobs = [
        ("ring", BIG, ring),
        ("disc", BIG, disc),
        ("cone", (256, 512, 1024), cone),
        ("arrow", GLYPH, arrow),
        ("dot", GLYPH, dot),
        ("badge", GLYPH, badge),
        ("handle", GLYPH, handle),
        ("pin", GLYPH, pin),
        ("flag", GLYPH, flag),
        ("star", GLYPH, star),
        ("diamond", GLYPH, diamond),
        ("cross", GLYPH, cross),
        ("excl", GLYPH, excl),
    ]
    for old in out.glob("*.png"):
        old.unlink()
    for name, sizes, fn in jobs:
        for size in sizes:
            path = out / f"{name}@{size}.png"
            write_png(path, size, size, render(size, fn))
            print("wrote", path)
    # the package thumbnail sits next to Info.json, one level up
    global SS
    SS = 2
    write_png(out.parent / "thumbnail.png", 256, 256, render(256, thumbnail))
    print("wrote", out.parent / "thumbnail.png")



def thumbnail(x, y):
    """Workshop thumbnail: the bezel and arrow over a synthwave sky"""
    sky = lerp((0.10, 0.02, 0.20), (0.45, 0.05, 0.35), y)
    base = (*sky, 1.0)
    # sun stripes low in the frame
    sx, sy = x - 0.5, y - 0.78
    if math.hypot(sx, sy) < 0.28 and y < 0.86 and int(y * 60) % 3 != 0:
        base = (*lerp(ORANGE, PINK, (y - 0.5) / 0.36), 1.0)
    # perspective grid floor
    if y > 0.82:
        gy = (y - 0.82) / 0.18
        lines = abs(((x - 0.5) / max(gy, 0.05) * 4) % 1 - 0.5) < 0.04 or int(gy * gy * 30) != int((gy + 0.004) ** 2 * 30)
        base = (*lerp((0.05, 0.0, 0.12), CYAN, 0.8 if lines else 0.0), 1.0)
    # minimap in the middle
    mx, my = (x - 0.5) / 0.7 + 0.5, (y - 0.42) / 0.7 + 0.5
    if 0 <= mx <= 1 and 0 <= my <= 1:
        r = math.hypot(mx - 0.5, my - 0.5) * 2
        if r < 0.93:
            base = over((*DARK, 0.85), base)
        base = over(ring(mx, my), base)
        ax, ay = (mx - 0.5) / 0.22 + 0.5, (my - 0.5) / 0.22 + 0.5
        if 0 <= ax <= 1 and 0 <= ay <= 1:
            a = arrow(ax, ay)
            if a[3] > 0:
                c = (CYAN if a[0] > 0.5 else a[:3])
                base = over((*c, a[3]), base)
    return base



if __name__ == "__main__":
    main()
