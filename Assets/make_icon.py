#!/usr/bin/env python3
"""Procedural Picky app-icon candidates (Pillow + numpy, no external images).

    python3 Assets/make_icon.py            # candidates + size previews + contact sheet
    python3 Assets/make_icon.py --install forked-cursor   # master PNG + AppIcon.icns

Geometry is authored on the 1024 pt macOS canvas and rendered at 4x, then
downsampled with Lanczos, so every edge is antialiased.
"""
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SS = 4                      # supersampling factor
N = 1024 * SS
HERE = Path(__file__).resolve().parent
OUT = HERE / "candidates"

# --- Big Sur grid ---------------------------------------------------------
BODY = 824                  # squircle side (pt)
MARGIN = (1024 - BODY) // 2  # 100 pt transparent margin
SQUIRCLE_N = 5.0            # superellipse exponent ~ Apple continuous corner
GLYPH_BOX = 660             # glyph fits in a centred 660 pt box (82 pt inset in the body)

# --- palette (lit from above: light cyan top -> royal blue bottom) --------
TOP = (56, 198, 244)        # #38C6F4
BOTTOM = (31, 91, 232)      # #1F5BE8
WHITE = (255, 255, 255)
NAVY = (10, 36, 104)        # #0A2468  glyph shadow / dark cursor
DIM = 0.5                   # opacity of the "not chosen" option


def s(v):
    """pt -> supersampled px."""
    return v * SS


def pts(seq):
    return [(s(x), s(y)) for x, y in seq]


def new_mask():
    return Image.new("L", (N, N), 0)


def squircle_mask():
    half = s(BODY) / 2
    c = (N - 1) / 2
    y, x = np.ogrid[:N, :N]
    v = np.abs((x - c) / half) ** SQUIRCLE_N + np.abs((y - c) / half) ** SQUIRCLE_N
    return Image.fromarray(((v <= 1.0) * 255).astype(np.uint8), "L")


def gradient():
    t = np.linspace(0, 1, N)[:, None]
    t = np.clip((t * 1024 - MARGIN) / BODY, 0, 1)
    rgb = [(a + (b - a) * t) * np.ones((1, N)) for a, b in zip(TOP, BOTTOM)]
    return Image.fromarray(np.dstack(rgb).astype(np.uint8), "RGB")


def rounded(mask, r_pt):
    """Round every corner of a filled mask by ~r_pt (blur + threshold)."""
    if r_pt <= 0:
        return mask
    m = mask.filter(ImageFilter.GaussianBlur(s(r_pt)))
    return m.point(lambda v: 255 if v >= 128 else 0)


def dilate(mask, r_pt):
    """Grow a mask by ~r_pt with round corners (blur + low threshold)."""
    m = mask.filter(ImageFilter.GaussianBlur(s(r_pt) / 2))
    return m.point(lambda v: 255 if v >= 8 else 0)


def polygon(points, r_pt=0):
    m = new_mask()
    ImageDraw.Draw(m).polygon(pts(points), fill=255)
    return rounded(m, r_pt)


def stroke(points, width_pt):
    """Round-capped, round-joined polyline."""
    m = new_mask()
    d = ImageDraw.Draw(m)
    p = pts(points)
    w = s(width_pt)
    d.line(p, fill=255, width=int(w), joint="curve")
    for x, y in p:  # round caps and joins at every vertex (no banding on curves)
        d.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=255)
    return m


def rrect(box, r_pt):
    m = new_mask()
    ImageDraw.Draw(m).rounded_rectangle([s(v) for v in box], radius=s(r_pt), fill=255)
    return m


def circle(cx, cy, r):
    m = new_mask()
    ImageDraw.Draw(m).ellipse((s(cx - r), s(cy - r), s(cx + r), s(cy + r)), fill=255)
    return m


def union(*masks):
    out = masks[0]
    for m in masks[1:]:
        out = Image.fromarray(np.maximum(np.asarray(out), np.asarray(m)), "L")
    return out


def subtract(a, b):
    return Image.fromarray(np.clip(np.asarray(a).astype(int) - np.asarray(b), 0, 255).astype(np.uint8), "L")


def center(*masks, fit=None):
    """Translate (and optionally scale to fit a fit x fit pt box) masks
    together so their joint bounding box is centred on the canvas."""
    x0, y0, x1, y1 = union(*masks).getbbox()
    k = min(1.0, s(fit) / max(x1 - x0, y1 - y0)) if fit else 1.0
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    # output pixel p samples input at c + (p - N/2) / k
    m = (1 / k, 0, cx - N / 2 / k, 0, 1 / k, cy - N / 2 / k)
    return tuple(mk.transform(mk.size, Image.AFFINE, m, resample=Image.BILINEAR) for mk in masks)


