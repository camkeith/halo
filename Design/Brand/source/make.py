"""Build every Halo brand asset into Design/Brand (the folder above this one).

usage (from this folder; needs resvg, Xcode 26 for `verify`, cairo for the PDF):
  HALO_FONT=/path/to/Archivo.ttf DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib \
  uv run --with numpy --with skia-pathops --with pillow --with fonttools \
         --with uharfbuzz --with cairosvg python make.py [step ...]
steps: logo icon menubar glyphs lockup banner verify sheet (default: all)
env:   HALO_FONT        Archivo variable TTF (OFL, Google Fonts) for the wordmark
       HALO_SYS_ICONS   optional folder of Apple app icon PNGs for the Dock row of the sheet
       HALO_BRAND_OUT   output folder (default: the parent of this folder)
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

from brand import (MASTER, SIMPLE, SKINS, SMALL, arc_path, compose, mark_layers, place, ring_path, simple_mark,
                   squircle_path, stops, svg_doc)
from geom import path_d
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


# ------------------------------------------------------------------ app icon
# Big Sur grid: 1024 canvas, 824 body at 100 px, continuous corners r = 185.4
BODY, OFF, RAD = 824, 100, 185.4
BG_TOP, BG_BOT = "#2C2722", "#0D0B09"           # warm graphite
BG_TOP_DK, BG_BOT_DK = "#211D1A", "#070606"
GLOW = "#C99A45"
ICON_MARK = 0.64     # mark height / body height, large sizes
SMALL_MARK = 0.76    # optical small rendition


def hexrgb(h):
    h = h.lstrip("#")
    return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], np.float64)


def icon_background(N, rng, top=BG_TOP, bot=BG_BOT, glow=0.16):
    """Dithered float background for the squircle, N x N, plus its alpha mask."""
    s = N / 1024
    mask = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
                f'<path d="{squircle_path(OFF, OFF, BODY, BODY, RAD)}" fill="#fff"/></svg>', N)
    a = np.asarray(mask)[:, :, 3].astype(np.float64) / 255
    y = (np.arange(N) + 0.5)[:, None] / N
    t = np.clip((y * 1024 - OFF) / BODY, 0, 1)
    col = hexrgb(top)[None, None, :] * (1 - t[..., None]) + hexrgb(bot)[None, None, :] * t[..., None]
    col = np.broadcast_to(col, (N, N, 3)).copy()
    # soft warm lift behind the waist: the "halo" of light through the neck
    yy, xx = np.mgrid[0:N, 0:N]
    r = np.hypot((xx + 0.5) / s - 512, (yy + 0.5) / s - 512) / (BODY * 0.48)
    gl = glow * np.clip(1 - r, 0, 1) ** 2
    col = col * (1 - gl[..., None]) + hexrgb(GLOW)[None, None, :] * gl[..., None]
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
    sh = Image.new("RGBA", (N, N), (8, 5, 2, 0))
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
            {"appearance": "dark", "value": {"linear-gradient": [col(BG_TOP_DK), col(BG_BOT_DK)]}},
        ],
        "groups": [
            {
                "name": "Waist light",
                "layers": [layer("waist-highlight", files["hl"], glass=False, **{"blend-mode": "plus-lighter"},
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
    # listening state for the menu bar: same stroke weight ring around a smaller mark
    G, P, k = template_geom(18, pad_y=4, apex_px=1.5, side_px=1.45, gap_px=1.1)
    ring = ring_path(9, 9, 9, 7.5)
    body = (f'<path d="{path_d(G["band"], 3)}" fill="#000000"/>'
            f'<path d="{ring}" fill="#000000" fill-rule="evenodd"/>')
    p = write("MenuBar/halo-menubar-listening-18.svg",
              svg_doc(18, 18, "", body, "Halo menu bar template, listening, 18 pt"))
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
GLYPH = 22
GLYPH_GOLD = SIMPLE["dark"]
RING_R, RING_W = 10.2, 1.5


def glyph_mark():
    G, P, k = template_geom(GLYPH, pad_y=4, apex_px=2, side_px=1.75, gap_px=1.3)
    return G


def glyph_svgs():
    """Return {state: (color_svg, template_svg)}."""
    G = glyph_mark()
    d = path_d(G["band"], 3)
    a, b = GLYPH_GOLD
    x0, y0, x1, y1 = tight_bounds(G["band"])
    gold = (f'<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.2f}" x2="0" y2="{y1:.2f}">'
            f'{stops([(0, a), (1, b)])}</linearGradient>')
    ringgold = (f'<linearGradient id="r" gradientUnits="userSpaceOnUse" x1="0" y1="0.8" x2="0" y2="21.2">'
                f'{stops([(0, a), (1, b)])}</linearGradient>')
    # sweep head: bright at the leading end, fading along the tail
    sweep = (f'<linearGradient id="sw" gradientUnits="userSpaceOnUse" x1="3.5" y1="16" x2="20" y2="7">'
             f'{stops([(0, a, 0), (0.55, a, 0.55), (1, "#FFF3D2", 1)])}</linearGradient>')
    ring = ring_path(11, 11, RING_R + RING_W / 2, RING_R - RING_W / 2)
    rot = 'transform="rotate(90 11 11)"'
    out = {}
    out["idle"] = (svg_doc(GLYPH, GLYPH, gold, f'<path d="{d}" fill="url(#g)"/>', "Halo, idle"),
                   svg_doc(GLYPH, GLYPH, "", f'<path d="{d}" fill="#000000"/>', "Halo, idle"))
    out["listening"] = (
        svg_doc(GLYPH, GLYPH, gold + ringgold + sweep,
                f'<path d="{ring}" fill="url(#r)" fill-rule="evenodd" opacity="0.45"/>'
                f'<path d="{arc_path(11, 11, RING_R, RING_W, -110, 60)}" fill="url(#sw)"/>'
                f'<path d="{d}" fill="url(#g)"/>', "Halo, listening"),
        svg_doc(GLYPH, GLYPH, "",
                f'<path d="{ring}" fill="#000000" fill-rule="evenodd" opacity="0.3"/>'
                f'<path d="{arc_path(11, 11, RING_R, RING_W, -110, 60)}" fill="#000000"/>'
                f'<path d="{d}" fill="#000000"/>', "Halo, listening"))
    # processing: light settling into the lower chamber, plus a short spinner arc (no track)
    sand = path_d(G["Kb"], 3)
    out["processing"] = (
        svg_doc(GLYPH, GLYPH, gold + ringgold,
                f'<path d="{sand}" fill="url(#g)" opacity="0.55"/>'
                f'<path d="{arc_path(11, 11, RING_R, RING_W, 20, 110)}" fill="url(#r)"/>'
                f'<path d="{d}" fill="url(#g)"/>', "Halo, processing"),
        svg_doc(GLYPH, GLYPH, "",
                f'<path d="{sand}" fill="#000000" opacity="0.45"/>'
                f'<path d="{arc_path(11, 11, RING_R, RING_W, 20, 110)}" fill="#000000"/>'
                f'<path d="{d}" fill="#000000"/>', "Halo, processing"))
    # paused: the hourglass laid on its side (sand stops; it becomes the infinity sign)
    muted = (f'<linearGradient id="m" gradientUnits="userSpaceOnUse" x1="0" y1="{y0:.2f}" x2="0" y2="{y1:.2f}">'
             f'{stops([(0, "#CDBB97"), (1, "#8F7A57")])}</linearGradient>')
    out["paused"] = (svg_doc(GLYPH, GLYPH, muted, f'<path d="{d}" fill="url(#m)" {rot}/>', "Halo, paused"),
                     svg_doc(GLYPH, GLYPH, "", f'<path d="{d}" fill="#000000" opacity="0.6" {rot}/>', "Halo, paused"))
    return out


def step_glyphs():
    d = OUT / "Glyphs"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    for state, (col, tpl) in glyph_svgs().items():
        write(f"Glyphs/halo-{state}.svg", col)
        write(f"Glyphs/halo-{state}-template.svg", tpl)


# ------------------------------------------------------------------ lockup
INK_LIGHT, INK_DARK = "#1A1816", "#F2EFE9"
WORD = dict(text="HALO", wght=440, wdth=125, tracking=0.20)


def lockup_svg(skin, ink, mark_h=240):
    from wordmark import word
    pad = round(mark_h * 0.25)
    g = master_at(0, 0, mark_h)
    x0, y0, x1, y1 = tight_bounds(g["sil"])
    mw = x1 - x0
    cap = mark_h * 0.30
    # size the font so the cap height equals `cap`
    _, _, m = word(WORD["text"], 100, WORD["wght"], WORD["wdth"], WORD["tracking"])
    size = 100 * cap / m["cap"]
    gap = mark_h * 0.26
    tx = pad + mw + gap
    base = pad + mark_h / 2 + cap / 2
    d, adv, _ = word(WORD["text"], size, WORD["wght"], WORD["wdth"], WORD["tracking"], x=tx, baseline=base)
    W = round(tx + adv + pad)
    H = round(mark_h + 2 * pad)
    g = master_at(pad + mw / 2, pad + mark_h / 2, mark_h)
    defs, body = compose(mark_layers(g, skin, pfx="lk"))
    body += f'<path d="{d}" fill="{ink}"/>'
    return svg_doc(W, H, defs, body, "Halo"), (W, H)


def step_lockup():
    svg, wh = lockup_svg("onlight", INK_LIGHT)
    write("logo/halo-lockup.svg", svg)
    svg, wh = lockup_svg("rich", INK_DARK)
    write("logo/halo-lockup-dark.svg", svg)


# ------------------------------------------------------------------ banner
def step_banner():
    from wordmark import word
    W, H = 1600, 400
    rng = np.random.default_rng(11)
    # background: warm near-black with a soft lift behind the mark, dithered
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float64)
    base = hexrgb("#0C0B0A")[None, None, :] * np.ones((H, W, 1))
    top = np.clip(1 - yy / H, 0, 1)[..., None] * (hexrgb("#16130F") - hexrgb("#0C0B0A"))[None, None, :]
    col = base + top
    mx, my = 376, 200
    r = np.hypot((xx - mx) / 1.0, (yy - my) / 1.0) / 420
    gl = 0.20 * np.clip(1 - r, 0, 1) ** 2.2
    col = col * (1 - gl[..., None]) + hexrgb("#B8873E")[None, None, :] * gl[..., None]
    col += tpdf_noise(col.shape, rng, 1.0)
    img = Image.fromarray(np.clip(np.round(col), 0, 255).astype(np.uint8), "RGB").convert("RGBA")
    # marketing glow behind the ribbon (blur allowed here, never in the icon source)
    mark_h = 288
    g = master_at(mx, my, mark_h)
    sil = rsvg(svg_doc(W, H, "", f'<path d="{path_d(g["sil"], 1)}" fill="#D9A752"/>'), W, H)
    glow = sil.filter(ImageFilter.GaussianBlur(34))
    glow.putalpha(glow.getchannel("A").point(lambda v: int(v * 0.55)))
    img.alpha_composite(glow)
    defs, body = compose(mark_layers(g, "rich", pfx="bn"))
    # wordmark + tagline
    tx = 596
    _, _, m = word(WORD["text"], 100, WORD["wght"], WORD["wdth"], WORD["tracking"])
    size = 100 * 74 / m["cap"]
    d1, adv1, _ = word(WORD["text"], size, WORD["wght"], WORD["wdth"], WORD["tracking"], x=tx, baseline=196)
    tag = "Dictate into any app. Capture every meeting. All on your Mac."
    d2, adv2, _ = word(tag, 27, 400, 100, 0.0, x=tx + 2, baseline=262)
    rule_y = 222
    body += f'<path d="{d1}" fill="{INK_DARK}"/>'
    body += (f'<linearGradient id="bn-rule" gradientUnits="userSpaceOnUse" x1="{tx}" y1="0" x2="{tx + 460}" y2="0">'
             f'{stops([(0, "#C99A4E", 0.9), (1, "#C99A4E", 0)])}</linearGradient>'
             f'<rect x="{tx}" y="{rule_y}" width="460" height="1.5" fill="url(#bn-rule)"/>')
    body += f'<path d="{d2}" fill="#B9B2A6"/>'
    fg = rsvg(svg_doc(W, H, defs, body), W, H)
    img.alpha_composite(fg)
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
    BG, LAB, SUB = "#141315", "#D9D4CC", "#8E887F"
    S = Image.new("RGBA", (W, H), BG)
    dr = ImageDraw.Draw(S)
    M = 56

    def label(x, y, t, sz=24, c=LAB, w="regular"):
        dr.text((x, y), t, font=font(sz, w), fill=c)

    label(M, 40, "Halo  brand assets", 44, "#F2EFE9", "semibold")
    label(M, 98, "Gold ribbon hourglass: one analytic curve, an over/under crossing, broad champagne inner faces.  "
          "All vector sources are filter-free SVG.", 22, SUB)

    # ---- row A: Liquid Glass icon + marks
    y = 160
    ic = Image.open(OUT / "AppIcon/previews/Halo-Light.png").convert("RGBA")
    S.alpha_composite(tile(ic, (640, 640), "#E7E3DC"), (M, y + 40))
    label(M, y, "App icon, Halo.icon (macOS 26, rendered by Apple's ictool)")
    tw = 500
    x = M + 640 + 36
    for name, svg, bg in (("halo-mark.svg on dark", "halo-mark.svg", "#0E0D0C"),
                          ("halo-mark-on-light.svg on white", "halo-mark-on-light.svg", "#FFFFFF"),
                          ("halo-mark-mono.svg (single color)", "halo-mark-mono.svg", "#F4F2EE")):
        im = rsvg(OUT / "logo" / svg, tw, tw)
        S.alpha_composite(tile(im, (tw + 40, 640), bg), (x, y + 40))
        label(x, y, name)
        x += tw + 40 + 36

    # ---- row B: appearances
    y = 870
    label(M, y, "Halo.icon appearances: Default, Dark, Clear light, Clear dark, Tinted light, Tinted dark (ictool)")
    tw = 330
    for k, ap in enumerate(APPEARANCES):
        im = Image.open(OUT / f"AppIcon/previews/Halo-{ap}.png").convert("RGBA").resize((290, 290), Image.LANCZOS)
        bg = "#E7E3DC" if ap.endswith("Light") else "#2A2A2E"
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
    for desk, src in (("#E9E4DB", ours), ("#2B2B31", ours_d)):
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
    panel = Image.new("RGBA", (W - x0 - M, yy - y - 40 - 8), "#E7E3DC")
    big = Image.open(ap / "icon_512x512@2x.png").convert("RGBA").resize((300, 300), Image.LANCZOS)
    panel.alpha_composite(big, (16, (panel.height - 300) // 2))
    xx = 340
    for f in ("icon_128x128.png", "icon_32x32@2x.png", "icon_32x32.png", "icon_16x16.png"):
        im = Image.open(ap / f).convert("RGBA")
        panel.alpha_composite(im, (xx, (panel.height - im.height) // 2))
        xx += im.width + 22
    for f, z in (("icon_32x32.png", 6), ("icon_16x16.png", 8)):
        im = nn(on("#E7E3DC", Image.open(ap / f).convert("RGBA")), z)
        panel.alpha_composite(im, (xx, (panel.height - im.height) // 2))
        xx += im.width + 22
    S.alpha_composite(panel, (x0, y + 40))

    # ---- row D: menu bar + floating bar glyphs + small marks
    y = yy + 40
    label(M, y, "Menu bar templates 16 / 18 / 22 pt + listening; 1x (with 4x pixel zoom) and 2x, light and dark bars")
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
    # floating bar glyphs on dark glass capsule
    x0 = M + 1160 + 48
    label(x0, y, "Floating-bar glyphs: idle, listening, processing, paused (22 pt; 1x, 2x and 4x)")
    gp = Image.new("RGBA", (W - x0 - M, yy - y - 40 - 6), "#2B2A2E")
    gx = 24
    for st in ("idle", "listening", "processing", "paused"):
        cap = Image.new("RGBA", (200, 52), (0, 0, 0, 0))
        cd = ImageDraw.Draw(cap)
        cd.rounded_rectangle((0, 0, 199, 51), radius=26, fill="#17161A", outline="#3A383E", width=1)
        g2 = rsvg(OUT / f"Glyphs/halo-{st}.svg", 44)
        cap.alpha_composite(g2, (6, 4))
        cd.text((60, 14), st.capitalize(), font=font(19), fill="#D9D4CC")
        gp.alpha_composite(cap, (gx, 18))
        g1 = rsvg(OUT / f"Glyphs/halo-{st}.svg", 22)
        gp.alpha_composite(g1, (gx + 6, 86))
        g4 = rsvg(OUT / f"Glyphs/halo-{st}.svg", 88)
        gp.alpha_composite(g4, (gx + 60, 84))
        gx += 236
    S.alpha_composite(gp, (x0, y + 40))

    # ---- row E: lockups + banner + small marks
    y = yy + 36
    label(M, y, "Lockups (halo-lockup.svg, halo-lockup-dark.svg) and README banner (halo-banner.png)")
    lk = rsvg(OUT / "logo/halo-lockup.svg", 560, 262)
    S.alpha_composite(tile(lk, (600, 300), "#F5F4F1"), (M, y + 40))
    lk = rsvg(OUT / "logo/halo-lockup-dark.svg", 560, 262)
    S.alpha_composite(tile(lk, (600, 300), "#121113"), (M + 620, y + 40))
    bn = Image.open(OUT / "logo/halo-banner.png").convert("RGBA").resize((1040, 260), Image.LANCZOS)
    S.alpha_composite(bn, (M + 1240, y + 60))

    # ---- row F: palette
    y = y + 40 + 300 + 40
    label(M, y, "Gold, master (dark and mid surfaces), top to bottom; on-light ramp; faces; neutrals")
    rows = [("base", SKINS["rich"]["base"]), ("on-light", SKINS["onlight"]["base"]),
            ("face", SKINS["rich"]["face"] + SKINS["rich"]["under"]),
            ("ui", [(0, SIMPLE["dark"][0]), (0, SIMPLE["dark"][1]), (0, SIMPLE["light"][0]), (0, SIMPLE["light"][1]),
                    (0, BG_TOP), (0, BG_BOT), (0, INK_LIGHT), (0, INK_DARK), (0, "#6B4212"), (0, "#8A5A1E")])]
    yy = y + 40
    for name, lst in rows:
        xx = M
        label(xx, yy + 18, name, 20, SUB)
        xx += 120
        for st in lst:
            c = st[1]
            dr.rounded_rectangle((xx, yy, xx + 180, yy + 56), radius=8, fill=c, outline="#2E2D31")
            r, g_, b = hexrgb(c)
            lum = 0.2126 * r + 0.7152 * g_ + 0.0722 * b
            dr.text((xx + 12, yy + 17), c.upper(), font=font(19), fill="#1A1816" if lum > 140 else "#F2EFE9")
            xx += 196
        yy += 70
    S = S.crop((0, 0, W, yy + 30))
    S.convert("RGB").save(OUT / "preview-sheet.png", optimize=True)


if __name__ == "__main__":
    steps = sys.argv[1:] or ["logo", "icon", "menubar", "glyphs", "lockup", "banner", "verify", "sheet"]
    for s in steps:
        print("==", s)
        globals()["step_" + s]()
