"""The launch artwork: the README banners and the social preview, from one set of drawn parts.

One story, told with parts the app has: a sentence is said and typed, Ask answers from a meeting, a note
and that dictation, and the people map joins them. Gold is the mark, the citations and the hallmark, and
nothing else. Every color is a token (Design/System/tokens.json), read here, never typed in.

Sizes are in the points a reader sees; make.py renders them at twice that. SF Pro and New York are the
Mac's own fonts (the app draws its interface in them), so this step runs on a Mac. Archivo and Martian
Mono are the copies the app bundles.
"""
import json
from functools import lru_cache
from pathlib import Path

import uharfbuzz as hb
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

from brand import MASTER, THICK_SMALL, compose, mark_layers, place, rrect_d, simple_mark, svg_doc

ROOT = Path(__file__).resolve().parents[3]
BUNDLED = ROOT / "Packages/HaloUI/Sources/HaloUI/Resources/Fonts"
TOKENS = json.loads((ROOT / "Design/System/tokens.json").read_text())
FACES = {
    "sf": Path("/System/Library/Fonts/SFNS.ttf"),                # human words and controls
    "serif": Path("/System/Library/Fonts/NewYork.ttf"),          # machine-written words
    "archivo": BUNDLED / "Archivo[wdth,wght].ttf",               # the brand's display voice
    "mono": BUNDLED / "MartianMono[wdth,wght].ttf",              # times and hallmarks
}
MARKS = {"dark": "glass", "light": "glass-onlight"}


@lru_cache(maxsize=None)
def _font(face, axes):
    font = hb.Font(hb.Face(FACES[face].read_bytes()))
    font.set_variations(dict(axes))
    return font


def shape(text, size, face="sf", wght=400, tracking=0.0):
    """(svg path d at the origin, width) for `text` at `size` points."""
    axes = {"wght": wght}
    if face == "archivo":
        axes["wdth"] = 112
    elif face == "mono":
        axes["wdth"] = 87.5
    else:
        axes["opsz"] = min(28, max(17, size)) if face == "sf" else max(12, size)
    if face == "sf" and size < 17:
        tracking -= 0.008                          # as the system tracks its text sizes
    font = _font(face, tuple(sorted(axes.items())))
    buf = hb.Buffer()
    buf.add_str(text)
    buf.guess_segment_properties()
    hb.shape(font, buf, {"kern": True, "liga": True})
    sc = size / font.face.upem
    pen = SVGPathPen(None, lambda v: f"{v:.2f}".rstrip("0").rstrip("."))
    x = 0.0
    for info, pos in zip(buf.glyph_infos, buf.glyph_positions):
        font.draw_glyph_with_pen(info.codepoint, TransformPen(pen, (sc, 0, 0, -sc, x + pos.x_offset * sc, 0)))
        x += pos.x_advance * sc + tracking * size
    return pen.getCommands(), x - tracking * size


class Art:
    """One picture: a size, an appearance, and the parts drawn so far."""

    def __init__(self, w, h, look):
        self.w, self.h, self.look = w, h, look
        self.defs, self.body, self.n = [], [], 0

    def c(self, token):
        return TOKENS["color"][token][self.look]

    def box(self, x, y, w, h, r=0, fill=None, stroke=None):
        i = 0.25 if stroke else 0                  # a half-point rule, whole on a 2x pixel
        self.body.append(f'<path d="{rrect_d(x + i, y + i, w - 2 * i, h - 2 * i, r)}" fill="{self.c(fill) if fill else "none"}"'
                         + (f' stroke="{self.c(stroke)}" stroke-width="{2 * i}"' if stroke else "") + "/>")

    def line(self, pts, token, w=1.0, dash=None):
        d = "M" + "L".join(f"{x:.2f} {y:.2f}" for x, y in pts)
        self.body.append(f'<path d="{d}" fill="none" stroke="{self.c(token)}" stroke-width="{w}"'
                         + (f' stroke-dasharray="{dash}"' if dash else "") + "/>")

    def text(self, x, y, s, size, token="ink", align="left", **kw):
        d, w = shape(s, size, **kw)
        x -= {"left": 0, "center": w / 2, "right": w}[align]
        self.body.append(f'<path transform="translate({x:.2f} {y:.2f})" d="{d}" fill="{self.c(token)}"/>')
        return x + w

    def mark(self, cx, cy, height):
        """The thick hourglass, glossy: 64 points and larger only."""
        self.n += 1
        defs, body = compose(mark_layers(place(MASTER, cx, cy, height), MARKS[self.look], pfx=f"m{self.n}"))
        self.defs.append(defs)
        self.body.append(body)

    def glyph(self, cx, cy, height):
        """The thick small master in matte gold, for a hallmark."""
        self.n += 1
        defs, body = simple_mark(place(THICK_SMALL, cx, cy, height, "band"), self.look, pfx=f"g{self.n}")
        self.defs.append(defs)
        self.body.append(body)

    def svg(self):
        return svg_doc(self.w, self.h, "".join(self.defs), "".join(self.body), "Halo")