def scale(mask, k):
    return mask.point(lambda v: int(v * k))


def xform(points, origin, unit, angle_deg=0.0):
    """Place unit-space points: rotate about (0,0), scale, translate."""
    a = math.radians(angle_deg)
    ca, sa = math.cos(a), math.sin(a)
    ox, oy = origin
    return [(ox + unit * (x * ca - y * sa), oy + unit * (x * sa + y * ca)) for x, y in points]


# Classic macOS pointer, tip at (0,0); chunkier tail than the system cursor
# so it survives at 16 px. Units: tip-to-tail ~19.
CURSOR = [(0, 0), (0, 16.2), (4.1, 12.4), (6.7, 18.6), (10.0, 17.2), (7.4, 11.2), (12.3, 11.2)]
CURSOR_HEAD = [(0, 0), (0, 16.2), (4.1, 12.4), (7.4, 11.2), (12.3, 11.2)]  # tail drawn as a stroke
# Right-pointing chevron, apex at (0,0), arms 1 unit long, centreline stroke.
CHEVRON_NARROW = [(-0.77, -0.64), (0, 0), (-0.77, 0.64)]


def compose(layers, shadow_from=None):
    """layers: [(mask, rgb, opacity)] drawn in order on the gradient squircle."""
    body = squircle_mask()
    art = gradient().convert("RGBA")
    if shadow_from is not None:  # soft navy glyph shadow, 10 pt down
        sh = shadow_from.filter(ImageFilter.GaussianBlur(s(14)))
        sh = sh.transform(sh.size, Image.AFFINE, (1, 0, 0, 0, 1, -s(10)))
        art.alpha_composite(Image.merge("RGBA", (*Image.new("RGB", art.size, NAVY).split(), scale(sh, 0.30))))
    for mask, rgb, op in layers:
        layer = Image.new("RGB", art.size, rgb)
        art.alpha_composite(Image.merge("RGBA", (*layer.split(), scale(mask, op))))
    art.putalpha(body)

    # whole-icon drop shadow: black 30%, 12 pt blur, 10 pt down
    canvas = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    drop = body.filter(ImageFilter.GaussianBlur(s(12)))
    drop = drop.transform(drop.size, Image.AFFINE, (1, 0, 0, 0, 1, -s(10)))
    canvas.alpha_composite(Image.merge("RGBA", (*Image.new("RGB", (N, N), (0, 0, 0)).split(), scale(drop, 0.30))))
    canvas.alpha_composite(art)
    return canvas.resize((1024, 1024), Image.LANCZOS)


# --- candidates -----------------------------------------------------------

def forked_cursor():
    """A. One link (dot) travels up a path that forks: the chosen exit is the
    pointer itself, the other exit is a dimmed arrow."""
    unit = 23.5                                     # cursor scale (pt per unit)
    tip = (300, 200)
    W = 3.51 * unit                                 # path width == cursor tail width (82 pt)
    t0 = (5.75, 11.8)                               # tail centreline start (cursor units)
    tdir = (2.6 / math.hypot(2.6, 6.1), 6.1 / math.hypot(2.6, 6.1))
    tail_start = (tip[0] + t0[0] * unit, tip[1] + t0[1] * unit)
    fork = (tail_start[0] + 250 * tdir[0], tail_start[1] + 250 * tdir[1])
    origin = (fork[0], fork[1] + 150)               # the link
    cursor = polygon(xform(CURSOR_HEAD, tip, unit), r_pt=3)
    solid = union(cursor,
                  stroke([tail_start, fork, origin], W),
                  circle(*origin, 72))
    # unchosen exit: 40 deg right of vertical, ending in an arrowhead
    a = math.radians(40)
    d = (math.sin(a), -math.cos(a))
    end = (fork[0] + 300 * d[0], fork[1] + 300 * d[1])
    n = (-d[1], d[0])
    head = [(end[0] + 100 * d[0], end[1] + 100 * d[1]),
            (end[0] - 44 * d[0] + 96 * n[0], end[1] - 44 * d[1] + 96 * n[1]),
            (end[0] - 44 * d[0] - 96 * n[0], end[1] - 44 * d[1] - 96 * n[1])]
    dim = union(stroke([fork, end], W), polygon(head, r_pt=3))
    dim = subtract(dim, solid)
    solid, dim = center(solid, dim, fit=GLYPH_BOX)
    return compose([(dim, WHITE, DIM), (solid, WHITE, 1.0)], shadow_from=solid)


