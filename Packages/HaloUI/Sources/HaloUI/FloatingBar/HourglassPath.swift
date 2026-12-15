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

    /// The thick master's silhouette (the ribbon with its inner faces, the glossy mark's base layer), y up and scaled
    /// to the box of `ribbon()`: y from 0 to 18, centred on x 9. Read from the bundled `halo-mark-thick.svg`, so a
    /// large live mark keeps the glossy mark's weight. Nil if the file cannot be read.
    public static func silhouette() -> CGPath? {
        cachedSilhouette
    }

    // The transformed copy is immutable; Core Graphics does not declare CGPath Sendable.
    nonisolated(unsafe) private static let cachedSilhouette: CGPath? = {
        guard let url = Bundle.module.url(forResource: "halo-mark-thick", withExtension: "svg", subdirectory: "Brand"),
            let svg = try? String(contentsOf: url, encoding: .utf8),
            let match = svg.firstMatch(of: /<path d="([^"]*)" fill="url\(#halo-gold\)"/)
        else { return nil }
        let raw = parse(String(match.1))
        let box = raw.boundingBoxOfPath
        guard box.height > 0 else { return nil }
        let k = canvas / box.height
        // The SVG is y down: flip it and centre it in the ribbon's box.
        var transform = CGAffineTransform(
            a: k, b: 0, c: 0, d: -k, tx: canvas / 2 - box.midX * k, ty: canvas / 2 + box.midY * k)
        return raw.copy(using: &transform)
    }()

    /// Absolute `M`, `L`, `C` and `Z` with space-separated numbers, the only path syntax the brand generator writes.
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = "M"
        var numbers: [CGFloat] = []
        var token = ""
        func take() {
            if let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
            let p = { (i: Int) in CGPoint(x: numbers[i], y: numbers[i + 1]) }
            switch (command, numbers.count) {
            case ("M", 2):
                path.move(to: p(0))
                command = "L"
            case ("L", 2):
                path.addLine(to: p(0))
            case ("C", 6):
                path.addCurve(to: p(4), control1: p(0), control2: p(2))
            default:
                return
            }
            numbers.removeAll()
        }
        for character in d {
            if character == "Z" {
                take()
                path.closeSubpath()
            } else if character.isLetter {
                take()
                command = character
            } else if character == " " {
                take()
            } else {
                token.append(character)
            }
        }
        take()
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

    /// Stroke width, in the 18 pt box, that reaches every point of the sampled ribbon from the centerline.
    /// The authored streak head (2.4 pt) is wider than this, so the mask clips a full segment.
    static let ribbonCoverWidth: CGFloat = coverWidth(of: ribbon())

    /// Stroke width, in the 18 pt box, that reaches every point of the thick silhouette from the centerline.
    /// The lobes and inner faces sit farther from the centerline than the sampled ribbon.
    static let silhouetteCoverWidth: CGFloat = {
        guard let outline = silhouette() else { return ribbonCoverWidth }
        return coverWidth(of: outline)
    }()

    /// How much a writing streak drawn on the thick silhouette must grow, relative to the 18 pt widths.
    /// The head stays wider than the outline it runs through, and the tail keeps the same fraction of the head.
    static let writingStreakGrowth: CGFloat = {
        guard ribbonCoverWidth > 0, ribbonCoverWidth.isFinite, silhouetteCoverWidth.isFinite else { return 1 }
        return max(1, silhouetteCoverWidth / ribbonCoverWidth)
    }()

    /// The widest stroke, centered on the centerline, that the outline still reaches past.
    private static func coverWidth(of path: CGPath) -> CGFloat {
        let line = pairs(HourglassSamples.centerline)
        let walk = OutlineWalk()
        path.applyWithBlock { walk.take($0) }
        var radius: CGFloat = 0
        for point in walk.points {
            radius = max(radius, distance(point, to: line))
        }
        return radius * 2
    }

    /// Samples an outline. A class so the path walk can append without the type-checker stalling on a closure.
    private final class OutlineWalk {
        var points: [CGPoint] = []
        private var current = CGPoint.zero
        private var subpathStart = CGPoint.zero

        func take(_ element: UnsafePointer<CGPathElement>) {
            let item = element.pointee
            switch item.type {
            case .moveToPoint:
                current = item.points[0]
                subpathStart = current
                points.append(current)
            case .addLineToPoint:
                let end = item.points[0]
                points.append(midpoint(current, end))
                points.append(end)
                current = end
            case .addQuadCurveToPoint:
                addQuad(from: current, control: item.points[0], to: item.points[1])
                current = item.points[1]
            case .addCurveToPoint:
                addCurve(from: current, c1: item.points[0], c2: item.points[1], to: item.points[2])
                current = item.points[2]
            case .closeSubpath:
                points.append(midpoint(current, subpathStart))
                current = subpathStart
            @unknown default:
                break
            }
        }

        private func addQuad(from start: CGPoint, control: CGPoint, to end: CGPoint) {
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let u = 1 - t
                points.append(
                    CGPoint(
                        x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                        y: u * u * start.y + 2 * u * t * control.y + t * t * end.y))
            }
        }

        private func addCurve(from start: CGPoint, c1: CGPoint, c2: CGPoint, to end: CGPoint) {
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let u = 1 - t
                let w0 = u * u * u
                let w1 = 3 * u * u * t
                let w2 = 3 * u * t * t
                let w3 = t * t * t
                points.append(
                    CGPoint(
                        x: w0 * start.x + w1 * c1.x + w2 * c2.x + w3 * end.x,
                        y: w0 * start.y + w1 * c1.y + w2 * c2.y + w3 * end.y))
            }
        }

        private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
    }

    private static func distance(_ point: CGPoint, to line: [CGPoint]) -> CGFloat {
        guard line.count > 1 else { return 0 }
        var best = CGFloat.greatestFiniteMagnitude
        for index in 1..<line.count {
            let start = line[index - 1]
            let end = line[index]
            let dx = end.x - start.x
            let dy = end.y - start.y
            let lengthSquared = dx * dx + dy * dy
            let t =
                lengthSquared > 0
                ? min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared))
                : 0
            best = min(best, hypot(start.x + dx * t - point.x, start.y + dy * t - point.y))
        }
        return best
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
