import CoreGraphics
import Foundation

/// The one silhouette family that wraps the notch (improve-notch-island D2, report 17 §2.2).
///
/// Shape-local coordinates: origin at (cx, top), x right, y down; the housing is `[−N/2, N/2] × [0, H]`.
/// Every path has the same nine elements, so Core Animation can interpolate any two shapes: move to the
/// left ear tip, left ear (concave cubic), left wall, bottom-left corner (convex cubic), bottom edge,
/// bottom-right corner, right wall, right ear, close along the screen edge. Walls are always vertical.
public enum SilhouettePath {
    /// Cubic control distance for a quarter circle.
    public static let k: CGFloat = 0.5522847498

    /// The four parameters after the clamps, in order: w ≥ N/2 + o; d ≥ H; e ≤ d/2; r ≤ min(w, d − e);
    /// then w and d snap up to the device pixel (rounding up keeps every earlier clamp true).
    public static func clamped(
        w: CGFloat, d: CGFloat, e: CGFloat, r: CGFloat, metrics: NotchMetrics
    ) -> (w: CGFloat, d: CGFloat, e: CGFloat, r: CGFloat) {
        let scale = max(1, metrics.scale)
        var w = max(w, metrics.n / 2 + HaloTokens.Island.overdraw)
        var d = max(d, metrics.h)
        var e = min(max(0, e), d / 2)
        var r = min(max(0, r), w, d - e)
        w = snapUp(w, scale: scale)
        d = snapUp(d, scale: scale)
        e = min(e, d / 2)
        r = min(r, w, d - e)
        return (w, d, e, r)
    }

    /// Builds the nine-element path in shape-local coordinates.
    public static func make(w: CGFloat, d: CGFloat, e: CGFloat, r: CGFloat, metrics: NotchMetrics) -> CGPath {
        let s = clamped(w: w, d: d, e: e, r: r, metrics: metrics)
        let (w, d, e, r) = (s.w, s.d, s.e, s.r)
        let path = CGMutablePath()
        // 1. Left ear tip on the screen edge.
        path.move(to: CGPoint(x: -w - e, y: 0))
        // 2. Left ear: concave quarter circle centred at (−w − e, e).
        path.addCurve(
            to: CGPoint(x: -w, y: e), control1: CGPoint(x: -w - e + k * e, y: 0),
            control2: CGPoint(x: -w, y: e - k * e))
        // 3. Left wall.
        path.addLine(to: CGPoint(x: -w, y: d - r))
        // 4. Bottom-left corner: convex quarter circle centred at (−w + r, d − r).
        path.addCurve(
            to: CGPoint(x: -w + r, y: d), control1: CGPoint(x: -w, y: d - r + k * r),
            control2: CGPoint(x: -w + r - k * r, y: d))
        // 5. Bottom edge.
        path.addLine(to: CGPoint(x: w - r, y: d))
        // 6. Bottom-right corner.
        path.addCurve(
            to: CGPoint(x: w, y: d - r), control1: CGPoint(x: w - r + k * r, y: d),
            control2: CGPoint(x: w, y: d - r + k * r))
        // 7. Right wall.
        path.addLine(to: CGPoint(x: w, y: e))
        // 8. Right ear: concave quarter circle centred at (w + e, e).
        path.addCurve(
            to: CGPoint(x: w + e, y: 0), control1: CGPoint(x: w, y: e - k * e),
            control2: CGPoint(x: w + e - k * e, y: 0))
        // 9. Close along the screen edge.
        path.closeSubpath()
        return path
    }

    /// The path for `shape` in its family: the membrane form when `membrane` is true (or, when nil, when the shape
    /// has a swell or a tilt), otherwise the nine-element form (add-notch-membrane M7).
    public static func make(_ shape: NotchShape, membrane: Bool? = nil, metrics: NotchMetrics) -> CGPath {
        if membrane ?? shape.usesMembraneForm { return makeMembrane(shape: shape, metrics: metrics) }
        return make(w: shape.w, d: shape.d, e: shape.e, r: shape.r, metrics: metrics)
    }

    /// The membrane's per-side clamps (add-notch-membrane M7): the left wall at w − tilt and the right at w + tilt,
    /// each at least N/2 + o and snapped up to the device pixel; then D2's depth, ear and corner clamps against the
    /// narrower side.
    public static func clampedMembrane(_ shape: NotchShape, metrics: NotchMetrics) -> (
        left: CGFloat, right: CGFloat, d: CGFloat, e: CGFloat, r: CGFloat
    ) {
        let scale = max(1, metrics.scale)
        let floor = metrics.n / 2 + HaloTokens.Island.overdraw
        let left = snapUp(max(shape.w - shape.tilt, floor), scale: scale)
        let right = snapUp(max(shape.w + shape.tilt, floor), scale: scale)
        let d = snapUp(max(shape.d, metrics.h), scale: scale)
        let e = min(max(0, shape.e), d / 2)
        let r = min(max(0, shape.r), min(left, right), d - e)
        return (left, right, d, e, r)
    }

    /// The membrane form (add-notch-membrane M3, M7): D2's nine elements with the bottom edge replaced by
    /// `NotchMembrane.edgeSegments` line segments, 48 elements in all. The lower edge between the corners is
    /// y(x) = d + A · t(x) · exp(−((x − X) / σ)²), with the taper t(x) = smoothstep(min(x − a, b − x) / taper), so it
    /// meets the corners flat and never rises above d. With no swell and no tilt it draws the nine-element outline.
    public static func makeMembrane(shape: NotchShape, metrics: NotchMetrics) -> CGPath {
        let s = clampedMembrane(shape, metrics: metrics)
        let (l, rw, d, e, r) = (s.left, s.right, s.d, s.e, s.r)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -l - e, y: 0))
        path.addCurve(
            to: CGPoint(x: -l, y: e), control1: CGPoint(x: -l - e + k * e, y: 0), control2: CGPoint(x: -l, y: e - k * e)
        )
        path.addLine(to: CGPoint(x: -l, y: d - r))
        path.addCurve(
            to: CGPoint(x: -l + r, y: d), control1: CGPoint(x: -l, y: d - r + k * r),
            control2: CGPoint(x: -l + r - k * r, y: d))
        let a = -l + r
        let b = rw - r
        let count = NotchMembrane.edgeSegments
        for index in 1...count {
            let x = a + (b - a) * CGFloat(index) / CGFloat(count)
            let y = index == count ? d : NotchMembrane.lowerEdge(x: x, from: a, to: b, d: d, shape: shape)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addCurve(
            to: CGPoint(x: rw, y: d - r), control1: CGPoint(x: rw - r + k * r, y: d),
            control2: CGPoint(x: rw, y: d - r + k * r))
        path.addLine(to: CGPoint(x: rw, y: e))
        path.addCurve(
            to: CGPoint(x: rw + e, y: 0), control1: CGPoint(x: rw, y: e - k * e),
            control2: CGPoint(x: rw + e - k * e, y: 0))
        path.closeSubpath()
        return path
    }

    /// The hit test (D6): the point and bands are shape-local; the path may already be in panel coordinates.
    public static func contains(
        _ point: CGPoint, in path: CGPath, excluding coveredBands: [CGRect] = [], toPath: CGAffineTransform = .identity
    ) -> Bool {
        guard !coveredBands.contains(where: { $0.contains(point) }) else { return false }
        return path.contains(point.applying(toPath), using: .winding)
    }

    private static func snapUp(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale - 1e-6).rounded(.up) / scale
    }
}