def window_pair():
    """B. Two overlapping rounded windows; a pointer picks the front one."""
    back = rrect((214, 236, 674, 590), 64)
    front_box = (330, 382, 810, 760)
    front = rrect(front_box, 64)
    bar = subtract(front, rrect((front_box[0], front_box[1] + 96, front_box[2], front_box[3]), 0))
    back_visible = subtract(back, front)
    cursor_pts = xform(CURSOR, (548, 500), 17.5)
    cur = polygon(cursor_pts, r_pt=5)
    outline = dilate(cur, 13)
    return compose([
        (back_visible, WHITE, DIM),
        (front, WHITE, 1.0),
        (bar, (178, 214, 250), 1.0),
        (outline, WHITE, 1.0),
        (cur, NAVY, 1.0),
    ], shadow_from=union(front, scale(back, 0.5)))


def split_chevron():
    """C. The old cursor + double chevron, but the chevron fans into two
    directions; the pointer sits at the origin of the fan."""
    cur = polygon(xform(CURSOR, (220, 318), 21.0), r_pt=3)
    W = 84
    up = stroke(xform(CHEVRON_NARROW, (800, 330), 170, angle_deg=-22), W)
    down = stroke(xform(CHEVRON_NARROW, (800, 694), 170, angle_deg=22), W)
    solid, down = center(union(cur, up), down, fit=GLYPH_BOX)
    return compose([(down, WHITE, DIM), (solid, WHITE, 1.0)], shadow_from=solid)


# --- round 2: legibility refinements of A (<= 2 shapes, no dot, no ghosts) --

EXIT_BLUE = (170, 222, 255)  # #AADEFF  solid second path (A3)
LINT = {}                    # name -> [(label, mask)] for the legibility lint


def rot(points, pivot, deg):
    a = math.radians(deg)
    ca, sa = math.cos(a), math.sin(a)
    px, py = pivot
    return [(px + (x - px) * ca - (y - py) * sa, py + (x - px) * sa + (y - py) * ca) for x, y in points]


def arrowhead(end, d, length, half):
    """Triangle whose base is centred on `end`, pointing along unit vector d."""
    n = (-d[1], d[0])
    return [(end[0] + length * d[0], end[1] + length * d[1]),
            (end[0] + half * n[0], end[1] + half * n[1]),
            (end[0] - half * n[0], end[1] - half * n[1])]


def single_fork():
    """A2. One white shape: the pointer's stem splits into two solid arms;
    one arm is the pointer head, the other ends in an arrowhead."""
    unit = 24.0
    tip = (300, 180)
    W = 104                                          # trunk / arm width (pt, pre-fit)
    t0 = (5.75, 11.8)
    tdir = (2.6 / math.hypot(2.6, 6.1), 6.1 / math.hypot(2.6, 6.1))
    tail_start = (tip[0] + t0[0] * unit, tip[1] + t0[1] * unit)
    fork = (tail_start[0] + 220 * tdir[0], tail_start[1] + 220 * tdir[1])
    base = (fork[0], fork[1] + 100)
    cursor = polygon(xform(CURSOR_HEAD, tip, unit), r_pt=3)
    a = math.radians(60)                             # arm: 60 deg right of vertical
    d = (math.sin(a), -math.cos(a))
    end = (fork[0] + 220 * d[0], fork[1] + 220 * d[1])
    shape = union(cursor, stroke([tail_start, fork, base], W),
                  stroke([fork, end], W), polygon(arrowhead(end, d, 120, 125), r_pt=3))
    (shape,) = center(shape, fit=GLYPH_BOX)
    LINT["a2-single-fork"] = [("white", shape)]
    return compose([(shape, WHITE, 1.0)], shadow_from=shape)


def pointer_exit():
    """A3. Big white pointer + one separate solid light-blue arrow leaving
    at 45 deg up-right, with a clear gap."""
    unit = 29.0
    cur = polygon(xform(CURSOR, (210, 160), unit), r_pt=4)
    d = (math.cos(math.radians(45)), -math.sin(math.radians(45)))
    start = (600, 790)
    end = (start[0] + 200 * d[0], start[1] + 200 * d[1])
    exit_arrow = union(stroke([start, end], 100), polygon(arrowhead(end, d, 140, 135), r_pt=3))
    cur, exit_arrow = center(cur, exit_arrow, fit=GLYPH_BOX)
    LINT["a3-pointer-exit"] = [("white", cur), ("exit", exit_arrow)]
    return compose([(exit_arrow, EXIT_BLUE, 1.0), (cur, WHITE, 1.0)], shadow_from=union(cur, exit_arrow))


# Pointer whose tip is split by a V-notch into two splayed prongs (units as CURSOR).
SPLIT_CURSOR = [(-1.4, 1.2), (0, 16.2), (4.1, 12.4), (6.7, 18.6), (10.0, 17.2), (7.4, 11.2),
                (12.3, 11.2), (1.6, -1.2), (2.4, 5.2)]


