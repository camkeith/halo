"""Outline a word in Archivo (OFL, variable) to SVG path data, shaped with HarfBuzz."""
import io
import os
from functools import lru_cache
from pathlib import Path

import uharfbuzz as hb
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

FONT = Path(os.environ.get("HALO_FONT", Path(__file__).parent / "fonts" / "Archivo.ttf"))


@lru_cache(maxsize=None)
def _instance(wght, wdth):
    vf = TTFont(FONT)
    st = instancer.instantiateVariableFont(vf, {"wght": wght, "wdth": wdth})
    buf = io.BytesIO()
    st.save(buf)
    data = buf.getvalue()
    return TTFont(io.BytesIO(data)), data


def word(text, size, wght=500, wdth=125, tracking=0.0, x=0.0, baseline=0.0, features=None):
    """Return (svg path d, advance width, metrics dict) for `text` at font `size` px.
    tracking is in em (added after every glyph but the last)."""
    tt, data = _instance(wght, wdth)
    upem = tt["head"].unitsPerEm
    face = hb.Face(data)
    font = hb.Font(face)
    buf = hb.Buffer()
    buf.add_str(text)
    buf.guess_segment_properties()
    hb.shape(font, buf, features or {"kern": True, "liga": True})
    gs = tt.getGlyphSet()
    order = tt.getGlyphOrder()
    sc = size / upem
    pen = SVGPathPen(gs, lambda v: f"{v:.2f}".rstrip("0").rstrip("."))
    bp = BoundsPen(gs)
    cx = 0.0
    n = len(buf.glyph_infos)
    for i, (info, pos) in enumerate(zip(buf.glyph_infos, buf.glyph_positions)):
        name = order[info.codepoint]
        xf = (sc, 0, 0, -sc, x + (cx + pos.x_offset) * sc, baseline - pos.y_offset * sc)
        gs[name].draw(TransformPen(pen, xf))
        gs[name].draw(TransformPen(bp, xf))
        cx += pos.x_advance
        if i < n - 1:
            cx += tracking * upem
    os2 = tt["OS/2"]
    m = dict(cap=os2.sCapHeight * sc, xh=os2.sxHeight * sc, asc=tt["hhea"].ascent * sc, desc=tt["hhea"].descent * sc,
             ink=bp.bounds)  # (x0, y0, x1, y1) of the outlines in SVG units (y down)
    return pen.getCommands(), cx * sc, m
