"""Halo brand system: geometry presets, color skins and SVG writers.

Everything is plain SVG 1.1 paths + linear/radial gradients. No masks, clip paths,
filters or text, so CoreSVG, Icon Composer and every browser render it the same.
"""
import math

import numpy as np
import pathops

from geom import PI, Xf, build, op, path_d
from template import tight_bounds

# ------------------------------------------------------------------ geometry
# Centerline harmonics fitted to the outer contour of the reference logo
# (RMS 4.9 px on its 1024 px canvas), then ends pressed slightly flatter.
REF = dict(W=179.8, H=319.5, a=0.0, b=0.1311, c=-0.0663, e=-0.0252)

MASTER = dict(**REF, flat=0.03, hc=20, hm=28, ha=11, gap=14, taper=0.36, taper_w=0.30,
              faces={"light": ((0.60, 0.96), (0.58, 0.97)), "under": ((0.97, 0.80), (0.97, 0.80))},
              shade_len=52, hl=(0.46, 11, 0.0))

# optical small size: ~1.8x heavier monoline, flatter ends, gap >= 1 px at 32 px
SMALL = dict(REF, W=REF["W"] * 1.05, flat=0.085, hc=52, hm=54, ha=50, gap=50)


def place(P, cx, cy, height, key="sil"):
    """Build P so that its silhouette is `height` tall, centred on (cx, cy)."""
    g0 = build(P, Xf(0, 0, 1.0))
    x0, y0, x1, y1 = tight_bounds(g0[key])
    k = height / (y1 - y0)
    oy = (y0 + y1) / 2 * k   # bounds are symmetric, but keep it exact
    g = build(P, Xf(cx, cy - oy, k))
    g["k"] = k
    return g


# ------------------------------------------------------------------ color
def stops(lst):
    out = []
    for s in lst:
        if len(s) == 2:
            out.append(f'<stop offset="{s[0]}" stop-color="{s[1]}"/>')
        else:
            out.append(f'<stop offset="{s[0]}" stop-color="{s[1]}" stop-opacity="{s[2]}"/>')
    return "".join(out)


SKINS = {
    # full color, for dark and mid-tone surfaces (app icon, dark UI, banner)
    "rich": dict(
        base=[(0, "#86591F"), (0.1, "#B88A43"), (0.24, "#E6C886"), (0.36, "#C99D52"), (0.5, "#916830"),
              (0.64, "#C39850"), (0.77, "#E0C07E"), (0.9, "#A97C3A"), (1, "#714817")],
        edge=("#4A2C0C", 0.5, 0.3),
        face=[(0.5, "#FFF8E6"), (0.7, "#FCEDCB"), (0.86, "#EFD29A"), (1, "#D9B16C")],
        under=[(0, "#F2D79A"), (0.5, "#E0BC76"), (1, "#CDA35E")],
        shade=[(0, "#6B4212", 0.55), (0.4, "#7A4D18", 0.22), (1, "#8A5A1E", 0)],
        hl=[(0, "#FFF8E6", 0.92), (0.35, "#FFF3D2", 0.5), (1, "#FFF3D2", 0)],
    ),
    # light surfaces: deeper gold, faces ~15% darker, softer waist light
    "onlight": dict(
        base=[(0, "#6E4616"), (0.1, "#A07335"), (0.24, "#CDA25A"), (0.36, "#B28642"), (0.5, "#7C5627"),
              (0.64, "#AC823F"), (0.77, "#C99E58"), (0.9, "#8F652E"), (1, "#5C3A11")],
        edge=("#3D240A", 0.55, 0.35),
        face=[(0.5, "#E4C793"), (0.7, "#D9B87A"), (0.86, "#CBA35F"), (1, "#B48845")],
        under=[(0, "#D9B672"), (0.5, "#C69D58"), (1, "#B08644")],
        shade=[(0, "#6B4212", 0.6), (0.4, "#7A4D18", 0.25), (1, "#8A5A1E", 0)],
        hl=[(0, "#FFF8E6", 0.4), (0.4, "#FFF3D2", 0.16), (1, "#FFF3D2", 0)],
    ),
    # Icon Composer: 2-3 stops per face; Liquid Glass supplies the sheen
    "glass": dict(
        base=[(0, "#DDB972"), (0.45, "#BC8E46"), (1, "#855920")],
        edge=None,
        face=[(0.55, "#FFF7E3"), (1, "#DDB872")],
        under=[(0, "#EDD093"), (1, "#C9A05A")],
        shade=[(0, "#6B4212", 0.5), (1, "#8A5A1E", 0)],
        hl=[(0, "#FFF8E6", 0.7), (1, "#FFF8E6", 0)],
    ),
}

