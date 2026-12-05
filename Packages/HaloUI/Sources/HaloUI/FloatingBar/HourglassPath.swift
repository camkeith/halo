import CoreGraphics
import Foundation

/// The thick app-icon ribbon, sampled once from the brand masters (`HourglassSamples`).
public enum HourglassPath {
    public static let canvas: CGFloat = HourglassSamples.canvas

    /// The ribbon outline, y up, in the `canvas` box. Three loops: the front strand and the two
    /// ends of the back strand, open at the waist.
    public static func ribbon() -> CGPath {
        let path = CGMutablePath()
        for samples in [HourglassSamples.over, HourglassSamples.underLow, HourglassSamples.underHigh] {
            addLoop(samples, to: path)
        }
        return path
    }

    /// The figure-eight centerline, closed, in the same box as `ribbon()`.
    public static func centerline() -> CGPath {
        let path = CGMutablePath()
        let points = pairs(HourglassSamples.centerline)
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }

    /// Widths and the centerline length, measured from the samples.
    public static func metrics() -> HourglassMetrics {
        let ribbon = ribbonPoints()
        let line = pairs(HourglassSamples.centerline)
        var length: CGFloat = 0
        if line.count > 1 {
            for index in 1..<line.count {
                let dx = line[index].x - line[index - 1].x
                let dy = line[index].y - line[index - 1].y
                length += hypot(dx, dy)
            }
        }
        let minY = ribbon.map(\.y).min() ?? 0
        let maxY = ribbon.map(\.y).max() ?? 0
        return HourglassMetrics(
            lobeWidth: width(of: ribbon, fraction: 0.25, minY: minY, maxY: maxY),
            waistWidth: width(of: ribbon, fraction: 0.5, minY: minY, maxY: maxY),
            centerlineLength: length,
            centerlineMinY: line.map(\.y).min() ?? 0,
            centerlineMaxY: line.map(\.y).max() ?? 0,
            ribbonHeight: maxY - minY)
    }

    private static func ribbonPoints() -> [CGPoint] {
        [HourglassSamples.over, HourglassSamples.underLow, HourglassSamples.underHigh].flatMap(pairs)
    }

    private static func width(of points: [CGPoint], fraction: CGFloat, minY: CGFloat, maxY: CGFloat) -> CGFloat {
        let y = minY + (maxY - minY) * fraction
        let near = points.filter { abs($0.y - y) < 0.55 }
        guard let low = near.map(\.x).min(), let high = near.map(\.x).max() else { return 0 }
        return high - low
    }

    private static func addLoop(_ samples: [CGFloat], to path: CGMutablePath) {
        let points = pairs(samples)
        guard let first = points.first else { return }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
    }

    static func pairs(_ raw: [CGFloat]) -> [CGPoint] {
        stride(from: 0, to: raw.count, by: 2).map { CGPoint(x: raw[$0], y: raw[$0 + 1]) }
    }
}

/// Measured shape of the sampled ribbon. The lobes are wider than the waist.
public struct HourglassMetrics: Equatable, Sendable {
    public var lobeWidth: CGFloat
    public var waistWidth: CGFloat
    public var centerlineLength: CGFloat
    public var centerlineMinY: CGFloat
    public var centerlineMaxY: CGFloat
    public var ribbonHeight: CGFloat
}
