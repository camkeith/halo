import CoreGraphics
import CoreText
import Foundation

/// The three kinds of text in an event block (D5): the title in callout semibold, the time in Martian Mono and the
/// location in caption.
public enum EventBlockTextRole: Sendable, Hashable {
    case title, time, location
}

/// Measures block text, so the layout rules are pure and tests can pin metrics.
public protocol EventBlockTextMeasuring: Sendable {
    func width(of text: String, role: EventBlockTextRole) -> CGFloat
    func lineHeight(of role: EventBlockTextRole) -> CGFloat
    /// One glyph's width; glyphs are SF Symbols at the time's size.
    var glyphWidth: CGFloat { get }
}

/// The real fonts: SF Pro semibold for the title, Martian Mono for the time, SF Pro for the location, all scaled with
/// the hour height (U11: 12 pt up to 48 pt rows, then 13, 14 and 16 pt).
public struct EventBlockFontMeasure: EventBlockTextMeasuring {
    public let titleSize: CGFloat
    /// Semibold in a block; a Month pill draws its title in the regular weight.
    public let titleIsSemibold: Bool

    public init(titleSize: CGFloat = HaloTokens.Typography.callout.size, titleIsSemibold: Bool = true) {
        self.titleSize = titleSize
        self.titleIsSemibold = titleIsSemibold
        try? HaloFonts.registerBundledFonts()
    }

    /// The title size for an hour height.
    public static func titleSize(forHourHeight hourHeight: CGFloat) -> CGFloat {
        switch hourHeight {
        case ..<64: 12
        case ..<80: 13
        case ..<96: 14
        default: 16
        }
    }

    private var scale: CGFloat { titleSize / HaloTokens.Typography.callout.size }

    public var glyphWidth: CGFloat { (HaloTokens.Typography.monoMeta.size * scale).rounded(.up) + 1 }

    public func lineHeight(of role: EventBlockTextRole) -> CGFloat {
        let style =
            role == .title
            ? HaloTokens.Typography.callout
            : role == .time
                ? HaloTokens.Typography.monoMeta : HaloTokens.Typography.caption
        return (style.lineHeight * scale).rounded(.up)
    }

    public func width(of text: String, role: EventBlockTextRole) -> CGFloat {
        let font: CTFont
        switch role {
        case .title:
            font =
                CTFontCreateUIFontForLanguage(titleIsSemibold ? .emphasizedSystem : .system, titleSize, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, titleSize, nil)
        case .time:
            let mono = HaloTokens.Typography.monoMeta
            font = CTFontCreateCopyWithAttributes(
                HaloFonts.ctFont(for: mono), mono.size * scale, nil, nil)
        case .location:
            font =
                CTFontCreateUIFontForLanguage(.system, HaloTokens.Typography.caption.size * scale, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, titleSize, nil)
        }
        let string = NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(string)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up)
    }
}

/// The glyphs a block can carry (D5), each with its symbol and its meaning for the tooltip and VoiceOver.
public enum EventBlockGlyph: String, CaseIterable, Sendable, Hashable {
    case repeating, videoCall, location, readOnly, recorded, armed

    /// SF Symbol from the HaloUI symbol table. Recorded uses the meeting kind's symbol.
    public var symbol: String {
        switch self {
        case .repeating: "repeat"
        case .videoCall: "video"
        case .location: "mappin"
        case .readOnly: "lock"
        case .recorded: LibrarySection.meetings.systemImage
        case .armed: "record.circle"
        }
    }

    public var meaning: String {
        switch self {
        case .repeating: "Repeats"
        case .videoCall: "Video call"
        case .location: "Has a location"
        case .readOnly: "Read only"
        case .recorded: "Recorded in Halo"
        case .armed: "Halo will record"
        }
    }
}

/// What a block shows, before layout. `location` glyphs are added by the layout when the location has no room.
public struct EventBlockContent: Equatable, Sendable {
    public var title: String
    /// The whole range, "2:00 to 3:00 PM".
    public var timeRange: String
    /// The start alone, "2:00 PM", used when the range does not fit.
    public var startTime: String
    public var location: String?
    /// One state line, "18 min left" or "Canceled", after the time when a line is left.
    public var caption: String?
    public var glyphs: [EventBlockGlyph]
    /// Extra tooltip lines, such as a recorded meeting's summary line (MG-41).
    public var tooltipLines: [String]

    public init(
        title: String, timeRange: String, startTime: String, location: String? = nil, caption: String? = nil,
        glyphs: [EventBlockGlyph] = [], tooltipLines: [String] = []
    ) {
        self.title = title
        self.timeRange = timeRange
        self.startTime = startTime
        self.location = location
        self.caption = caption
        self.glyphs = glyphs.filter { $0 != .location }
        self.tooltipLines = tooltipLines
    }
}

