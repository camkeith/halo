"""Halo brand system: geometry presets, color skins and SVG writers.

Everything is plain SVG 1.1 paths + linear/radial gradients. No masks, clip paths,
filters or text, so CoreSVG, Icon Composer and every browser render it the same.
"""
import numpy as np
import pathops

from geom import KN, PI, Xf, build, op, path_d, run, to_path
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

# the thick hourglass at 14 to 32 px: the app icon's ribbon (the master silhouette, ribbon plus
# inner faces) with the over/under gap opened so the break stays >= 1 px at 18 px (k = 0.028)
THICK_SMALL = dict(MASTER, gap=36)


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


# Glossy rendition of the one gold set (Design/System/tokens.json "brandConformance"): every
# colour is the logo-ramp colour of the same OKLCH lightness (chroma <= 0.089), highlights cap at
# #f0e7ca, and the dark-ground skins (rich, glass) never go darker than #5f390d.
# lint_colors.py fails any SVG that drifts from this set.
SKINS = {
    # glossy on dark and mid-tone grounds (app icon fallback, banner, onboarding plate, site hero)
    "rich": dict(
        base=[(0, "#835b25"), (0.1, "#b28c53"), (0.24, "#e4c98c"), (0.36, "#c29f66"), (0.5, "#906832"),
              (0.64, "#bd9a61"), (0.77, "#ddc185"), (0.9, "#a57e45"), (1, "#704918")],
        edge=("#5f390d", 0.5, 0.3),
        face=[(0.5, "#f0e7ca"), (0.7, "#f0e7ca"), (0.86, "#e8d4a3"), (1, "#d2b37a")],
        under=[(0, "#ead9ac"), (0.5, "#dabe82"), (1, "#c7a56c")],
        shade=[(0, "#6a4314", 0.55), (0.4, "#774f1c", 0.22), (1, "#855d27", 0)],
        hl=[(0, "#f0e7ca", 0.92), (0.35, "#f0e7ca", 0.5), (1, "#f0e7ca", 0)],
    ),
    # glossy on light grounds: deeper gold, faces ~15% darker, softer waist light
    "onlight": dict(
        base=[(0, "#6d4617"), (0.1, "#9d753d"), (0.24, "#c6a46b"), (0.36, "#ae874f"), (0.5, "#7d5621"),
              (0.64, "#a9834a"), (0.77, "#c3a067"), (0.9, "#8e662f"), (1, "#5e390d")],
        edge=("#422106", 0.55, 0.35),
        face=[(0.5, "#e3c88b"), (0.7, "#d6b97e"), (0.86, "#c6a56c"), (1, "#b08a51")],
        under=[(0, "#d5b77d"), (0.5, "#c19e65"), (1, "#ad874e")],
        shade=[(0, "#6a4314", 0.6), (0.4, "#774f1c", 0.25), (1, "#855d27", 0)],
        hl=[(0, "#f0e7ca", 0.4), (0.4, "#f0e7ca", 0.16), (1, "#f0e7ca", 0)],
    ),
    # Icon Composer: 2-3 stops per face; Liquid Glass supplies the sheen
    "glass": dict(
        base=[(0, "#d8ba80"), (0.45, "#b69057"), (1, "#825a24")],
        edge=None,
        face=[(0.55, "#f0e7ca"), (1, "#d7ba7f")],
        under=[(0, "#e7d19e"), (1, "#c4a269")],
        shade=[(0, "#6a4314", 0.5), (1, "#855d27", 0)],
        hl=[(0, "#f0e7ca", 0.7), (1, "#f0e7ca", 0)],
    ),
    # the icon's layers on light grounds (thick master, light lockup): the "glass" stops moved to
    # the "onlight" colours, so the champagne faces keep their contrast on Limestone
    "glass-onlight": dict(
        base=[(0, "#c3a067"), (0.45, "#9d753d"), (1, "#6d4617")],
        edge=None,
        face=[(0.55, "#e3c88b"), (1, "#c6a56c")],
        under=[(0, "#d5b77d"), (1, "#ad874e")],
        shade=[(0, "#6a4314", 0.55), (1, "#855d27", 0)],
        hl=[(0, "#f0e7ca", 0.45), (1, "#f0e7ca", 0)],
    ),
}

