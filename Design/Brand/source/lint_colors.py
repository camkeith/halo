"""brandConformance lint: every colour in Design/Brand must come from the one gold set.

usage: python3 lint_colors.py [--tokens PATH] [BRAND_DIR]      (stdlib only; exit 1 on failure)

Rule (Design/System/tokens.json "brandConformance.lint", DESIGN.md "One gold set, three
renditions"): every colour in Design/Brand/**/*.svg is a token value, a logoRamp stop, or a
ramp interpolation with OKLCH chroma <= 0.090 and lightness <= #f0e7ca.

"Ramp interpolation" is checked literally: the colour must lie on the logo ramp (the OKLab
polyline through logoRamp.stops) to within RAMP_TOL, which is about twice the error of
rounding a ramp colour to 8-bit hex. Every brandConformance.skinColours value passes at 0.0015.

Also checked, from DESIGN.md "Construction rules": in files drawn for dark grounds, no gold is
darker than #5f390d (glossy) or #9e763e (matte). Neutral tokens (ink-3 and the like) are not gold
and are exempt from that floor. Halo.icon/icon.json fills are checked the same way as SVG colours.
#000000 is allowed as the template-image colour (tokens.json gold.template: the system tints it).
"""
import json
import math
import re
import sys
from fnmatch import fnmatch
from pathlib import Path

HERE = Path(__file__).resolve().parent
RAMP_TOL = 0.004       # OKLab distance to the ramp polyline
CHROMA_MAX = 0.090
NEUTRAL_CHROMA = 0.012  # anything below this is a neutral, never gold

# dark-ground files and the darkest gold allowed in them (DESIGN.md: glossy #5f390d, matte #9e763e)
DARK_FLOORS = [
    ("logo/halo-mark.svg", "#5f390d"),
    ("logo/halo-mark-thick.svg", "#5f390d"),
    ("logo/halo-mark-small.svg", "#9e763e"),
    ("logo/halo-mark-thick-small.svg", "#9e763e"),
    ("logo/halo-lockup-dark.svg", "#5f390d"),   # the thick mark: the icon's glossy layers
    ("AppIcon/Halo.icon/Assets/*.svg", "#5f390d"),
    ("Glyphs/halo-*.svg", "#9e763e"),
]
LIGHT_SUFFIXES = ("-on-light.svg", "-template.svg")

HEX = re.compile(r"(?<!url\()#([0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b")   # not a url(#id) reference
PAINT_ATTR = re.compile(r'\b(fill|stroke|stop-color|flood-color|lighting-color|color)\s*[=:]\s*"?([^";>]+)')
SRGB = re.compile(r'"(srgb|display-p3|extended-srgb|extended-gray|gray-gamma-22|extended-linear-srgb):([0-9.,\s]+)"')
OK_PAINT = {"none", "currentcolor", "inherit", "transparent"}


def hexnorm(h):
    h = h.lstrip("#").lower()
    if len(h) == 3:
        h = "".join(c * 2 for c in h)
    return "#" + h