SIMPLE = {  # two-stop golds for small and UI renditions
    "dark": ("#EDD198", "#B4863E"),   # gold on dark glass / dark surfaces
    "light": ("#C99B50", "#83581F"),  # gold on light surfaces
}


# ------------------------------------------------------------------ mark layers
def _half(g, side):
    """Half-plane on one side of the over strand's (straight) waist line."""
    C = g["curve"]
    xf = g["xf"]
    c = np.array(xf(C.p(PI)))
    d = np.array(xf(C.p(PI) + C.d1(PI))) - c
    d /= np.hypot(*d)
    n = np.array(xf(C.p(PI) + side * C.nl(PI))) - c
    n /= np.hypot(*n)
    pa = pathops.Path()
    pts = [c - d * 4000, c + d * 4000, c + d * 4000 + n * 4000, c - d * 4000 + n * 4000]
    pa.moveTo(*pts[0])
    for p_ in pts[1:]:
        pa.lineTo(*p_)
    pa.close()
    return pa


def mark_layers(g, skin, pfx="h", layers=("base", "under", "light", "shade", "hl"), prec=1):
    """Return {layer: (defs, body)} for a built master geometry `g`."""
    S = SKINS[skin] if isinstance(skin, str) else skin
    x0, y0, x1, y1 = tight_bounds(g["sil"])
    out = {}
    if "base" in layers:
        defs = (f'<linearGradient id="{pfx}-gold" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.1f}" x2="0" y2="{y1:.1f}">'
                f'{stops(S["base"])}</linearGradient>')
        body = f'<path d="{path_d(g["sil"], prec)}" fill="url(#{pfx}-gold)"/>'
        if S.get("edge"):
            c, l, r = S["edge"]
            defs += (f'<linearGradient id="{pfx}-edge" gradientUnits="userSpaceOnUse" x1="{x0:.1f}" y1="0" x2="{x1:.1f}" y2="0">'
                     f'{stops([(0, c, l), (0.14, c, 0), (0.86, c, 0), (1, c, r)])}</linearGradient>')
            body += f'<path d="{path_d(g["sil"], prec)}" fill="url(#{pfx}-edge)"/>'
        out["base"] = (defs, body)
    if "under" in layers:
        defs = (f'<linearGradient id="{pfx}-under" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.1f}" x2="0" y2="{y1:.1f}">'
                f'{stops(S["under"])}</linearGradient>')
        out["under"] = (defs, f'<path d="{path_d(g["under"], prec)}" fill="url(#{pfx}-under)"/>')
    if "light" in layers:
        defs, body = "", ""
        for nm in ("t", "b"):
            cx0, cy0, cx1, cy1 = tight_bounds(g["counter_" + nm])
            cx, cy = (cx0 + cx1) / 2, (cy0 + cy1) / 2
            rx, ry = (cx1 - cx0) / 2 * 1.9, (cy1 - cy0) / 2 * 1.9
            defs += (f'<radialGradient id="{pfx}-face{nm}" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="1" '
                     f'gradientTransform="translate({cx:.1f} {cy:.1f}) scale({rx:.1f} {ry:.1f})">{stops(S["face"])}</radialGradient>')
            body += f'<path d="{path_d(g["light_" + nm], prec)}" fill="url(#{pfx}-face{nm})"/>'
        out["light"] = (defs, body)
    if "shade" in layers:
        defs, body = "", ""
        for i, side in enumerate((+1, -1)):
            piece = op(g["shade"], _half(g, side), "and")
            (ax, ay), (bx, by) = g["shade_axis"][i]
            defs += (f'<linearGradient id="{pfx}-shade{i}" gradientUnits="userSpaceOnUse" x1="{ax:.1f}" y1="{ay:.1f}" '
                     f'x2="{bx:.1f}" y2="{by:.1f}">{stops(S["shade"])}</linearGradient>')
            body += f'<path d="{path_d(piece, prec)}" fill="url(#{pfx}-shade{i})"/>'
        out["shade"] = (defs, body)
    if "hl" in layers and S.get("hl"):
        cx, cy = g["hl_c"]
        L = g["hl_len"]
        w = g["h"](PI) * g["k"] * 0.8
        defs = (f'<radialGradient id="{pfx}-hl" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="1" '
                f'gradientTransform="translate({cx:.1f} {cy:.1f}) rotate({g["hl_angle"]:.2f}) scale({L:.1f} {w:.1f})">'
                f'{stops(S["hl"])}</radialGradient>')
        out["hl"] = (defs, f'<path d="{path_d(g["hl_band"], prec)}" fill="url(#{pfx}-hl)"/>')
    return out


def compose(layers, order=("base", "under", "light", "shade", "hl")):
    defs = "".join(layers[k][0] for k in order if k in layers)
    body = "".join(layers[k][1] for k in order if k in layers)
    return defs, body