/// A block's content laid out for its size (D28): the title wraps first over as many lines as the block allows; the
/// time is atomic (the whole range, else the start, else nothing) and takes its own line in a tall block; the caption
/// and location follow when lines are left; glyphs go after a text line when they fit, else on their own line, else
/// they are dropped, and never over text; a title is cut only when no line is left, at a word, with an ellipsis. A
/// word wider than the line is cut once on that line and is not continued on the next (issue #210). The tooltip and
/// VoiceOver label always hold everything.
public struct EventBlockText: Equatable, Sendable {
    public enum LineKind: Sendable, Equatable { case title, time, caption, location }

    public struct Line: Equatable, Sendable {
        public var kind: LineKind
        public var text: String
        /// In block coordinates, from the block's top leading corner.
        public var rect: CGRect
    }

    public struct GlyphPlacement: Equatable, Sendable {
        public var glyph: EventBlockGlyph
        public var rect: CGRect
    }

    public enum TimeShown: Sendable, Equatable { case range, start, none }

    /// The 3 pt stripe plus 4 pt before the text, 4 pt after it, 3 pt above and below.
    public static var leadingInset: CGFloat { 7 }
    public static var trailingInset: CGFloat { 4 }
    public static var verticalInset: CGFloat { 3 }
    static let gap: CGFloat = 4
    static let glyphGap: CGFloat = 2
    static let ellipsis = "\u{2026}"

    public let lines: [Line]
    public let glyphs: [GlyphPlacement]
    public let isTitleCut: Bool
    public let timeShown: TimeShown
    public let tooltip: String
    public let accessibilityLabel: String

    public init(content: EventBlockContent, size: CGSize, measure: some EventBlockTextMeasuring) {
        let width = max(1, size.width - Self.leadingInset - Self.trailingInset)
        let height = max(0, size.height - 2 * Self.verticalInset)
        let titleHeight = measure.lineHeight(of: .title)
        let timeHeight = measure.lineHeight(of: .time)
        let locationHeight = measure.lineHeight(of: .location)
        var lines: [Line] = []
        var y = Self.verticalInset
        func add(_ kind: LineKind, _ text: String, x: CGFloat = 0, height lineHeight: CGFloat, newLine: Bool = true) {
            let role: EventBlockTextRole = kind == .title ? .title : kind == .location ? .location : .time
            let rect = CGRect(
                x: Self.leadingInset + x, y: newLine ? y : y - lineHeight, width: measure.width(of: text, role: role),
                height: lineHeight)
            lines.append(Line(kind: kind, text: text, rect: rect))
            if newLine { y += lineHeight }
        }
        func room(_ lineHeight: CGFloat) -> Bool { y + lineHeight <= Self.verticalInset + height + 0.001 }
        func fitting(_ options: [String], within available: CGFloat) -> String? {
            // An all-day event has no clock time to draw (its content leaves both strings empty).
            options.first { !$0.isEmpty && measure.width(of: $0, role: .time) <= available }
        }

        let wrapped = Self.wrap(content.title, width: width, role: .title, measure: measure)
        let titleLimit = max(1, Int((height / titleHeight).rounded(.down)))
        var timeShown = TimeShown.none
        var locationShown = false
        var titleCut = wrapped.count > titleLimit
        func fittedTitle(_ range: Range<String.Index>) -> String {
            let line = Self.fitting(range, in: content.title, width: width, role: .title, measure: measure)
            if line != String(content.title[range]) { titleCut = true }
            return line
        }
        if wrapped.count <= titleLimit {
            for range in wrapped { add(.title, fittedTitle(range), height: titleHeight) }
            if room(timeHeight), let time = fitting([content.timeRange, content.startTime], within: width) {
                add(.time, time, height: timeHeight)
                timeShown = time == content.timeRange ? .range : .start
            } else if wrapped.count == 1, let titleLine = lines.last {
                // A one-line block: the time follows the title only when both fit whole.
                let x = titleLine.rect.width + Self.gap
                if let time = fitting([content.timeRange, content.startTime], within: width - x) {
                    add(.time, time, x: x, height: titleHeight, newLine: false)
                    timeShown = time == content.timeRange ? .range : .start
                }
            }
            if let caption = content.caption, room(timeHeight),
                measure.width(of: caption, role: .time) <= width
            {
                add(.caption, caption, height: timeHeight)
            }
            if let location = content.location, !location.isEmpty, room(locationHeight) {
                let locationLines = Self.wrap(location, width: width, role: .location, measure: measure)
                let available = Int(((Self.verticalInset + height - y) / locationHeight + 0.001).rounded(.down))
                for (index, range) in locationLines.prefix(available).enumerated() {
                    let isLast = index == available - 1 && locationLines.count > available
                    let text =
                        isLast
                        ? Self.cut(location[range.lowerBound...], width: width, role: .location, measure: measure)
                        : Self.fitting(range, in: location, width: width, role: .location, measure: measure)
                    add(.location, text, height: locationHeight)
                }
                locationShown = true
            }
        } else {
            for range in wrapped.prefix(titleLimit - 1) {
                add(.title, fittedTitle(range), height: titleHeight)
            }
            let rest = content.title[wrapped[titleLimit - 1].lowerBound...]
            add(.title, Self.cut(rest, width: width, role: .title, measure: measure), height: titleHeight)
        }

        var glyphSet = content.glyphs
        if let location = content.location, !location.isEmpty, !locationShown { glyphSet.append(.location) }
        var placements: [GlyphPlacement] = []
        if !glyphSet.isEmpty {
            let glyphWidth = measure.glyphWidth
            let total = CGFloat(glyphSet.count) * glyphWidth + CGFloat(glyphSet.count - 1) * Self.glyphGap
            // After the last text line, else after an earlier one, else on a free line of their own.
            var origin: CGPoint?
            for line in lines.reversed() {
                let x = line.rect.maxX - Self.leadingInset + Self.gap
                let lineEnds = lines.filter { $0.rect.minY == line.rect.minY }.map(\.rect.maxX).max() ?? line.rect.maxX
                guard line.rect.maxX == lineEnds, x + total <= width else { continue }
                origin = CGPoint(x: Self.leadingInset + x, y: line.rect.minY)
                break
            }
            if origin == nil, room(timeHeight) { origin = CGPoint(x: Self.leadingInset, y: y) }
            if let origin {
                let lineHeight = lines.first { $0.rect.minY == origin.y }?.rect.height ?? timeHeight
                for (index, glyph) in glyphSet.enumerated() {
                    placements.append(
                        GlyphPlacement(
                            glyph: glyph,
                            rect: CGRect(
                                x: origin.x + CGFloat(index) * (glyphWidth + Self.glyphGap), y: origin.y,
                                width: glyphWidth, height: lineHeight)))
                }
            }
        }

        self.lines = lines
        glyphs = placements
        isTitleCut = titleCut
        self.timeShown = timeShown
        let meanings = content.glyphs.map(\.meaning)
        let parts =
            ([content.title, content.timeRange] + [content.location, content.caption].compactMap { $0 })
            .filter { !$0.isEmpty } + meanings
        tooltip = (parts + content.tooltipLines).joined(separator: "\n")
        accessibilityLabel = (parts + content.tooltipLines).joined(separator: ", ")
    }

