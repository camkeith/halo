import AppKit
import CoreGraphics
import Foundation

/// Waist-outward ribbon masks for the island meter (owner decision 20). Both strands of a lobe share one level.
public enum MeterRibbon {
    public static let box = CGSize(width: 18, height: 18)

    /// Draws the 45% ghost and the gold fill from the waist outward. `low` is the upper lobe, `high` the lower.
    public static func image(low: CGFloat, high: CGFloat, scale: CGFloat = 2) -> CGImage? {
        let width = Int(box.width * scale)
        let height = Int(box.height * scale)
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(origin: .zero, size: box))

        let ribbon = scaledRibbon()
        let bounds = ribbon.boundingBox
        let waist = bounds.midY
        draw(ribbon, opacity: HaloTokens.Island.ghostOpacity, in: context)
        drawLobe(ribbon, from: waist, upward: true, fraction: low, in: context)
        drawLobe(ribbon, from: waist, upward: false, fraction: high, in: context)
        return context.makeImage()
    }

    private static func scaledRibbon() -> CGPath {
        let source = HourglassPath.ribbon()
        let canvas = HourglassPath.canvas
        guard canvas > 0 else { return source }
        var transform = CGAffineTransform(scaleX: box.width / canvas, y: box.height / canvas)
        return source.copy(using: &transform) ?? source
    }

    private static func draw(_ path: CGPath, opacity: CGFloat, in context: CGContext) {
        context.saveGState()
        context.addPath(path)
        context.setFillColor(mark(opacity: opacity))
        context.fillPath()
        context.restoreGState()
    }

    private static func drawLobe(
        _ path: CGPath, from waist: CGFloat, upward: Bool, fraction: CGFloat, in context: CGContext
    ) {
        let amount = max(0, min(1, fraction))
        guard amount > 0 else { return }
        let bounds = path.boundingBox
        let reach = (upward ? bounds.maxY - waist : waist - bounds.minY) * amount
        let band =
            upward
            ? CGRect(x: bounds.minX - 1, y: waist, width: bounds.width + 2, height: max(reach, 0.5))
            : CGRect(x: bounds.minX - 1, y: waist - max(reach, 0.5), width: bounds.width + 2, height: max(reach, 0.5))
        context.saveGState()
        context.clip(to: band)
        context.addPath(path)
        context.setFillColor(mark(opacity: 1))
        context.fillPath()
        context.restoreGState()
    }

    private static func mark(opacity: CGFloat) -> CGColor {
        var color = NSColor.black
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            color = HaloTokens.Color.markLight.nsColor.withAlphaComponent(opacity)
        }
        return color.cgColor
    }
}
