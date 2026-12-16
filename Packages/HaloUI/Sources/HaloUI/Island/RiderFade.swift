import CoreGraphics
import Foundation

/// Wing-content fade under the housing during `land` and `retract` (design.md §5, review 2).
///
/// `opacity = clamp((d − g) / (0.5 × (d₀ − g)), 0, 1)²`
/// where `d` is the distance from the housing edge to the rider's outer edge, `d0` that distance
/// when the move began, and `g` the width of the farthest glyph.
public enum RiderFade {
    /// Opacity for the current outer-edge distance.
    public static func opacity(d: CGFloat, d0: CGFloat, g: CGFloat) -> CGFloat {
        let span = 0.5 * (d0 - g)
        guard span > 1e-6 else { return d > g ? 1 : 0 }
        let linear = max(0, min(1, (d - g) / span))
        return linear * linear
    }

    /// True when a retract/land should snap home and hide (within 1 pt of home).
    public static func shouldSnapHome(distanceFromHome: CGFloat) -> Bool {
        abs(distanceFromHome) <= 1
    }
}
