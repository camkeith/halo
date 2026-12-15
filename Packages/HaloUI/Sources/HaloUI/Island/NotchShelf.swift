import AppKit

/// One stored dictation for the hub's shelf (improve-notch-island D15, D25). The App builds these from
/// `DictationSummary`, mapping a stored outcome it does not know to nil.
public struct NotchShelfRow: Sendable, Equatable, Identifiable {
    public var id: String
    /// Already formatted ("13:41").
    public var time: String
    public var app: String?
    public var duration: TimeInterval
    /// The dictation's shown text.
    public var preview: String
    public var outcome: DictationItemOutcome?
    public var hasCopyText: Bool

    public init(
        id: String, time: String, app: String?, duration: TimeInterval, preview: String,
        outcome: DictationItemOutcome?, hasCopyText: Bool = true
    ) {
        self.id = id
        self.time = time
        self.app = app
        self.duration = duration
        self.preview = preview
        self.outcome = outcome
        self.hasCopyText = hasCopyText
    }
}

/// The hub's rows as drawn (D14, D15). Pure; fails closed on stored outcomes.
public enum NotchShelf {
    public struct Item: Sendable, Equatable, Identifiable {
        public enum Style: Sendable, Equatable {
            /// The user's words, SF 13 ink-dark.
            case words
            /// "Slack · 0:12" or "Not inserted · 13:41", ink-2.
            case meta
        }

        public var id: String
        /// Martian Mono 11 in the time gutter; empty when `text` already carries the time.
        public var time: String
        public var text: String
        public var style: Style
        /// The one 24 pt Copy button, shown while the row is hovered, has keyboard focus, or is confirming a copy.
        public var showsCopy: Bool
        /// The button reads "Copied" and draws a checkmark until this row's confirmation ends.
        public var copyConfirmed: Bool
        public var accessibilityLabel: String
        /// Custom accessibility actions ("Copy" on a row whose words may be copied).
        public var accessibilityActions: [String]
    }

    /// The time gutter: a 12-hour time with its AM or PM ("12:59 PM", about 58 pt in Martian Mono 11) fits, since
    /// times follow the Mac's clock setting.
    public static let timeGutter: CGFloat = 64
    /// The preview column: 296 minus the time gutter (64 + 8) and the Copy button (24 + 8).
    public static let previewWidth: CGFloat = NotchLayout.contentWidth - timeGutter - 8 - 32

    /// Only these outcomes may show their words or be copied; every other value, nil and any later code
    /// included, reads "Not inserted".
    public static func showsPreview(_ outcome: DictationItemOutcome?) -> Bool {
        switch outcome {
        case .inserted, .insertedUnverified, .copied, .cancelled: true
        case .held, .failed, .recovered, nil: false
        }
    }

    /// Up to `limit` rows before the last dictation, newest first as given.
    public static func items(
        rows: [NotchShelfRow], lastDictationID: String?, limit: Int, showWords: Bool, hovered: String?,
        focused: String?, copied: Set<String> = [], measure: (String) -> CGFloat = Self.measure
    ) -> [Item] {
        rows.filter { $0.id != lastDictationID }.prefix(max(0, limit)).map { row in
            let place = row.app.map { " in \($0)" } ?? ""
            guard showsPreview(row.outcome) else {
                return Item(
                    id: row.id, time: "", text: "Not inserted \u{00B7} \(row.time)", style: .meta, showsCopy: false,
                    copyConfirmed: false, accessibilityLabel: "Dictation from \(row.time)\(place), not inserted",
                    accessibilityActions: [])
            }
            let length = TimerFormat.dictation(Int(row.duration.rounded())).trimmingLeadingZero
            let label = "Dictation from \(row.time)\(place)"
            let copyConfirmed = row.hasCopyText && copied.contains(row.id)
            let showsCopy = copyConfirmed || (row.hasCopyText && (row.id == hovered || row.id == focused))
            let accessibilityActions = row.hasCopyText ? ["Copy"] : []
            if showWords {
                return Item(
                    id: row.id, time: row.time,
                    text: WordCut.cut(row.preview, lines: 1, width: previewWidth, measure: measure), style: .words,
                    showsCopy: showsCopy, copyConfirmed: copyConfirmed,
                    accessibilityLabel: "\(label): \(row.preview)", accessibilityActions: accessibilityActions)
            }
            return Item(
                id: row.id, time: row.time,
                text: [row.app, length].compactMap { $0 }.joined(separator: " \u{00B7} "), style: .meta,
                showsCopy: showsCopy, copyConfirmed: copyConfirmed, accessibilityLabel: label,
                accessibilityActions: accessibilityActions)
        }
    }

    public static func measure(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
    }
}

/// Cuts text at a word boundary with an ellipsis so it fits a number of lines of a width (D14: the dial's two
/// lines and the shelf's one). Pure: the measurer is injected.
public enum WordCut {
    public static func cut(_ text: String, lines: Int, width: CGFloat, measure: (String) -> CGFloat) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if fits(words, lines: lines, width: width, measure: measure) { return words.joined(separator: " ") }
        var kept = words
        while kept.count > 1 {
            kept.removeLast()
            var candidate = kept
            candidate[candidate.count - 1] += "\u{2026}"
            if fits(candidate, lines: lines, width: width, measure: measure) {
                return candidate.joined(separator: " ")
            }
        }
        return "\u{2026}"
    }

    /// Greedy line filling; a word wider than a line never fits.
    private static func fits(_ words: [String], lines: Int, width: CGFloat, measure: (String) -> CGFloat) -> Bool {
        var used = 1
        var line = ""
        for word in words {
            let next = line.isEmpty ? word : "\(line) \(word)"
            if measure(next) <= width {
                line = next
                continue
            }
            guard measure(word) <= width else { return false }
            used += 1
            if used > lines { return false }
            line = word
        }
        return true
    }
}

extension String {
    /// "00:12" to "0:12".
    fileprivate var trimmingLeadingZero: String { hasPrefix("0") ? String(dropFirst()) : self }
}