def split_tip():
    """A4. One pointer silhouette whose tip is notched into two prongs:
    a choice inside a single cursor."""
    shape = polygon(xform(SPLIT_CURSOR, (300, 160), 28.0), r_pt=4)
    (shape,) = center(shape, fit=GLYPH_BOX)
    LINT["a4-split-tip"] = [("white", shape)]
    return compose([(shape, WHITE, 1.0)], shadow_from=shape)


def lint(name):
    """Print legibility numbers on the final 1024 geometry: share of each shape
    thinner than 48 pt (opening with a 48 pt disc; tips always lose a little)
    and, for two shapes, the minimum gap between them."""
    from scipy import ndimage
    shapes = [(label, np.asarray(m.resize((1024, 1024), Image.BILINEAR)) >= 128) for label, m in LINT.get(name, [])]
    yy, xx = np.ogrid[-24:25, -24:25]
    disc = xx ** 2 + yy ** 2 <= 24 ** 2
    parts = []
    for label, m in shapes:
        thin = 1 - ndimage.binary_opening(m, disc).sum() / m.sum()
        parts.append(f"{label} <48pt: {thin:.1%}")
    if len(shapes) == 2:
        gap = ndimage.distance_transform_edt(~shapes[0][1])[shapes[1][1]].min()
        parts.append(f"gap: {gap:.0f} pt")
    print(f"  lint {name}: " + ", ".join(parts))


# round 1 (window_pair, split_chevron) is kept above for reference only.
CANDIDATES = {
    "forked-cursor": forked_cursor,      # baseline (current master)
    "a2-single-fork": single_fork,
    "a3-pointer-exit": pointer_exit,
    "a4-split-tip": split_tip,
}
PREVIEW_SIZES = (128, 64, 32, 16)


def contact_sheet(masters):
    """Each row: 1024 thumb (256), then 128/64/32/16 at 1:1, then 32/16 at 8x/16x
    nearest-neighbour, on light and dark backgrounds."""
    rows = []
    for name, img in masters.items():
        row = Image.new("RGB", (1360, 560), (236, 236, 236))
        dark = Image.new("RGB", (1360, 280), (30, 30, 32))
        row.paste(dark, (0, 280))
        for y0 in (0, 280):
            x = 12
            thumb = img.resize((256, 256), Image.LANCZOS)
            row.paste(thumb, (x, y0 + 12), thumb)
            x += 268
            for sz in PREVIEW_SIZES:
                small = img.resize((sz, sz), Image.LANCZOS)
                row.paste(small, (x, y0 + 140 - sz // 2), small)
                x += sz + 16
            for sz, k in ((32, 8), (16, 16)):
                small = img.resize((sz, sz), Image.LANCZOS).resize((sz * k, sz * k), Image.NEAREST)
                row.paste(small, (x, y0 + 12), small)
                x += sz * k + 16
        rows.append(row)
    sheet = Image.new("RGB", (1360, 560 * len(rows)), (255, 255, 255))
    for i, r in enumerate(rows):
        sheet.paste(r, (0, 560 * i))
    return sheet


def install(name):
    """Make candidates/<name>-1024.png the app icon: master PNG + AppIcon.icns.
    The outgoing master (if different) replaces icon-previous.png."""
    import shutil
    import subprocess
    import tempfile
    master = OUT / f"{name}-1024.png"
    current, previous = HERE / "icon-1024.png", HERE / "icon-previous.png"
    if current.exists() and current.read_bytes() != master.read_bytes():
        shutil.copy2(current, previous)
    shutil.copy2(master, current)
    img = Image.open(master)
    with tempfile.TemporaryDirectory(dir=HERE.parent / "build") as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for base in (16, 32, 128, 256, 512):
            for mult, suffix in ((1, ""), (2, "@2x")):
                px = base * mult
                out = img if px == 1024 else img.resize((px, px), Image.LANCZOS)
                out.save(iconset / f"icon_{base}x{base}{suffix}.png")
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(HERE / "AppIcon.icns")], check=True)
    print("installed", name, "->", current, HERE / "AppIcon.icns")


def main():
    import sys
    if len(sys.argv) == 3 and sys.argv[1] == "--install":
        return install(sys.argv[2])
    OUT.mkdir(exist_ok=True)
    masters = {}
    for name, fn in CANDIDATES.items():
        img = fn()
        img.save(OUT / f"{name}-1024.png")
        for sz in PREVIEW_SIZES:
            img.resize((sz, sz), Image.LANCZOS).save(OUT / f"{name}-{sz}.png")
        masters[name] = img
        print("wrote", OUT / f"{name}-1024.png")
        lint(name)
    contact_sheet(masters).save(OUT / "contact-sheet.png")
    print("wrote", OUT / "contact-sheet.png")


if __name__ == "__main__":
    main()