# ---------------------------------------------------------------- parts
def kind(a, what, x, y, on=False, s=1.0):
    """A node as the Graph draws it: a person, a company, a meeting, a note, a dictation."""
    ink, w = a.c("ink"), 1.2 * s
    fill = ink if on else a.c("surface")
    st = f'fill="{fill}" stroke="{ink}" stroke-width="{w}" stroke-linejoin="round"'
    if what == "person":
        a.body.append(f'<circle cx="{x}" cy="{y}" r="{6 * s}" {st}/>')
    elif what == "dictation":
        a.body.append(f'<circle cx="{x}" cy="{y}" r="{3.2 * s}" fill="{ink}"/>')
    elif what == "meeting":
        a.body.append(f'<path d="{rrect_d(x - 8 * s, y - 4.8 * s, 16 * s, 9.6 * s, 4.8 * s)}" {st}/>')
    elif what == "company":
        pts = "L".join(f"{x + dx * s:.2f} {y + dy * s:.2f}" for dx, dy in
                       ((0, -7), (6.1, -3.5), (6.1, 3.5), (0, 7), (-6.1, 3.5), (-6.1, -3.5)))
        a.body.append(f'<path d="M{pts}Z" {st}/>')
    elif what == "note":
        l, t, r, b, f = x - 5 * s, y - 6.4 * s, x + 5 * s, y + 6.4 * s, 3.6 * s
        a.body.append(f'<path d="M{l} {t}H{r - f}L{r} {t + f}V{b}H{l}Z" {st}/>'
                      f'<path d="M{r - f} {t}V{t + f}H{r}" fill="none" stroke="{ink}" stroke-width="{w}"/>')


def headline(a, x, y, size, lead, align="left"):
    for i, s in enumerate(("Say it once.", "Your Mac remembers.")):
        a.text(x, y + i * lead, s, size, face="archivo", wght=560, tracking=-0.015, align=align)


def typed(a, x, y, size):
    """What the hold of a key gives: the sentence, in whatever app has the cursor."""
    k = size * 2.1
    a.box(x, y, k, k, 6, "sunken", "border")
    a.text(x + k / 2, y + k / 2 + size * 0.3, "fn", size * 0.86, "ink-2", "center", wght=500)
    tx = x + k + size * 0.8
    end = a.text(tx, y + k / 2 + size * 0.36, "Can you send Jon the deck on Friday?", size)
    a.line([(end + 2, y + k / 2 - size * 0.62), (end + 2, y + k / 2 + size * 0.62)], "ink", 1.2)


def cite(a, x, base, n, size):
    """A numbered citation after a claim; returns where the next word starts."""
    h, w = size * 1.16, size * 1.16
    y = base - size * 0.94
    a.box(x, y, w, h, 3, "gold-wash")
    a.text(x + w / 2, base - size * 0.08, str(n), size * 0.62, "gold-ink", "center", face="mono", wght=500)
    return x + w


def ask(a, x, y, w, size=14.0, pad=16):
    """A question, the answer with a citation after each claim, and the three things it came from."""
    q = "What did we decide about the launch?"
    s = size * 0.9
    _, qw = shape(q, s)
    a.box(x + w - pad - qw - 22, y + pad, qw + 22, s * 2.2, s * 1.1, "sunken")
    a.text(x + w - pad - 11, y + pad + s * 1.45, q, s, align="right")
    base = y + pad + s * 2.2 + size * 1.95
    lead = size * 1.5
    left = x + pad
    a.text(left, base, "You moved it to Tuesday, so support", size, face="serif")
    e = a.text(left, base + lead, "has one more day.", size, face="serif")
    e = cite(a, e + 4, base + lead, 1, size)
    e = cite(a, e + 3, base + lead, 2, size)
    e = a.text(left, base + 2 * lead, "Jon gets the deck on Friday.", size, face="serif")
    cite(a, e + 4, base + 2 * lead, 3, size)
    row, top = size * 1.62, base + 2 * lead + size * 1.0
    for i, (what, name, label) in enumerate((("meeting", "Launch review", "Meeting"), ("note", "Launch plan", "Note"),
                                             ("dictation", "Can you send Jon the deck…", "Dictation"))):
        ry = top + i * row
        a.line([(left, ry), (x + w - pad, ry)], "rule", 0.5)
        mid = ry + row / 2
        a.text(left + 1, mid + size * 0.23, str(i + 1), size * 0.66, "gold-ink", face="mono", wght=500)
        kind(a, what, left + size * 1.75, mid, s=size / 17)
        room = w - 2 * pad - size * 3.5 - shape(label, size * 0.78)[1]
        while shape(name, size * 0.86)[1] > room:
            name = name.rsplit(" ", 1)[0] + "…"
        a.text(left + size * 2.75, mid + size * 0.3, name, size * 0.86)
        a.text(x + w - pad, mid + size * 0.27, label, size * 0.78, "ink-2", "right")
    return top + 3 * row