def _lin(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def oklab(h):
    h = hexnorm(h)
    r, g, b = (_lin(int(h[i:i + 2], 16) / 255) for i in (1, 3, 5))
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l, m, s = (math.copysign(abs(x) ** (1 / 3), x) for x in (l, m, s))
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def chroma(p):
    return math.hypot(p[1], p[2])


def tokens_palette(tok):
    """Exact colours the design system defines (never the brandConformance 'from' values)."""
    allowed = {"#000000": "template colour"}
    for name, v in tok["color"].items():
        for k in ("light", "dark", "lightHC", "darkHC"):
            if k in v:
                allowed.setdefault(hexnorm(v[k]), name)
    gold = tok["gold"]
    for k in ("light", "dark", "lightHC", "darkHC"):
        for h in gold["matte"][k]:
            allowed.setdefault(hexnorm(h), "gold.matte")
    for k in ("highlightCap", "darkGroundFloor"):
        allowed.setdefault(hexnorm(gold["glossy"][k]), "gold.glossy")
    for h in tok["logoRamp"]["stops"]:
        allowed.setdefault(hexnorm(h), "logoRamp")
    for k, v in tok["appIcon"].items():
        if isinstance(v, str) and v.startswith("#"):
            allowed.setdefault(hexnorm(v), "appIcon." + k)
    return allowed


class Checker:
    def __init__(self, tok):
        self.allowed = tokens_palette(tok)
        self.ramp = [oklab(h) for h in tok["logoRamp"]["stops"]]
        self.cap_L = oklab(tok["gold"]["glossy"]["highlightCap"])[0]

    def ramp_dist(self, p):
        best = 9.0
        for a, b in zip(self.ramp[:-1], self.ramp[1:]):
            ab = [b[i] - a[i] for i in range(3)]
            ap = [p[i] - a[i] for i in range(3)]
            t = max(0.0, min(1.0, sum(x * y for x, y in zip(ab, ap)) / sum(x * x for x in ab)))
            best = min(best, math.dist(p, [a[i] + t * ab[i] for i in range(3)]))
        return best

    def problem(self, h, floor=None):
        """None if the colour conforms, else a short reason."""
        h = hexnorm(h)
        p = oklab(h)
        is_gold = chroma(p) >= NEUTRAL_CHROMA
        if floor and is_gold and p[0] < oklab(floor)[0] - 1e-6:
            return f"darker than {floor} on a dark ground (L {p[0]:.3f})"
        if h in self.allowed:
            return None
        if chroma(p) > CHROMA_MAX + 1e-6:
            return f"chroma {chroma(p):.4f} > {CHROMA_MAX}"
        if p[0] > self.cap_L + 1e-6:
            return f"lighter than the #f0e7ca cap (L {p[0]:.3f})"
        d = self.ramp_dist(p)
        if d > RAMP_TOL:
            return f"not a token and off the logo ramp (OKLab distance {d:.4f})"
        return None


def floor_for(rel):
    if rel.endswith(LIGHT_SUFFIXES):
        return None
    for pat, fl in DARK_FLOORS:
        if fnmatch(rel, pat):
            return fl
    return None


def srgb_hex(comps):
    vals = [float(x) for x in comps.replace(" ", "").split(",") if x]
    if len(vals) in (1, 2):          # gray, alpha
        vals = [vals[0]] * 3
    return "#" + "".join(f"{round(max(0.0, min(1.0, v)) * 255):02x}" for v in vals[:3])


def lint(brand_dir, tok):
    ck = Checker(tok)
    results = []
    files = sorted(brand_dir.rglob("*.svg")) + sorted(brand_dir.rglob("icon.json"))
    for f in files:
        rel = f.relative_to(brand_dir).as_posix()
        if "/source/" in "/" + rel:
            continue
        text = f.read_text()
        floor = floor_for(rel)
        bad, seen = [], set()
        if f.suffix == ".svg":
            for m in HEX.finditer(text):
                seen.add(hexnorm(m.group(0)))
            for m in PAINT_ATTR.finditer(text):
                v = m.group(2).strip().lower()
                if v.startswith(("#", "url(")) or v in OK_PAINT:
                    continue
                bad.append((v, "colour not written as #rrggbb"))
        else:
            for m in SRGB.finditer(text):
                if m.group(1) not in ("srgb", "extended-srgb", "extended-gray", "gray-gamma-22"):
                    bad.append((m.group(0), "colour space other than sRGB"))
                    continue
                seen.add(srgb_hex(m.group(2)))
        for h in sorted(seen):
            why = ck.problem(h, floor)
            if why:
                bad.append((h, why))
        results.append((rel, sorted(seen), bad))
    return results


def main(argv):
    tokens = HERE.parent.parent / "System" / "tokens.json"
    brand = HERE.parent
    args = list(argv)
    if "--tokens" in args:
        i = args.index("--tokens")
        tokens = Path(args[i + 1])
        del args[i:i + 2]
    if args:
        brand = Path(args[0])
    tok = json.loads(Path(tokens).read_text())
    res = lint(brand, tok)
    n_svg = sum(1 for r in res if r[0].endswith(".svg"))
    fails = [r for r in res if r[2]]
    for rel, seen, bad in res:
        if bad:
            print(f"FAIL {rel}")
            for h, why in bad:
                print(f"       {h}: {why}")
        else:
            print(f"ok   {rel}  {' '.join(seen)}")
    svg_fail = sum(1 for r in fails if r[0].endswith(".svg"))
    print(f"\nSVG: {n_svg - svg_fail}/{n_svg} pass; icon.json: "
          f"{sum(1 for r in res if r[0].endswith('.json') and not r[2])}/"
          f"{sum(1 for r in res if r[0].endswith('.json'))} pass")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
