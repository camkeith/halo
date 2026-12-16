"""Pixel-fitted menu-bar template masters (one geometry per pixel size)."""
import numpy as np

from geom import Xf, build, path_d

GEO = dict(W=179.8, H=319.5, a=0.0, b=0.1311, c=-0.0663, e=-0.0252)


def tight_bounds(pa):
    xs, ys = [], []
    cur = None
    t = np.linspace(0, 1, 33)[:, None]
    for verb, pts in pa.segments:
        if verb == "moveTo":
            cur = np.array(pts[0])
            xs.append(cur[0]); ys.append(cur[1])
        elif verb == "lineTo":
            cur = np.array(pts[0])
            xs.append(cur[0]); ys.append(cur[1])
        elif verb == "curveTo":
            p1, p2, p3 = (np.array(p) for p in pts)
            B = (1 - t) ** 3 * cur + 3 * (1 - t) ** 2 * t * p1 + 3 * (1 - t) * t ** 2 * p2 + t ** 3 * p3
            xs += list(B[:, 0]); ys += list(B[:, 1])
            cur = p3
    return min(xs), min(ys), max(xs), max(ys)


def template_geom(canvas, pad_y, apex_px, side_px, gap_px, flat=0.10, Wk=1.08, taper=0.0):
    """Glyph spans exactly [pad_y, canvas - pad_y] vertically, centred, with the apex
    bars `apex_px` thick (so both bar edges sit on whole pixel rows when apex_px is whole)."""
    Hg = canvas - 2 * pad_y
    g = dict(GEO)
    g["W"] = GEO["W"] * Wk
    Heff = g["H"] * (1 - flat)
    k = (Hg / 2 - apex_px / 2) / Heff
    P = dict(**g, flat=flat, ha=apex_px / 2 / k, hm=side_px / 2 / k, hc=side_px / 2 / k,
             gap=gap_px / k, taper=taper, taper_w=0.3, tol=0.002)
    c = canvas / 2
    G = build(P, Xf(c, c, k))
    return G, P, k


def template_svg(G, canvas, fill="#000000", prec=3):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {canvas} {canvas}" width="{canvas}" height="{canvas}">'
            f'<path d="{path_d(G["band"], prec)}" fill="{fill}"/></svg>')
