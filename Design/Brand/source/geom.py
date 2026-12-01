"""Halo mark geometry.

One analytic centerline (C-infinity, no kinks), see Curve:

    x(s) = kx (sin 2s + b sin 4s + c sin 6s)
    y(s) = y0 (1 - flat (y0/H)^6),   y0 = ky (sin s + a sin 3s + e sin 5s)

(y up, origin at the crossing). Odd sine series only, so the mark is 180-degree and
mirror symmetric and the curvature is exactly zero at the crossing: the front strand
runs straight through the waist.

s in (pi/2, 3pi/2) is the OVER strand O (top apex, top-left, crossing, bottom-right,
bottom apex); s in (-pi/2, pi/2) is the UNDER strand U (bottom apex, bottom-left,
crossing, top-right, top apex), cut where it passes under O.

Ribbon edges are exact offsets of the centerline. The inner faces are crescents:
each counter minus an oblique contraction of itself toward its waist tip, so they
are broad on the light side, taper to nothing at the waist and can never loop.
Everything is emitted as cubic Beziers by adaptive Hermite interpolation (exact
positions and derivatives) and combined with Skia path booleans. No masks, clips
or filters anywhere.
"""
import math

import numpy as np
import pathops

PI = math.pi


class Curve:
    """x = kx (sin 2s + b sin 4s + c sin 6s);  y0 = ky (sin s + a sin 3s + e sin 5s)
    then the chamber ends are pressed flat:  y = y0 (1 - flat * (y0/H)^6).
    Odd sine series only, so: 180-degree symmetric, mirror symmetric, and zero
    curvature at the crossing (the front strand is straight through the waist)."""

    def __init__(self, W, H, a, b, c=0.0, e=0.0, flat=0.0):
        self.a, self.b, self.c, self.e, self.flat, self.H0 = a, b, c, e, flat, H
        ss = np.linspace(0, PI / 2, 40001)
        self.kx = W / np.max(np.abs(np.sin(2 * ss) + b * np.sin(4 * ss) + c * np.sin(6 * ss)))
        self.ky = H / (1 - a + e)

    def _y0(self, s):
        return self.ky * (math.sin(s) + self.a * math.sin(3 * s) + self.e * math.sin(5 * s))

    def _dy0(self, s):
        return self.ky * (math.cos(s) + 3 * self.a * math.cos(3 * s) + 5 * self.e * math.cos(5 * s))

    def p(self, s):
        y0 = self._y0(s)
        r = y0 / self.H0
        return np.array([self.kx * (math.sin(2 * s) + self.b * math.sin(4 * s) + self.c * math.sin(6 * s)),
                         y0 * (1 - self.flat * r ** 6)])

    def d1(self, s):
        y0 = self._y0(s)
        r = y0 / self.H0
        return np.array([self.kx * (2 * math.cos(2 * s) + 4 * self.b * math.cos(4 * s) + 6 * self.c * math.cos(6 * s)),
                         self._dy0(s) * (1 - 7 * self.flat * r ** 6)])

    def nl(self, s):
        """Unit left normal (y-up frame)."""
        d = self.d1(s)
        d = d / math.hypot(*d)
        return np.array([-d[1], d[0]])

    def crossing_deg(self):
        d = self.d1(0.0)
        return math.degrees(math.atan2(d[0], d[1]))


def trig_width(hc, hm, ha):
    """Smooth periodic half-width: hc at the crossing, hm at s = pi/4, ha at the apex."""
    c1 = (hc - ha) / 2
    c0 = ((hc + ha) / 2 + hm) / 2
    c2 = ((hc + ha) / 2 - hm) / 2
    return lambda s: c0 + c1 * math.cos(2 * s) + c2 * math.cos(4 * s)


# ------------------------------------------------------------------ fitting
def _deriv(F, s, e):
    return (F(s + e) - F(s - e)) / (2 * e)


def fit_run(F, s0, s1, tol=0.05, depth=0):
    """Cubic Beziers interpolating the parametric function F on [s0, s1]."""
    ds = s1 - s0
    e = abs(ds) * 1e-5
    P0, P3 = F(s0), F(s1)
    D0, D3 = _deriv(F, s0 + (e if ds > 0 else -e), e), _deriv(F, s1 - (e if ds > 0 else -e), e)
    seg = (P0, P0 + D0 * ds / 3, P3 - D3 * ds / 3, P3)
    err = 0.0
    for t in np.linspace(0.1, 0.9, 9):
        mt = 1 - t
        B = mt ** 3 * seg[0] + 3 * mt * mt * t * seg[1] + 3 * mt * t * t * seg[2] + t ** 3 * seg[3]
        err = max(err, float(np.hypot(*(B - F(s0 + t * ds)))))
    if err > tol and depth < 14:
        m = (s0 + s1) / 2
        return fit_run(F, s0, m, tol, depth + 1) + fit_run(F, m, s1, tol, depth + 1)
    return [seg]