# Matte rendition (in-UI marks and glyphs): vertical two-stop, mark-light on top, mark-shadow at the
# bottom (tokens.json gold.matte). Every stop is 3:1 or better on its ground.
SIMPLE = {
    "dark": ("#e4c98c", "#9e763e"),   # Lydite grounds
    "light": ("#9e763e", "#5f390d"),  # Limestone grounds
}

# Neutral tokens the brand assets use (tokens.json color.*): light, dark
INK = ("#141816", "#e6ebe8")
INK_2 = ("#474d4a", "#acb3af")
INK_3 = ("#5b625f", "#8c928f")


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


# ------------------------------------------------------------------ the ribbon as the meter
def lobes(g, upper, lower, key="sil"):
    """Still frame of the live mark: each lobe of the thick ribbon revealed from the waist outward
    to `upper` / `lower` (0..1), the way the website's meter clips it (a horizontal cut)."""
    x0, y0, x1, y1 = tight_bounds(g[key])
    cy = (y0 + y1) / 2
    r = pathops.Path()
    r.moveTo(x0 - 1, cy - upper * (cy - y0))
    r.lineTo(x1 + 1, cy - upper * (cy - y0))
    r.lineTo(x1 + 1, cy + lower * (y1 - cy))
    r.lineTo(x0 - 1, cy + lower * (y1 - cy))
    r.close()
    return op(g[key], r, "and")


def settle(g, level):
    """Gold settling in the lower chamber: the lower loop (to the ribbon's centreline, so it tucks
    under the ribbon with no seam) filled from the bottom of the counter up to `level` (0..1)."""
    C, xf = g["curve"], g["xf"]
    loop = to_path([run(C.p, PI, 2 * PI, KN)], xf)
    x0, y0, x1, y1 = tight_bounds(g["Kb"])
    top = y1 - level * (y1 - y0)
    r = pathops.Path()
    r.moveTo(x0 - 50, top)
    r.lineTo(x1 + 50, top)
    r.lineTo(x1 + 50, y1 + 50)
    r.lineTo(x0 - 50, y1 + 50)
    r.close()
    return op(loop, r, "and")


def circle_pa(cx, cy, r):
    """Circle as a pathops path (four cubic quarter arcs), for knockouts."""
    k = 0.5522847498 * r
    pa = pathops.Path()
    pa.moveTo(cx + r, cy)
    pa.cubicTo(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
    pa.cubicTo(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
    pa.cubicTo(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
    pa.cubicTo(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
    pa.close()
    return pa


def circle_d(cx, cy, r):
    return (f"M{cx + r:.3f} {cy:.3f}A{r:.3f} {r:.3f} 0 1 0 {cx - r:.3f} {cy:.3f}"
            f"A{r:.3f} {r:.3f} 0 1 0 {cx + r:.3f} {cy:.3f}Z")


def rrect_d(x, y, w, h, r):
    return (f"M{x + r:.3f} {y:.3f}H{x + w - r:.3f}A{r:.3f} {r:.3f} 0 0 1 {x + w:.3f} {y + r:.3f}"
            f"V{y + h - r:.3f}A{r:.3f} {r:.3f} 0 0 1 {x + w - r:.3f} {y + h:.3f}H{x + r:.3f}"
            f"A{r:.3f} {r:.3f} 0 0 1 {x:.3f} {y + h - r:.3f}V{y + r:.3f}A{r:.3f} {r:.3f} 0 0 1 {x + r:.3f} {y:.3f}Z")


def pause_badge_d(cx, cy, r):
    """Disc with the two pause bars knocked out (fill-rule evenodd), as in the design preview."""
    bw, bh, gap = r * 0.36, r * 1.0, r * 0.34
    d = circle_d(cx, cy, r)
    for x in (cx - gap / 2 - bw, cx + gap / 2):
        d += rrect_d(x, cy - bh / 2, bw, bh, bw * 0.3)
    return d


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