    /// Wraps `text` at word boundaries into lines no wider than `width`, as ranges of `text` without their spaces. A
    /// word wider than a line stays whole on its own line so the caller can cut it once; it is never broken across
    /// lines (issue #210).
    static func wrap(_ text: String, width: CGFloat, role: EventBlockTextRole, measure: some EventBlockTextMeasuring)
        -> [Range<String.Index>]
    {
        var lines: [Range<String.Index>] = []
        var current: Range<String.Index>?
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            var wordEnd = index
            while wordEnd < text.endIndex, !text[wordEnd].isWhitespace { wordEnd = text.index(after: wordEnd) }
            let word = index..<wordEnd
            if measure.width(of: String(text[word]), role: role) > width {
                if let line = current { lines.append(line) }
                lines.append(word)
                current = nil
            } else if let line = current,
                measure.width(of: String(text[line.lowerBound..<wordEnd]), role: role) <= width
            {
                current = line.lowerBound..<wordEnd
            } else {
                if let line = current { lines.append(line) }
                current = word
            }
            index = wordEnd
        }
        if let line = current { lines.append(line) }
        return lines
    }

    /// `range` drawn in `width`: the text when it fits, otherwise cut once at a word, or inside the first word with
    /// an ellipsis when that word alone is wider than the line.
    static func fitting(
        _ range: Range<String.Index>, in text: String, width: CGFloat, role: EventBlockTextRole,
        measure: some EventBlockTextMeasuring
    ) -> String {
        let raw = String(text[range])
        guard measure.width(of: raw, role: role) > width else { return raw }
        return cut(text[range], width: width, role: role, measure: measure)
    }

    /// The words of `text` that fit in one line with an ellipsis, cut at a word; a first word that cannot fit is cut
    /// between characters, the only cut left.
    static func cut(
        _ text: Substring, width: CGFloat, role: EventBlockTextRole, measure: some EventBlockTextMeasuring
    ) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        if measure.width(of: words.joined(separator: " "), role: role) <= width { return words.joined(separator: " ") }
        var kept: [Substring] = []
        for word in words {
            let candidate = (kept + [word]).joined(separator: " ") + ellipsis
            guard measure.width(of: candidate, role: role) <= width else { break }
            kept.append(word)
        }
        if !kept.isEmpty { return kept.joined(separator: " ") + ellipsis }
        var prefix = ""
        for character in words.first ?? "" {
            guard measure.width(of: prefix + String(character) + ellipsis, role: role) <= width else { break }
            prefix.append(character)
        }
        return prefix + ellipsis
    }
}