def run(F, s0, s1, knots=(), tol=0.05):
    """fit_run split at the given interior knots (symmetry points)."""
    lo, hi = min(s0, s1), max(s0, s1)
    ks = sorted(set(round(k, 12) for k in knots if lo + 1e-9 < k < hi - 1e-9))
    if s1 < s0:
        ks = ks[::-1]
    pts = [s0] + ks + [s1]
    out = []
    for a, b in zip(pts[:-1], pts[1:]):
        out += fit_run(F, a, b, tol)
    return out


class Xf:
    """y-up geometry units -> SVG user units."""
    def __init__(self, cx, cy, k):
        self.cx, self.cy, self.k = cx, cy, k

    def __call__(self, p):
        return (self.cx + p[0] * self.k, self.cy - p[1] * self.k)


def to_path(contours, xf):
    """contours: list of lists of cubic segs (y-up). Straight joins between segs
    whose endpoints differ; each contour closed."""
    pa = pathops.Path()
    for segs in contours:
        pa.moveTo(*xf(segs[0][0]))
        last = segs[0][0]
        for s in segs:
            if np.hypot(*(s[0] - last)) > 1e-9:
                pa.lineTo(*xf(s[0]))
            pa.cubicTo(*xf(s[1]), *xf(s[2]), *xf(s[3]))
            last = s[3]
        pa.close()
    return pa


def rev(segs):
    return [tuple(reversed(s)) for s in reversed(segs)]


def band(F_left, F_right, s0, s1, knots=(), tol=0.05):
    """Closed contour between two edge functions over [s0, s1]."""
    L = run(F_left, s0, s1, knots, tol)
    R = run(F_right, s0, s1, knots, tol)
    return L + rev(R)


def op(a, b, kind):
    return pathops.op(a, b, {"union": pathops.PathOp.UNION, "diff": pathops.PathOp.DIFFERENCE,
                             "and": pathops.PathOp.INTERSECTION}[kind])


def union_all(paths):
    out = paths[0]
    for p in paths[1:]:
        out = op(out, p, "union")
    return out


def path_d(pa, prec=1):
    def f(v):
        s = f"{v:.{prec}f}".rstrip("0").rstrip(".")
        return "0" if s in ("-0", "") else s
    d = []
    for verb, pts in pa.segments:
        if verb == "moveTo":
            d.append("M" + " ".join(f"{f(x)} {f(y)}" for x, y in pts))
        elif verb == "lineTo":
            d.append("L" + " ".join(f"{f(x)} {f(y)}" for x, y in pts))
        elif verb == "curveTo":
            d.append("C" + " ".join(f"{f(x)} {f(y)}" for x, y in pts))
        elif verb == "qCurveTo":
            d.append("Q" + " ".join(f"{f(x)} {f(y)}" for x, y in pts))
        elif verb == "closePath":
            d.append("Z")
    return "".join(d)


# ------------------------------------------------------------------ the mark
KN = [k * PI / 4 for k in range(-4, 9)]  # symmetry knots


def xform(pa, fn):
    """Apply a point map (exactly affine for Beziers) to every point of a path."""
    out = pathops.Path()
    for verb, pts in pa.segments:
        q = [fn(np.array(pt)) for pt in pts]
        if verb == "moveTo":
            out.moveTo(*q[0])
        elif verb == "lineTo":
            out.lineTo(*q[0])
        elif verb == "curveTo":
            out.cubicTo(*q[0], *q[1], *q[2])
        elif verb == "qCurveTo":
            out.quadTo(*q[0], *q[1])
        elif verb == "closePath":
            out.close()
    return out


def oblique(T, u1, u2, s1, s2):
    """Affine map fixing T that scales by s1 along u1 and s2 along u2."""
    B = np.column_stack([u1, u2])
    M = B @ np.diag([s1, s2]) @ np.linalg.inv(B)
    return lambda q: T + M @ (q - T)


