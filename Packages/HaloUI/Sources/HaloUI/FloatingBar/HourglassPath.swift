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
