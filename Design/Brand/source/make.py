"""Build every Halo brand asset into Design/Brand (the folder above this one).

usage (from this folder; needs resvg, Xcode 26 for `verify`, cairo for the PDF):
  HALO_FONT=/path/to/Archivo.ttf DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib \
  uv run --python /usr/bin/python3 --with numpy --with skia-pathops --with pillow --with fonttools \
         --with uharfbuzz --with cairosvg python -I make.py [step ...]
steps: logo thick icon menubar glyphs lockup banner verify sheet (default: all)
env:   HALO_FONT        Archivo variable TTF (OFL, Google Fonts) for the wordmark
       HALO_SYS_ICONS   optional folder of Apple app icon PNGs for the Dock row of the sheet
       HALO_BRAND_OUT   output folder (default: the parent of this folder)
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I leaves the script's folder off the path

import numpy as np
from PIL import Image, ImageFilter

from brand import (INK, INK_2, INK_3, MASTER, SIMPLE, SKINS, SMALL, THICK_SMALL, circle_d, circle_pa, compose,
                   lobes, mark_layers, pause_badge_d, place, rrect_d, settle, simple_mark, squircle_path, stops,
                   svg_doc)
from geom import KN, PI, op, path_d, run
from template import template_geom, template_svg, tight_bounds

HERE = Path(__file__).parent
OUT = Path(os.environ.get("HALO_BRAND_OUT", HERE.parent))
TMP = Path(tempfile.mkdtemp(prefix="halo-brand-"))
ICTOOL = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"


# ------------------------------------------------------------------ helpers
def write(rel, text):
    p = OUT / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    return p


def rsvg(svg_text_or_path, w, h=None, out=None, bg=None):
    """Render with resvg; returns a PIL RGBA image (and writes `out` if given)."""
    h = h or w
    if isinstance(svg_text_or_path, Path):
        src = svg_text_or_path
    else:
        fd, name = tempfile.mkstemp(suffix=".svg", dir=TMP)
        os.write(fd, svg_text_or_path.encode())
        os.close(fd)
        src = Path(name)
    dst = Path(out) if out else TMP / (src.stem + f"_{w}x{h}.png")
    cmd = ["resvg", "-w", str(w), "-h", str(h)]
    if bg:
        cmd += ["--background", bg]
    subprocess.run(cmd + [str(src), str(dst)], check=True)
    im = Image.open(dst).convert("RGBA")
    im.load()
    if not isinstance(svg_text_or_path, Path):
        src.unlink()
        if not out:
            dst.unlink()
    return im


def tpdf_noise(shape, rng, amp=1.0):
    return (rng.random(shape) - rng.random(shape)) * amp


# ------------------------------------------------------------------ logo
MARK_H = 800  # mark height on the 1024 logo canvas


def master_at(cx, cy, height):
    return place(MASTER, cx, cy, height)


def small_at(cx, cy, height):
    return place(SMALL, cx, cy, height, key="band")


def thick_small_at(cx, cy, height):
    return place(THICK_SMALL, cx, cy, height)


def step_logo():
    g = master_at(512, 512, MARK_H)
    x0, y0, x1, y1 = tight_bounds(g["sil"])
    print(f"mark: w/h {(x1 - x0) / (y1 - y0):.3f}, crossing {g['curve'].crossing_deg():.1f} deg from vertical")
    for skin, name, title in (("rich", "halo-mark.svg", "Halo mark"),
                              ("onlight", "halo-mark-on-light.svg", "Halo mark, light surfaces")):
        defs, body = compose(mark_layers(g, skin, pfx="halo"))
        p = write(f"logo/{name}", svg_doc(1024, 1024, defs, body, title))
        if skin == "rich":
            rsvg(p, 1024, out=OUT / "logo/halo-mark-1024.png")
        else:
            rsvg(p, 1024, out=OUT / "logo/halo-mark-on-light-1024.png")
    # single color: the ribbon itself (no faces), so it reads as a loop, not a numeral
    write("logo/halo-mark-mono.svg",
          svg_doc(1024, 1024, "", f'<path d="{path_d(g["band"], 1)}" fill="#000000"/>', "Halo mark, single color"))
    # optical small mark (use at 32 px and below)
    gs = small_at(512, 512, MARK_H)
    defs, body = simple_mark(gs, "dark", "halo-small", prec=1)
    write("logo/halo-mark-small.svg", svg_doc(1024, 1024, defs, body, "Halo mark, small sizes"))
    defs, body = simple_mark(gs, "light", "halo-small", prec=1)
    write("logo/halo-mark-small-on-light.svg", svg_doc(1024, 1024, defs, body, "Halo mark, small sizes, light surfaces"))


# ------------------------------------------------------------------ thick masters
# The owner's thick hourglass: the app icon's ribbon, the Halo.icon layer stack (ribbon-base,
# ribbon-under-face, ribbon-light-face, ribbon-shade, waist-highlight, bottom to top, normal blend,
# full opacity, as icon.json composes them) without the squircle ground. It is the master for large
# and lockup use; THICK_SMALL is its matte optical small version for 14 to 32 px.
THICK_SKINS = {"dark": "glass", "light": "glass-onlight"}


def step_thick():
    g = master_at(512, 512, MARK_H)
    for pal, name, title in (("dark", "halo-mark-thick.svg", "Halo mark, thick"),
                             ("light", "halo-mark-thick-on-light.svg", "Halo mark, thick, light surfaces")):
        defs, body = compose(mark_layers(g, THICK_SKINS[pal], pfx="halo"))
        write(f"logo/{name}", svg_doc(1024, 1024, defs, body, title))
    gs = thick_small_at(512, 512, MARK_H)
    for pal, name, title in (("dark", "halo-mark-thick-small.svg", "Halo mark, thick, small sizes"),
                             ("light", "halo-mark-thick-small-on-light.svg",
                              "Halo mark, thick, small sizes, light surfaces")):
        defs, body = simple_mark(gs, pal, "halo-small", key="sil", prec=1)
        write(f"logo/{name}", svg_doc(1024, 1024, defs, body, title))


# ------------------------------------------------------------------ app icon
# Big Sur grid: 1024 canvas, 824 body at 100 px, continuous corners r = 185.4
BODY, OFF, RAD = 824, 100, 185.4
BG_TOP, BG_BOT = "#202522", "#101412"   # Lydite (tokens.json appIcon.groundTop / groundBottom)
BG_DARK = "#0b0e0d"                     # Dark appearance (appIcon.darkVariantGround)
GRAIN = 0.03                            # fine stone grain, 3 percent
ICON_MARK = 0.64     # mark height / body height, large sizes
SMALL_MARK = 0.76    # optical small rendition


def hexrgb(h):
    h = h.lstrip("#")
    return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], np.float64)


def stone(col, rng, amount=GRAIN):
    """Fine stone grain: zero-mean grey noise at `amount` of full scale (no colour, no lift)."""
    g = (rng.random(col.shape[:2]) - 0.5) * 255 * amount
    return col + g[..., None]


def icon_background(N, rng, top=BG_TOP, bot=BG_BOT):
    """Lydite squircle, N x N: vertical gradient, stone grain from 128 px up, dithered; plus its alpha."""
    mask = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
                f'<path d="{squircle_path(OFF, OFF, BODY, BODY, RAD)}" fill="#fff"/></svg>', N)
    a = np.asarray(mask)[:, :, 3].astype(np.float64) / 255
    y = (np.arange(N) + 0.5)[:, None] / N
    t = np.clip((y * 1024 - OFF) / BODY, 0, 1)
    col = hexrgb(top)[None, None, :] * (1 - t[..., None]) + hexrgb(bot)[None, None, :] * t[..., None]
    col = np.broadcast_to(col, (N, N, 3)).copy()
    if N >= 128:
        col = stone(col, rng)
    col += tpdf_noise(col.shape, rng, 1.0)          # 1 LSB triangular dither
    rgb = np.clip(np.round(col), 0, 255).astype(np.uint8)
    im = Image.fromarray(np.dstack([rgb, (a * 255).round().astype(np.uint8)]), "RGBA")
    return im, a


def icon_overlay_svg(kind):
    """Mark (+ rim) for the classic squircle canvas, transparent background."""
    sq = squircle_path(OFF, OFF, BODY, BODY, RAD)
    rim = (f'<linearGradient id="rim" gradientUnits="userSpaceOnUse" x1="0" y1="{OFF}" x2="0" y2="{OFF + BODY}">'
           f'{stops([(0, "#FFFFFF", 0.20), (0.3, "#FFFFFF", 0.05), (1, "#FFFFFF", 0.07)])}</linearGradient>')
    if kind == "small":
        g = small_at(512, 512, BODY * SMALL_MARK)
        defs, body = simple_mark(g, "dark", "ic")
        sw = 3
    else:
        g = master_at(512, 512, BODY * ICON_MARK)
        lay = ("base", "under", "light", "shade", "hl") if kind == "large" else ("base", "light", "shade")
        defs, body = compose(mark_layers(g, "rich", pfx="ic", layers=lay))
        sw = 2.5
    body += f'<path d="{sq}" fill="none" stroke="url(#rim)" stroke-width="{sw}"/>'
    return svg_doc(1024, 1024, defs + rim, body)


def mark_shadow(N, kind):
    """Soft shadow under the ribbon (fallback PNGs only; Liquid Glass adds its own)."""
    s = N / 1024
    if kind == "small":
        g = small_at(512, 512, BODY * SMALL_MARK)
        d = path_d(g["band"], 1)
    else:
        g = master_at(512, 512, BODY * ICON_MARK)
        d = path_d(g["sil"], 1)
    m = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
             f'<path d="{d}" fill="#000"/></svg>', N).getchannel("A")
    m = m.transform(m.size, Image.AFFINE, (1, 0, 0, 0, 1, -9 * s)).filter(ImageFilter.GaussianBlur(11 * s))
    m = m.point(lambda v: int(v * 0.5))
    sh = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    sh.putalpha(m)
    return sh


def icon_png(N, kind, rng, shadow=True):
    bg, a = icon_background(N, rng)
    ov = rsvg(icon_overlay_svg(kind), N)
    body = bg.copy()
    if N >= 128:
        sh = mark_shadow(N, kind)
        # keep the shadow inside the body
        sh.putalpha(Image.fromarray((np.asarray(sh.getchannel("A")) * a).astype(np.uint8), "L"))
        body.alpha_composite(sh)
    body.alpha_composite(ov)
    if not shadow or N < 64:
        return body
    # soft contact shadow, as in the macOS icon template (only outside the body)
    s = N / 1024
    sh = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    m = Image.fromarray((a * 255 * 0.32).astype(np.uint8), "L")
    m = m.transform(m.size, Image.AFFINE, (1, 0, 0, 0, 1, -10 * s)).filter(ImageFilter.GaussianBlur(12 * s))
    sh.putalpha(m)
    out = sh
    out.alpha_composite(body)
    return out


APPICON_SLOTS = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]


def kind_for(px):
    return "small" if px <= 32 else ("medium" if px <= 64 else "large")


def step_icon():
    rng = np.random.default_rng(7)
    # ---- classic asset catalog fallback
    d = OUT / "AppIcon/AppIcon.appiconset"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    images = []
    cache = {}
    for pt, sc in APPICON_SLOTS:
        px = pt * sc
        name = f"icon_{pt}x{pt}{'@2x' if sc == 2 else ''}.png"
        if px not in cache:
            cache[px] = icon_png(px, kind_for(px), rng)
        cache[px].save(d / name)
        images.append({"filename": name, "idiom": "mac", "scale": f"{sc}x", "size": f"{pt}x{pt}"})
    (d / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    # ---- Icon Composer document
    build_icon_document()


def build_icon_document():
    d = OUT / "AppIcon/Halo.icon"
    if d.exists():
        shutil.rmtree(d)
    (d / "Assets").mkdir(parents=True)
    # Icon Composer canvas = the whole squircle (1024 pt); mark at ~64% of it
    g = master_at(512, 512, 1024 * ICON_MARK)
    lay = mark_layers(g, "glass", pfx="hl", prec=2)
    # One ribbon group with glass on the base only. Splitting the ribbon into separate back-loop and
    # front-loop glass layers was tried: the strands meet at both apexes, so any split there draws
    # a visible glass seam across the top and bottom of the mark.
    files = {"base": "ribbon-base.svg", "under": "ribbon-under-face.svg", "light": "ribbon-light-face.svg",
             "shade": "ribbon-shade.svg", "hl": "waist-highlight.svg"}
    for k, fn in files.items():
        defs, body = lay[k]
        (d / "Assets" / fn).write_text(svg_doc(1024, 1024, defs, body))

    def col(h, a=1.0):
        r, g_, b = hexrgb(h) / 255
        return f"srgb:{r:.5f},{g_:.5f},{b:.5f},{a:.5f}"

    def layer(name, fn, **kw):
        return dict(name=name, **{"image-name": fn}, **kw)

    doc = {
        "fill-specializations": [
            {"value": {"linear-gradient": [col(BG_TOP), col(BG_BOT)]}},
            {"appearance": "dark", "value": {"solid": col(BG_DARK)}},
        ],
        "groups": [
            {
                # normal blend: plus-lighter would add light past the #f0e7ca highlight cap
                "name": "Waist light",
                "layers": [layer("waist-highlight", files["hl"], glass=False,
                                 **{"hidden-specializations": [{"appearance": "tinted", "value": True}]})],
                "shadow": {"kind": "none", "opacity": 0.5},
                "translucency": {"enabled": False, "value": 0.5},
                "specular": False,
            },
            {
                "name": "Ribbon",
                "layers": [
                    layer("ribbon-shade", files["shade"], glass=False),
                    layer("ribbon-light-face", files["light"], glass=False),
                    layer("ribbon-under-face", files["under"], glass=False),
                    layer("ribbon-base", files["base"], glass=True),
                ],
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "neutral", "opacity": 0.5},
                "translucency": {"enabled": False, "value": 0.5},
            },
        ],
        "supported-platforms": {"squares": "shared"},
    }
    (d / "icon.json").write_text(json.dumps(doc, indent=2, sort_keys=True) + "\n")


# ------------------------------------------------------------------ menu bar
TEMPLATES = {  # canvas px: pixel-fitted geometry (apex bars on whole rows)
    16: dict(pad_y=1, apex_px=2, side_px=1.6, gap_px=1.25),
    18: dict(pad_y=1, apex_px=2, side_px=1.75, gap_px=1.35),
    22: dict(pad_y=2, apex_px=2, side_px=1.9, gap_px=1.5),
}
CAPTURE_DOT = (16.5, 1.5, 1.5)     # centre x, y and radius on the 18 pt canvas (a 3 pt dot), upper right:
#                                    lower right made the template read as "8." (a numeral and a full stop)
CAPTURE_CLEAR = 0.9                # the dot keeps at least this much clear of the ribbon (measured 0.99)


def svg_to_pdf(svg_path, pdf_path):
    import cairosvg
    cairosvg.svg2pdf(url=str(svg_path), write_to=str(pdf_path), dpi=72)  # 1 SVG unit = 1 pt


def step_menubar():
    d = OUT / "MenuBar"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    for cv, kw in TEMPLATES.items():
        G, P, k = template_geom(cv, **kw)
        svg = template_svg(G, cv)
        svg = svg.replace("<path", f"<title>Halo menu bar template, {cv} pt</title><path", 1)
        p = write(f"MenuBar/halo-menubar-{cv}.svg", svg)
        rsvg(p, cv, out=d / f"halo-menubar-{cv}.png")
        rsvg(p, cv * 2, out=d / f"halo-menubar-{cv}@2x.png")
        if cv == 18:
            svg_to_pdf(p, d / "halo-menubar-18.pdf")
    # capturing (dictating or recording): the same 18 pt mark, untouched, plus a small capture dot in
    # the free upper-right corner; never gold (DESIGN.md "Menu bar item")
    G, P, k = template_geom(18, **TEMPLATES[18])
    cx, cy, r = CAPTURE_DOT
    assert not list(op(G["band"], circle_pa(cx, cy, r + CAPTURE_CLEAR), "and").segments), "dot touches the mark"
    body = (f'<path d="{path_d(G["band"], 3)}" fill="#000000"/>'
            f'<path d="{circle_d(cx, cy, r)}" fill="#000000"/>')
    p = write("MenuBar/halo-menubar-listening-18.svg",
              svg_doc(18, 18, "", body, "Halo menu bar template, capturing, 18 pt"))
    rsvg(p, 18, out=d / "halo-menubar-listening-18.png")
    rsvg(p, 36, out=d / "halo-menubar-listening-18@2x.png")
    # drop-in Xcode image set (template rendering)
    s = d / "HaloMenuBar.imageset"
    s.mkdir()
    shutil.copy(d / "halo-menubar-18.png", s / "halo-menubar-18.png")
    shutil.copy(d / "halo-menubar-18@2x.png", s / "halo-menubar-18@2x.png")
    (s / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "halo-menubar-18.png", "idiom": "mac", "scale": "1x"},
                   {"filename": "halo-menubar-18@2x.png", "idiom": "mac", "scale": "2x"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {"template-rendering-intent": "template"}}, indent=2) + "\n")


# ------------------------------------------------------------------ floating-bar glyphs
# DESIGN.md "Floating dictation bar": the mark sits in a 28 pt opaque well (tokens.json floatingBar).
# Each glyph is the well's content on a 28 pt canvas; the app draws the well itself. The mark is the
# thick small master (THICK_SMALL), the icon's ribbon in matte.
WELL = 28            # floatingBar.wellSize
WELL_MARK = 18       # floatingBar.markSize: the thick small master, 18 pt tall
GHOST = 0.25         # the undrawn ribbon while listening ("the same ribbon at 25 percent")
LEVEL = (0.72, 0.42)  # still frame of the live level: upper lobe (low band), lower lobe (high band)
SETTLE = 0.45        # still frame of processing: how far gold has settled in the lower chamber
BADGE = (24.25, 24.25, 3.75)  # pause badge: centre and radius in the well's bottom-right corner,
#                               1.5 pt clear of the ribbon and inside the 28 pt canvas
STATES = ("idle", "listening", "processing", "paused")


def glyph_svgs():
    """{state: {"dark": svg, "on-light": svg, "template": svg}}.

    idle        mark static in ink-3; never gold, never animates
    listening   the ribbon is the meter: each lobe revealed from the waist in matte gold over the same
                ribbon at 25 percent
    processing  mark static in matte gold; gold (mark-light, 90 percent) settles in the lower chamber
    paused      mark static in ink-3 plus a pause badge (ink-2 disc, bars knocked out); the mark
                never turns on its side
    """
    g = thick_small_at(WELL / 2, WELL / 2, WELL_MARK)
    d = path_d(g["sil"], 3)
    x0, y0, x1, y1 = tight_bounds(g["sil"])
    lit = path_d(lobes(g, *LEVEL), 3)
    sand = path_d(settle(g, SETTLE), 3)
    bx, by, br = BADGE
    # the badge must sit clear of the ribbon (no knockout needed, nothing overlaps)
    assert not list(op(g["sil"], circle_pa(bx, by, br + 1.0), "and").segments), "badge touches the mark"
    badge = pause_badge_d(bx, by, br)

    def gold(pal):
        a, b = SIMPLE[pal]
        return (f'<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.3f}" x2="0" y2="{y1:.3f}">'
                f'{stops([(0, a), (1, b)])}</linearGradient>')

    def doc(defs, body, state):
        return svg_doc(WELL, WELL, defs, body, f"Halo, {state}")

    out = {s: {} for s in STATES}
    for ap, pal, i in (("on-light", "light", 0), ("dark", "dark", 1)):
        ink3, ink2, mark_light = INK_3[i], INK_2[i], SIMPLE[pal][0]
        out["idle"][ap] = doc("", f'<path d="{d}" fill="{ink3}"/>', "idle")
        out["listening"][ap] = doc(gold(pal), f'<path d="{d}" fill="url(#g)" opacity="{GHOST}"/>'
                                              f'<path d="{lit}" fill="url(#g)"/>', "listening")
        out["processing"][ap] = doc(gold(pal), f'<path d="{sand}" fill="{mark_light}" opacity="0.9"/>'
                                               f'<path d="{d}" fill="url(#g)"/>', "processing")
        out["paused"][ap] = doc("", f'<path d="{d}" fill="{ink3}"/>'
                                    f'<path d="{badge}" fill="{ink2}" fill-rule="evenodd"/>', "paused")
    k = "#000000"
    out["idle"]["template"] = doc("", f'<path d="{d}" fill="{k}"/>', "idle")
    out["listening"]["template"] = doc("", f'<path d="{d}" fill="{k}" opacity="{GHOST}"/>'
                                           f'<path d="{lit}" fill="{k}"/>', "listening")
    out["processing"]["template"] = doc("", f'<path d="{sand}" fill="{k}" opacity="0.45"/>'
                                            f'<path d="{d}" fill="{k}"/>', "processing")
    out["paused"]["template"] = doc("", f'<path d="{d}" fill="{k}"/>'
                                        f'<path d="{badge}" fill="{k}" fill-rule="evenodd"/>', "paused")
    return out


# The live mark (add-website D42): the bar's states drawn by motion. Listening is a level gauge (the
# ribbon revealed from the bottom by a horizontal cut); Writing is one gold streak travelling the
# figure-eight: a dashed stroke on the centerline, wider than the ribbon, clipped to the ribbon. The
# centerline is split into its two strands (front: top apex, crossing, bottom apex; back: bottom
# apex, crossing, top apex; together one loop) and each strand's stroke is clipped to the ribbon
# minus the other strand, so the streak passes over the crossing on the front strand and under it on
# the back one. Same canvas and placement as the glyphs. The website reads this file; add-floating-bar
# builds its Core Animation layers from the same numbers.
STREAK_WIDTH = 3.6   # pt on the 28 pt canvas: covers the ribbon and its faces, never the far side of a lobe


def centerline_d(g, s0, s1, prec=3):
    C, xf = g["curve"], g["xf"]
    segs = run(C.p, s0, s1, KN, 0.002)
    f = lambda v: f"{v:.{prec}f}".rstrip("0").rstrip(".")
    pt = lambda p: " ".join(f(c) for c in xf(p))
    return "M" + pt(segs[0][0]) + "".join("C" + " ".join(pt(p) for p in s[1:]) for s in segs)


def live_geometry():
    g = thick_small_at(WELL / 2, WELL / 2, WELL_MARK)
    C, k = g["curve"], g["k"]
    x0, y0, x1, y1 = tight_bounds(g["sil"])
    ss = np.linspace(PI / 2, 3 * PI / 2, 20001)
    pts = np.array([C.p(s) for s in ss])
    half = float(np.sum(np.hypot(*np.diff(pts, axis=0).T)) * k)
    return {
        "about": "Halo live mark geometry, 28 pt canvas, generated by Design/Brand/source/make.py (glyphs). "
                 "front and back are the two strands' centerlines (front starts at the top apex, back at the "
                 "bottom apex; each is halfLength long); frontClip and backClip clip their streaks; badge is the pause badge.",
        "viewBox": f"{WELL / 2 - WELL_MARK / 2:g} {WELL / 2 - WELL_MARK / 2:g} {WELL_MARK:g} {WELL_MARK:g}",
        "markTop": round(y0, 3),
        "markBottom": round(y1, 3),
        "ribbon": path_d(g["sil"], 3),
        "front": centerline_d(g, PI / 2, 3 * PI / 2),
        "back": centerline_d(g, -PI / 2, PI / 2),
        "frontClip": path_d(op(g["sil"], g["U"], "diff"), 3),
        "backClip": path_d(op(g["sil"], g["O"], "diff"), 3),
        "halfLength": round(half, 3),
        "streakWidth": STREAK_WIDTH,
        "badge": pause_badge_d(*BADGE),
    }


def step_glyphs():
    d = OUT / "Glyphs"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    for state, files in glyph_svgs().items():
        for ap, svg in files.items():
            write(f"Glyphs/halo-{state}{'' if ap == 'dark' else '-' + ap}.svg", svg)
    write("Glyphs/halo-live.json", json.dumps(live_geometry(), indent=1) + "\n")


# ------------------------------------------------------------------ lockup
# DESIGN.md "Lockup" and tokens.json typography.wordmark: "Halo" in Archivo wdth 112, wght 520,
# tracking -1 percent, title case. Mark height = 1.6 x the wordmark's cap height; gap = 0.6 cap height
# from the ribbon's edge to the H; clear space on every side = the ribbon's waist width.
WORD = dict(text="Halo", wght=520, wdth=112, tracking=-0.01)
LOCKUP_MARK = 240


def word_at(text, cap, x=0.0, baseline=0.0, **kw):
    """Outline `text` in the wordmark setting with its cap height exactly `cap`."""
    from wordmark import word
    p = dict(WORD, **kw)
    _, _, m = word(text, 100, p["wght"], p["wdth"], p["tracking"])
    return word(text, 100 * cap / m["cap"], p["wght"], p["wdth"], p["tracking"], x=x, baseline=baseline)


def lockup_svg(pal, ink, mark_h=LOCKUP_MARK):
    """Lockup: the thick mark (the icon's ribbon, step_thick) and the wordmark in ink."""
    cap = mark_h / 1.6
    g = master_at(0, 0, mark_h)
    x0, y0, x1, y1 = tight_bounds(g["band"])
    mw = x1 - x0
    pad = 2 * MASTER["hc"] * g["k"]                      # the ribbon's waist width
    gap = 0.6 * cap
    _, _, m = word_at(WORD["text"], cap)
    ix0, _, ix1, _ = m["ink"]
    cy = pad + mark_h / 2
    tx = pad + mw + gap - ix0                            # the H's ink starts exactly `gap` after the ribbon
    d, _, m = word_at(WORD["text"], cap, x=tx, baseline=cy + cap / 2)
    assert abs(m["ink"][0] - (pad + mw + gap)) < 0.01 and m["ink"][1] > pad
    W, H = pad + mw + gap + (ix1 - ix0) + pad, mark_h + 2 * pad
    g = master_at(pad + mw / 2, cy, mark_h)
    defs, body = compose(mark_layers(g, THICK_SKINS[pal], pfx="lk", prec=2))
    body += f'<path d="{d}" fill="{ink}"/>'
    return svg_doc(f"{W:.2f}", f"{H:.2f}", defs, body, "Halo", vb=f"0 0 {W:.2f} {H:.2f}"), (W, H)


def step_lockup():
    svg, wh = lockup_svg("light", INK[0])
    write("logo/halo-lockup.svg", svg)
    svg, wh = lockup_svg("dark", INK[1])
    write("logo/halo-lockup-dark.svg", svg)
    s = 28 * 0.686 * 1.6 / LOCKUP_MARK                  # scale at which the wordmark is 28 px
    print(f"lockup: {wh[0]:.1f} x {wh[1]:.1f}; with a 28 px wordmark it is {wh[0] * s:.0f} px wide "
          f"({(wh[0] - 2 * (wh[1] - LOCKUP_MARK) / 2) * s:.0f} px without clear space)")


# ------------------------------------------------------------------ banner
GROUND_DARK, RULE_DARK = "#101412", "#2c322f"   # tokens.json color.ground / color.rule, dark
BANNER_TAG = ("Dictate into any app. Capture every meeting.", "Heard and written on this Mac.")


def step_banner():
    """README and social banner, Persuade surface: left-weighted on a 12-column grid, a Lydite plate
    with fine grain holding the thick mark (left 5 columns), the wordmark and one line of copy
    (right 7). No glow, no spotlight gradient, no gold rule: gold is the mark and nothing else."""
    W, H, M, GUT = 1600, 400, 40, 24
    rng = np.random.default_rng(11)
    colw = (W - 2 * M - 11 * GUT) / 12
    px0, py0, px1, py1 = M + 0.5, M + 0.5, round(M + 5 * colw + 4 * GUT) + 0.5, H - M - 0.5
    plate = rrect_d(px0, py0, px1 - px0, py1 - py0, 12)   # xl radius; half-pixel edges for a crisp rule
    a = np.asarray(rsvg(svg_doc(W, H, "", f'<path d="{plate}" fill="#fff"/>'), W, H))[:, :, 3] / 255.0
    col = np.ones((H, W, 3)) * hexrgb(GROUND_DARK)
    col = col * (1 - a[..., None]) + stone(col, rng) * a[..., None]   # grain on the plate only
    col += tpdf_noise(col.shape, rng, 1.0)
    img = Image.fromarray(np.clip(np.round(col), 0, 255).astype(np.uint8), "RGB").convert("RGBA")
    # the plate's 1 px rule edge, the thick mark centred in the plate
    body = f'<path d="{plate}" fill="none" stroke="{RULE_DARK}" stroke-width="1"/>'
    g = master_at((px0 + px1) / 2, H / 2, 232)
    defs, mk = compose(mark_layers(g, THICK_SKINS["dark"], pfx="bn"))
    body += mk
    # wordmark (ink) and two lines of copy (ink-2), 48 px right of the plate as in the system's hero
    tx = px1 + 48
    cap, base1 = 80, 196
    _, _, m1 = word_at(WORD["text"], cap)
    d1, _, m1 = word_at(WORD["text"], cap, x=tx - m1["ink"][0], baseline=base1)
    body += f'<path d="{d1}" fill="{INK[1]}"/>'
    for i, line in enumerate(BANNER_TAG):
        tag = dict(wght=400, wdth=100, tracking=0.0)
        _, _, m2 = word_at(line, 19, **tag)
        d2, _, _ = word_at(line, 19, x=tx - m2["ink"][0], baseline=base1 + 62 + i * 38, **tag)
        body += f'<path d="{d2}" fill="{INK_2[1]}"/>'
    img.alpha_composite(rsvg(svg_doc(W, H, defs, body), W, H))
    img.convert("RGB").save(OUT / "logo/halo-banner.png", optimize=True)


# ------------------------------------------------------------------ verify
APPEARANCES = ["Light", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]


def step_verify():
    """Render Halo.icon through Apple's own renderer and compile it with actool."""
    icon = OUT / "AppIcon/Halo.icon"
    pv = OUT / "AppIcon/previews"
    if pv.exists():
        shutil.rmtree(pv)
    pv.mkdir()
    for ap in APPEARANCES:
        r = subprocess.run([ICTOOL, str(icon), "--export-preview", "macOS", ap, "1024", "1024", "1",
                            str(pv / f"Halo-{ap}.png")], capture_output=True, text=True)
        assert r.returncode == 0, (ap, r.stdout, r.stderr)
        im = Image.open(pv / f"Halo-{ap}.png").convert("RGBA").resize((512, 512), Image.LANCZOS)
        im.save(pv / f"Halo-{ap}.png", optimize=True)
    # compile: .icon alone, deployment target macOS 26
    with tempfile.TemporaryDirectory(dir=TMP) as td:
        r = subprocess.run(["xcrun", "actool", "--compile", td, "--platform", "macosx",
                            "--minimum-deployment-target", "26.0", "--app-icon", "Halo",
                            "--output-partial-info-plist", f"{td}/partial.plist", str(icon)],
                           capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        made = sorted(os.listdir(td))
        assert "Assets.car" in made and "Halo.icns" in made, made
        print("actool OK:", made)


# ------------------------------------------------------------------ contact sheet
SYS = Path(os.environ.get("HALO_SYS_ICONS", "/nonexistent"))  # Apple icons for Dock context


def font(sz, weight="regular"):
    from PIL import ImageFont
    try:
        f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", sz)
        if weight == "semibold":
            try:
                f.set_variation_by_name("Semibold")
            except Exception:
                pass
        return f
    except Exception:
        return ImageFont.load_default()


def tile(im, size, bg, pad=0):
    t = Image.new("RGBA", size, bg)
    t.alpha_composite(im, ((size[0] - im.width) // 2, (size[1] - im.height) // 2))
    return t


def on(bg, im):
    b = Image.new("RGBA", im.size, bg)
    b.alpha_composite(im)
    return b


def nn(im, z):
    return im.resize((im.width * z, im.height * z), Image.NEAREST)


def tint(im, ink):
    c = Image.new("RGBA", im.size, ink)
    c.putalpha(im.getchannel("A"))
    return c


def step_sheet():
    from PIL import ImageDraw
    W, H = 2400, 3600
    # the sheet sits on the system's own grounds: Lydite page, Limestone and Lydite tiles
    BG, LAB, SUB = GROUND_DARK, INK[1], INK_2[1]
    LIME, LYD, SUNK_D = "#e9edeb", GROUND_DARK, "#202522"
    S = Image.new("RGBA", (W, H), BG)
    dr = ImageDraw.Draw(S)
    M = 56

    def label(x, y, t, sz=24, c=LAB, w="regular"):
        dr.text((x, y), t, font=font(sz, w), fill=c)

    label(M, 40, "Halo brand assets", 44, LAB, "semibold")
    label(M, 98, "The user's gold ribbon: one fitted centreline, an over/under crossing, champagne inner faces. "
          "One gold set (glossy, matte, template); every SVG passes lint_colors.py.", 22, SUB)

    # ---- row A: Liquid Glass icon + marks
    y = 160
    ic = Image.open(OUT / "AppIcon/previews/Halo-Light.png").convert("RGBA")
    S.alpha_composite(tile(ic, (640, 640), LIME), (M, y + 40))
    label(M, y, "App icon, Halo.icon (macOS 26, rendered by Apple's ictool)")
    tw = 500
    x = M + 640 + 36
    for name, svg, bg in (("halo-mark-thick.svg, on Lydite", "halo-mark-thick.svg", LYD),
                          ("halo-mark-thick-on-light.svg, on Limestone", "halo-mark-thick-on-light.svg", LIME),
                          ("halo-mark-mono.svg (master silhouette)", "halo-mark-mono.svg", "#f6f8f7")):
        im = rsvg(OUT / "logo" / svg, tw, tw)
        S.alpha_composite(tile(im, (tw + 40, 640), bg), (x, y + 40))
        label(x, y, name)
        x += tw + 40 + 36

    # ---- row B: appearances
    y = 870
    label(M, y, "Halo.icon appearances: Default, Dark, Clear light, Clear dark, Tinted light (system tint), Tinted dark (system tint) (ictool)")
    tw = 330
    for k, ap in enumerate(APPEARANCES):
        im = Image.open(OUT / f"AppIcon/previews/Halo-{ap}.png").convert("RGBA").resize((290, 290), Image.LANCZOS)
        bg = LIME if ap.endswith("Light") else SUNK_D
        S.alpha_composite(tile(im, (tw + 30, tw + 10), bg), (M + k * (tw + 48), y + 40))

    # ---- row C: Dock context + fallback sizes
    y = 1290
    label(M, y, ("Dock context (Notes, Voice Memos, Clock, Journal, Time Machine)" if SYS.is_dir() else "Dock size") + " at 128 and 64 px; light and dark desktops")
    ours = Image.open(OUT / "AppIcon/previews/Halo-Light.png").convert("RGBA")
    ours_d = Image.open(OUT / "AppIcon/previews/Halo-Dark.png").convert("RGBA")

    def glass_padded(im, s):  # Icon Composer canvas = body; pad to the 824/1024 grid
        b = int(round(s * 824 / 1024))
        out = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        out.alpha_composite(im.resize((b, b), Image.LANCZOS), ((s - b) // 2, (s - b) // 2))
        return out

    names = [n for n in ["Notes", "VoiceMemos", "Clock", None, "Journal", "Time_Machine"]
             if n is None or (SYS / f"{n}.png").exists()]
    yy = y + 40
    for desk, src in ((LIME, ours), (SUNK_D, ours_d)):
        for s_ in (128, 64):
            pad = s_ // 5
            row = Image.new("RGBA", (1160, s_ + 2 * pad), desk)
            xx = pad
            for n in names:
                if n is None:
                    im = glass_padded(src, s_)
                else:
                    im = Image.open(SYS / f"{n}.png").convert("RGBA").resize((s_, s_), Image.LANCZOS)
                row.alpha_composite(im, (xx, pad))
                xx += s_ + pad
            S.alpha_composite(row, (M, yy))
            yy += row.height + 8
    # fallback asset catalog sizes
    x0 = M + 1160 + 48
    label(x0, y, "AppIcon.appiconset fallback (pre-26): 1024, 128, 64, 32, 16 px; 32 and 16 use the optical small mark")
    ap = OUT / "AppIcon/AppIcon.appiconset"
    panel = Image.new("RGBA", (W - x0 - M, yy - y - 40 - 8), LIME)
    big = Image.open(ap / "icon_512x512@2x.png").convert("RGBA").resize((300, 300), Image.LANCZOS)
    panel.alpha_composite(big, (16, (panel.height - 300) // 2))
    xx = 340
    for f in ("icon_128x128.png", "icon_32x32@2x.png", "icon_32x32.png", "icon_16x16.png"):
        im = Image.open(ap / f).convert("RGBA")
        panel.alpha_composite(im, (xx, (panel.height - im.height) // 2))
        xx += im.width + 22
    for f, z in (("icon_32x32.png", 6), ("icon_16x16.png", 8)):
        im = nn(on(LIME, Image.open(ap / f).convert("RGBA")), z)
        panel.alpha_composite(im, (xx, (panel.height - im.height) // 2))
        xx += im.width + 22
    S.alpha_composite(panel, (x0, y + 40))

    # ---- row D: menu bar + floating bar glyphs + small marks
    y = yy + 40
    label(M, y, "Menu bar templates 16 / 18 / 22 pt + capturing dot; 1x (with 4x pixel zoom) and 2x, light and dark")
    mb = OUT / "MenuBar"
    yy = y + 40
    for barc, ink in (("#ECECEC", "#000000"), ("#29292B", "#FFFFFF")):
        for sc in (1, 2):
            Hh, Ww = 24 * sc, 150 * sc
            bar = Image.new("RGBA", (Ww, Hh), barc)
            xx = 8 * sc
            for n in ("16", "18", "22", "listening-18"):
                im = tint(Image.open(mb / f"halo-menubar-{n}{'@2x' if sc == 2 else ''}.png").convert("RGBA"), ink)
                bar.alpha_composite(im, (xx, (Hh - im.height) // 2))
                xx += im.width + 10 * sc
            strip = Image.new("RGBA", (1160, 24 * 4 + 16 if sc == 1 else 64), barc)
            strip.alpha_composite(bar, (12, (strip.height - Hh) // 2))
            if sc == 1:
                z = nn(bar.crop((0, 0, 130, 24)), 4)
                strip.alpha_composite(z, (340, (strip.height - z.height) // 2))
            S.alpha_composite(strip, (M, yy))
            yy += strip.height + 6
    # floating-bar glyphs in the bar's 28 pt well (2x): bar-tint, sunken well, label in ink
    x0 = M + 1160 + 48
    label(x0, y, "Floating-bar glyphs in the 28 pt well (2x and 1x): idle, listening, processing, paused")
    gp = Image.new("RGBA", (W - x0 - M, yy - y - 40 - 6), "#59625d")   # mid stone, so both bars show
    words ={"idle": "", "listening": "Listening", "processing": "Writing", "paused": "Paused"}
    for r_, (suf, tint_, well, ink) in enumerate((("-on-light", "#e2e7e4", "#dee3e1", INK[0]),
                                                  ("", "#202522", "#202522", INK[1]))):
        gx, gy = 20, 16 + r_ * 96
        for st in STATES:
            bw = 72 + (20 + int(dr.textlength(words[st], font=font(26)) if words[st] else 0))
            bar = Image.new("RGBA", (bw, 72), (0, 0, 0, 0))
            bd = ImageDraw.Draw(bar)
            bd.rounded_rectangle((0, 0, bw - 1, 71), radius=24, fill=tint_)
            bd.rounded_rectangle((8, 8, 63, 63), radius=16, fill=well)
            bar.alpha_composite(rsvg(OUT / f"Glyphs/halo-{st}{suf}.svg", 56), (8, 8))
            if words[st]:
                bd.text((76, 20), words[st], font=font(26), fill=ink)
            gp.alpha_composite(bar, (gx, gy))
            one = Image.new("RGBA", (28, 28), well)
            one.alpha_composite(rsvg(OUT / f"Glyphs/halo-{st}{suf}.svg", 28))
            gp.alpha_composite(one, (gx + bw + 8, gy + 22))
            gx += bw + 8 + 28 + 22
    S.alpha_composite(gp, (x0, y + 40))

    # ---- row E: lockups + banner + small marks
    y = yy + 36
    label(M, y, "Lockups (halo-lockup.svg, halo-lockup-dark.svg) and README banner (halo-banner.png)")
    lw, lh = (float(v) for v in re.search(r'viewBox="0 0 ([\d.]+) ([\d.]+)"',
                                          (OUT / "logo/halo-lockup.svg").read_text()).groups())
    lk = rsvg(OUT / "logo/halo-lockup.svg", 560, round(560 * lh / lw))
    S.alpha_composite(tile(lk, (600, 300), LIME), (M, y + 40))
    lk = rsvg(OUT / "logo/halo-lockup-dark.svg", 560, round(560 * lh / lw))
    S.alpha_composite(tile(lk, (600, 300), LYD), (M + 620, y + 40))
    bn = Image.open(OUT / "logo/halo-banner.png").convert("RGBA").resize((1040, 260), Image.LANCZOS)
    S.alpha_composite(bn, (M + 1240, y + 60))

    # ---- row F: palette
    y = y + 40 + 300 + 40
    label(M, y, "One gold set. Glossy on dark, top to bottom; glossy on light; faces; matte (dark, light) and neutrals")
    rows = [("glossy", SKINS["rich"]["base"]), ("on light", SKINS["onlight"]["base"]),
            ("faces", SKINS["rich"]["face"][1:] + SKINS["rich"]["under"]),
            ("matte", [(0, SIMPLE["dark"][0]), (0, SIMPLE["dark"][1]), (0, SIMPLE["light"][0]), (0, SIMPLE["light"][1]),
                       (0, BG_TOP), (0, BG_BOT), (0, BG_DARK), (0, INK[0]), (0, INK[1]), (0, INK_3[1])])]
    yy = y + 40
    for name, lst in rows:
        xx = M
        label(xx, yy + 18, name, 20, SUB)
        xx += 120
        for st in lst:
            c = st[1]
            dr.rounded_rectangle((xx, yy, xx + 180, yy + 56), radius=8, fill=c, outline=RULE_DARK)
            r, g_, b = hexrgb(c)
            lum = 0.2126 * r + 0.7152 * g_ + 0.0722 * b
            dr.text((xx + 12, yy + 17), c, font=font(19), fill=INK[0] if lum > 140 else INK[1])
            xx += 196
        yy += 70
    S = S.crop((0, 0, W, yy + 30))
    S.convert("RGB").save(OUT / "preview-sheet.png", optimize=True)


if __name__ == "__main__":
    steps = sys.argv[1:] or ["logo", "thick", "icon", "menubar", "glyphs", "lockup", "banner", "verify", "sheet"]
    for s in steps:
        print("==", s)
        globals()["step_" + s]()