def people(a, x, y, w, h, size=11.5):
    """Jon on the map, joined to the notes, meetings and company that name him."""
    cx, cy = x + w / 2, y + h * 0.42
    l, r, up, down = x + w * 0.16, x + w * 0.84, y + h * 0.15, y + h * 0.63
    spots = (("note", "Launch plan", l, up), ("meeting", "Kickoff", l, down),
             ("meeting", "Launch review", r, up), ("company", "Northwind", r, down))
    for _, _, nx, ny in spots:
        a.line([(cx, cy), (nx, ny)], "border", 1)
    for what, name, nx, ny in spots:
        kind(a, what, nx, ny, s=size / 12.5)
        a.text(nx, ny + size * 1.6, name, size * 0.94, "ink-2", "center")
    kind(a, "person", cx, cy, on=True, s=size / 10)
    a.text(cx, cy + size * 1.85, "Jon", size * 1.05, "ink", "center", wght=600)


def hallmark(a, x, y, size, text="on this Mac"):
    d, w = shape(text, size, face="mono", wght=400)
    h = size * 2
    a.box(x, y, w + size * 2.9, h, 4, "sunken")
    a.glyph(x + size * 1.15, y + h / 2, 14)
    a.text(x + size * 2.2, y + h / 2 + size * 0.36, text, size, "gold-ink", face="mono", wght=400)


def panel(a, x, y, w, h, size, graph=0):
    """The window: Ask over the map, when there is room for the map."""
    a.box(x, y, w, h, 12, "surface", "rule")
    end = ask(a, x, y, w, size)
    hallmark(a, x + 16, end + size * 0.7, size * 0.72)
    top = y + h - graph
    assert end + size * 2.14 + 7 <= top, f"the panel needs {end + size * 2.14 + 7 - top:.0f} points more"
    if graph:
        a.body.append(f'<path d="M{x + 0.5} {top}H{x + w - 0.5}V{y + h - 12}a11.5 11.5 0 0 1 -11.5 11.5H{x + 12}'
                      f'a11.5 11.5 0 0 1 -11.5 -11.5Z" fill="{a.c("strata-band-b")}"/>')
        a.line([(x + 0.5, top), (x + w - 0.5, top)], "rule", 0.5)
        people(a, x + 14, top + 4, w - 28, graph - 8)


# ---------------------------------------------------------------- the three shapes
def wide(look):
    """The README's banner, 830 points wide."""
    a = Art(830, 364, look)
    a.box(0, 0, a.w, a.h, 12, "ground")        # round on GitHub's own page color
    a.text(36, 66, "Halo", 26, face="archivo", wght=520, tracking=-0.01)
    headline(a, 36, 139, 27, 32)
    for i, s in enumerate(("Type by voice in any app. Keep meetings,", "notes and people, and ask about them.")):
        a.text(36, 201 + i * 21, s, 14.5, "ink-2")
    typed(a, 36, 284, 14.5)
    a.mark(424, 182, 224)
    panel(a, 516, 20, 294, 324, 13.5, graph=98)
    return a


def phone(look):
    """The README's banner at phone width, where the wide one's words would be too small."""
    a = Art(360, 624, look)
    a.box(0, 0, a.w, a.h, 12, "ground")
    a.text(20, 46, "Halo", 23, face="archivo", wght=520, tracking=-0.01)
    for i, s in enumerate(("Say it once.", "Your Mac", "remembers.")):
        a.text(20, 94 + i * 32, s, 28, face="archivo", wght=560, tracking=-0.015)
    a.mark(278, 108, 176)
    typed(a, 20, 212, 15)
    panel(a, 16, 258, 328, 350, 15, graph=100)
    return a


def social(look):
    """GitHub's social preview, 1280 by 640 pixels, often shown at half that or less. One is uploaded."""
    a = Art(640, 320, look)
    a.box(0, 0, a.w, a.h, 0, "ground")
    a.mark(64, 94, 108)
    a.text(114, 109, "Halo", 44, face="archivo", wght=520, tracking=-0.01)
    headline(a, 29, 192, 27, 32)
    typed(a, 29, 250, 14.3)
    panel(a, 350, 40, 262, 240, 13)
    return a


# file name: (drawing, appearances)
SHAPES = {"banner": (wide, ("dark", "light")), "banner-phone": (phone, ("dark", "light")), "social": (social, ("dark",))}
