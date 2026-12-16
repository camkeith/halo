import AppKit
import CoreText
import Foundation

/// Struck latency figure: Martian Mono 11 in ink-2, with the thin space in SF Pro 11 (design.md 6.1, T29).
public enum LatencyFigure {
    public static let thinSpace = "\u{2009}"

    public static func attributed(seconds: Double) -> NSAttributedString {
        let formatted = TimerFormat.latency(seconds)
        let parts = formatted.split(separator: " ", omittingEmptySubsequences: false)
        let digits = parts.first.map(String.init) ?? formatted
        let unit = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : ""
        let line = NSMutableAttributedString()
        line.append(NSAttributedString(string: digits, attributes: [.font: monoFont()]))
        if !unit.isEmpty {
            line.append(NSAttributedString(string: thinSpace, attributes: [.font: sfFont()]))
            line.append(NSAttributedString(string: unit, attributes: [.font: monoFont()]))
        }
        return line
    }

    public static func width(seconds: Double) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributed(seconds: seconds))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    public static func postScriptNames(seconds: Double) -> [String] {
        let line = CTLineCreateWithAttributedString(attributed(seconds: seconds))
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        return runs.map { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] else { return "" }
            let ct = font as! CTFont
            return CTFontCopyPostScriptName(ct) as String
        }
    }

    private static func monoFont() -> NSFont {
        let ct = HaloFonts.ctFont(for: HaloTokens.Typography.monoMeta)
        let descriptor = CTFontCopyFontDescriptor(ct) as NSFontDescriptor
        return NSFont(descriptor: descriptor, size: HaloTokens.Typography.monoMeta.size)
            ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    }

    private static func sfFont() -> NSFont {
        NSFont.systemFont(ofSize: 11, weight: .regular)
    }
}