def svg_doc(w, h, defs, body, title=None, vb=None):
    t = f"<title>{title}</title>" if title else ""
    vb = vb or f"0 0 {w} {h}"
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}" width="{w}" height="{h}">{t}'
            f'<defs>{defs}</defs>{body}</svg>\n')


def simple_mark(g, pal, pfx="s", key="band", prec=2):
    """Two-stop vertical gradient fill of a (small/template) geometry."""
    x0, y0, x1, y1 = tight_bounds(g[key])
    a, b = SIMPLE[pal] if isinstance(pal, str) else pal
    defs = (f'<linearGradient id="{pfx}-g" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.3f}" x2="0" y2="{y1:.3f}">'
            f'{stops([(0, a), (1, b)])}</linearGradient>')
    return defs, f'<path d="{path_d(g[key], prec)}" fill="url(#{pfx}-g)"/>'


# ------------------------------------------------------------------ squircle
def squircle_path(x, y, w, h, r):
    """Continuous-corner rounded rect (Apple-style smooth corners)."""
    A = (1.52866483, 0.0)
    seq = [("C", (1.08849299, 0.0), (0.86840701, 0.0), (0.66993427, 0.06549600)),
           ("L", (0.63149399, 0.07491100)),
           ("C", (0.37282401, 0.16905899), (0.16905899, 0.37282401), (0.07491100, 0.63149399)),
           ("L", (0.06549600, 0.66993427)),
           ("C", (0.0, 0.86840701), (0.0, 1.08849299), (0.0, 1.52866483))]
    X0, Y0, X1, Y1 = x, y, x + w, y + h
    maps = [lambda u, v: (X1 - u * r, Y0 + v * r), lambda u, v: (X1 - v * r, Y1 - u * r),
            lambda u, v: (X0 + u * r, Y1 - v * r), lambda u, v: (X0 + v * r, Y0 + u * r)]
    f = lambda pt: f"{pt[0]:.2f} {pt[1]:.2f}"
    d = []
    for i, m in enumerate(maps):
        d.append(("M" if i == 0 else "L") + f(m(*A)))
        for item in seq:
            if item[0] == "C":
                d.append("C" + " ".join(f(m(*q)) for q in item[1:]))
            else:
                d.append("L" + f(m(*item[1])))
    d.append("Z")
    return " ".join(d)


def ring_path(cx, cy, r_out, r_in):
    """Annulus; use with fill-rule="evenodd"."""
    def circ(r):
        return (f"M{cx + r:.3f} {cy:.3f}A{r:.3f} {r:.3f} 0 1 0 {cx - r:.3f} {cy:.3f}"
                f"A{r:.3f} {r:.3f} 0 1 0 {cx + r:.3f} {cy:.3f}Z")
    return circ(r_out) + circ(r_in)


def arc_path(cx, cy, r, w, a0, a1, cap=True):
    """Filled arc band of width w along radius r from angle a0 to a1 (degrees, 0 = up,
    clockwise), with round caps. Built as an outline, so it needs no stroke support."""
    n = max(2, int(abs(a1 - a0) / 30) + 1)
    ro, ri = r + w / 2, r - w / 2

    def pt(rad, ang):
        t = math.radians(ang)
        return cx + rad * math.sin(t), cy - rad * math.cos(t)

    def arc(rad, s, e):
        out = ""
        step = (e - s) / n
        for i in range(n):
            ta, tb = s + i * step, s + (i + 1) * step
            h = 4 / 3 * math.tan(math.radians(tb - ta) / 4) * rad
            pa, pb = pt(rad, ta), pt(rad, tb)
            ua = (math.cos(math.radians(ta)), math.sin(math.radians(ta)))
            ub = (math.cos(math.radians(tb)), math.sin(math.radians(tb)))
            c1 = (pa[0] + ua[0] * h, pa[1] + ua[1] * h)
            c2 = (pb[0] - ub[0] * h, pb[1] - ub[1] * h)
            out += f"C{c1[0]:.3f} {c1[1]:.3f} {c2[0]:.3f} {c2[1]:.3f} {pb[0]:.3f} {pb[1]:.3f}"
        return out

    p0 = pt(ro, a0)
    d = f"M{p0[0]:.3f} {p0[1]:.3f}" + arc(ro, a0, a1)
    # round cap at a1: half circle from outer to inner
    e_in = pt(ri, a1)
    if cap:
        d += f"A{w / 2:.3f} {w / 2:.3f} 0 0 1 {e_in[0]:.3f} {e_in[1]:.3f}"
    else:
        d += f"L{e_in[0]:.3f} {e_in[1]:.3f}"
    d += arc(ri, a1, a0)
    if cap:
        d += f"A{w / 2:.3f} {w / 2:.3f} 0 0 1 {p0[0]:.3f} {p0[1]:.3f}"
    return d + "Z"
