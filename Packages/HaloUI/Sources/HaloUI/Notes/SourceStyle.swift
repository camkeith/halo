import AppKit

extension NSAttributedString.Key {
    /// A code or quote line's place in its block, drawn by `NoteLayoutFragment` as a
    /// `sunken` fill with lg 8 corners: a `NoteBlockDecoration` raw value.
    static let haloBlockDecoration = NSAttributedString.Key("io.github.camkeith.halo.blockDecoration")
    /// An inline token fill with sm 4 corners (tags, code spans, highlights): a `NoteInlineFill` raw value.
    static let haloInlineFill = NSAttributedString.Key("io.github.camkeith.halo.inlineFill")
}

/// The block fill of one line: which corners round depends on where the line sits in its block.
enum NoteBlockDecoration: String {
    case single, top, middle, bottom

    var roundsTop: Bool { self == .single || self == .top }
    var roundsBottom: Bool { self == .single || self == .bottom }

    static func at(line: Int, of count: Int, opensBlock: Bool = true, closesBlock: Bool = true) -> Self {
        let isFirst = line == 0 && opensBlock
        let isLast = line == count - 1 && closesBlock
        switch (isFirst, isLast) {
        case (true, true): return .single
        case (true, false): return .top
        case (false, true): return .bottom
        case (false, false): return .middle
        }
    }
}

enum NoteInlineFill: String {
    case token, highlight

    var color: NSColor {
        switch self {
        case .token: HaloTokens.Color.sunken.nsColor
        case .highlight: HaloTokens.Color.highlight.nsColor
        }
    }
}

/// Fonts, colors and paragraph styles of styled source mode at one `ReadingStyle` step
/// (design D5). Colors come from `HaloTokens` only; nothing is gold or graphite.
@MainActor final class SourceStylePalette {
    let scale: CGFloat
    let body: NSFont
    let mono: NSFont
    let monoSmall: NSFont
    let ink = HaloTokens.Color.ink.nsColor
    let ink2 = HaloTokens.Color.ink2.nsColor
    let ink3 = HaloTokens.Color.ink3.nsColor
    let bodyParagraph: NSParagraphStyle
    /// Code and quote lines: inset inside their `sunken` fill.
    let blockParagraph: NSParagraphStyle
    private var headingFonts: [Int: NSFont] = [:]
    private var headingParagraphs: [Int: NSParagraphStyle] = [:]
    private var traitFonts: [String: NSFont] = [:]

    /// Heading sizes and line heights at the default 14 pt step: h1 20/24, h2 17/22, h3 to h6 15/20.
    static let headingMetrics: [(size: CGFloat, lineHeight: CGFloat, spaceAbove: CGFloat)] = [
        (20, 24, HaloTokens.Spacing.md), (17, 22, HaloTokens.Spacing.sm), (15, 20, HaloTokens.Spacing.xs),
    ]

    init(style: ReadingStyle) {
        scale = style.scale
        body = NSFont.systemFont(ofSize: style.humanSize, weight: .regular)
        mono = Self.martianMono(size: (13 * scale).rounded())
        monoSmall = Self.martianMono(size: max(11, (11 * scale).rounded()))
        bodyParagraph = Self.paragraph(lineHeight: (20 * scale).rounded(), spaceAbove: 0)
        let block =
            Self.paragraph(lineHeight: (20 * scale).rounded(), spaceAbove: 0).mutableCopy() as! NSMutableParagraphStyle
        block.firstLineHeadIndent = HaloTokens.Spacing.md
        block.headIndent = HaloTokens.Spacing.md
        block.tailIndent = -HaloTokens.Spacing.md
        blockParagraph = block
    }

    static func martianMono(size: CGFloat) -> NSFont {
        let style = TypeStyle(
            face: .martianMono, size: size, lineHeight: size, weight: nil, wght: 400, wdth: 87.5, tracking: nil,
            textStyle: nil)
        return HaloFonts.ctFont(for: style) as NSFont
    }

    static func paragraph(lineHeight: CGFloat, spaceAbove: CGFloat) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.paragraphSpacingBefore = spaceAbove
        return paragraph
    }

    static func metrics(level: Int) -> (size: CGFloat, lineHeight: CGFloat, spaceAbove: CGFloat) {
        headingMetrics[min(max(level, 1), 3) - 1]
    }

    func headingFont(level: Int) -> NSFont {
        if let font = headingFonts[level] { return font }
        let font = NSFont.systemFont(ofSize: (Self.metrics(level: level).size * scale).rounded(), weight: .semibold)
        headingFonts[level] = font
        return font
    }

    func headingParagraph(level: Int) -> NSParagraphStyle {
        if let paragraph = headingParagraphs[level] { return paragraph }
        let metrics = Self.metrics(level: level)
        let paragraph = Self.paragraph(
            lineHeight: (metrics.lineHeight * scale).rounded(), spaceAbove: (metrics.spaceAbove * scale).rounded())
        headingParagraphs[level] = paragraph
        return paragraph
    }

    /// `font` with bold and italic traits added.
    func font(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        guard bold || italic else { return font }
        let key = "\(font.fontName)|\(font.pointSize)|\(bold)|\(italic)"
        if let cached = traitFonts[key] { return cached }
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let converted = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        traitFonts[key] = converted
        return converted
    }
}