def build(p, xf):
    """Return dict of pathops paths in SVG units (see module doc)."""
    C = Curve(p["W"], p["H"], p["a"], p["b"], p.get("c", 0.0), p.get("e", 0.0), p.get("flat", 0.0))
    h = trig_width(p["hc"], p["hm"], p["ha"])
    tau, tw = p.get("taper", 0.0), p.get("taper_w", 0.3)
    tol = p.get("tol", 0.05)

    def edge(width, sign):
        return lambda s: C.p(s) + sign * width(s) * C.nl(s)

    # the under strand narrows a little toward its cut ends, on its OUTER side only,
    # so the break reads as a sliced, tapered end rather than a full-width chop
    def taper_w(sign):
        # left edge (+nl) is outer for s < 0, right edge (-nl) is outer for s > 0
        return lambda s: h(s) * (1 - tau * math.exp(-(s / tw) ** 2) * 0.5 * (1 - sign * math.tanh(s / 0.04)))

    O = to_path([band(edge(h, +1), edge(h, -1), PI / 2, 3 * PI / 2, KN, tol)], xf)
    U = to_path([band(edge(taper_w(+1), +1), edge(taper_w(-1), -1), -PI / 2, PI / 2, KN, tol)], xf)
    gw = lambda s: h(s) + p["gap"]
    G = to_path([band(edge(gw, +1), edge(gw, -1), PI - 0.7, PI + 0.7, (PI,), tol)], xf)
    Uc = op(U, G, "diff")
    bandp = op(O, Uc, "union")
    full = op(O, U, "union")

    # counters: area inside each centerline loop minus the (uncut) ribbon
    top = to_path([run(C.p, 0.0, PI, KN, tol)], xf)
    bot = to_path([run(C.p, PI, 2 * PI, KN, tol)], xf)
    Kt = op(top, full, "diff")
    Kb = op(bot, full, "diff")

    # waist tips of the counters (where the two inner edges meet on the axis)
    lo, hi = PI - 0.5, PI - 1e-6
    for _ in range(80):
        m = (lo + hi) / 2
        ex = (C.p(m) + C.nl(m) * h(m))[0]
        lo, hi = (m, hi) if ex < 0 else (lo, m)
    tip = C.p(lo) + C.nl(lo) * h(lo)
    Tt = np.array(xf((0.0, tip[1])))
    Tb = np.array(xf((0.0, -tip[1])))

    def svgdir(v):
        v = np.array([v[0], -v[1]])
        return v / np.hypot(*v)

    uO = svgdir(-C.d1(PI))   # over strand, from the waist up-left
    uU = svgdir(C.d1(0.0))   # under strand, from the waist up-right
    out = dict(curve=C, xf=xf, h=h, band=bandp, O=O, U=Uc, G=G, Kt=Kt, Kb=Kb, tip=(Tt, Tb))

    # crescent faces: counter minus an oblique contraction of itself toward its tip
    fx = p.get("faces", {})
    Uw = to_path([band(edge(lambda s: h(s) + p["gap"], +1), edge(lambda s: h(s) + p["gap"], -1),
                       -PI / 2, PI / 2, KN, tol)], xf)
    clear = op(G, Uw, "and")        # gap clearance around the under strand's cut ends

    def crescents(name):
        if name not in fx:
            return None, None, None
        (a1, a2), (b1, b2) = fx[name]
        At = xform(Kt, oblique(Tt, uO, uU, a1, a2))   # top: u1 = over arm (left)
        Ab = xform(Kb, oblique(Tb, -uU, -uO, b1, b2))  # bottom: u1 = under arm (left)
        ft = op(op(Kt, At, "diff"), clear, "diff")
        fb = op(op(Kb, Ab, "diff"), clear, "diff")
        out[name + "_t"], out[name + "_b"] = ft, fb
        return op(ft, fb, "union"), At, Ab

    light, lt, lb = crescents("light")
    under, ut, ub = crescents("under")
    if under is not None and light is not None:
        under = op(under, light, "diff")
        out["under_t"] = op(out["under_t"], light, "diff")
        out["under_b"] = op(out["under_b"], light, "diff")
    out["light"], out["under"] = light, under
    if light is not None and under is not None:
        out["counter_t"] = op(op(lt, ut, "and"), Kt, "and")
        out["counter_b"] = op(op(lb, ub, "and"), Kb, "and")
    parts = [bandp] + [x for x in (light, under) if x is not None]
    out["sil"] = union_all(parts)

    # warm cut-end shade: the part of U within shade_len of the gap edge
    L = p.get("shade_len", 0)
    if L:
        gl = lambda s: h(s) + p["gap"] + L
        GL = to_path([band(edge(gl, +1), edge(gl, -1), PI - 0.9, PI + 0.9, (PI,), tol)], xf)
        sides = []
        n = C.nl(PI)
        c0 = C.p(PI)
        for sg in (+1, -1):
            a0 = c0 + sg * n * (h(PI) + p["gap"])
            a1 = c0 + sg * n * (h(PI) + p["gap"] + L)
            sides.append((xf(a0), xf(a1)))
        sh = op(Uc, GL, "and")
        if light is not None:
            sh = op(sh, light, "diff") if p.get("shade_skip_faces") else sh
        out["shade"] = sh
        out["shade_axis"] = sides
    # elongated specular along the over strand at the crossing
    if "hl" in p:
        d, wmax, off = p["hl"]
        wf = lambda s: wmax * max(0.0, math.cos((s - PI) / d * PI / 2)) ** 1.5
        up = lambda s: C.p(s) + C.nl(s) * (off + wf(s))
        dn = lambda s: C.p(s) + C.nl(s) * (off - wf(s))
        out["hl"] = to_path([band(up, dn, PI - d, PI + d, (PI,), tol)], xf)
        out["hl_band"] = to_path([band(edge(h, +1), edge(h, -1), PI - d, PI + d, (PI,), tol)], xf)
        c = C.p(PI) + C.nl(PI) * off
        dv = C.d1(PI)
        out["hl_c"] = xf(c)
        out["hl_angle"] = -math.degrees(math.atan2(dv[1], dv[0]))
        out["hl_len"] = float(np.hypot(*(C.p(PI + d) - C.p(PI - d)))) / 2 * xf.k
    return out
