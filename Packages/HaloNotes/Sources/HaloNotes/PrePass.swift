import Foundation

/// YAML front matter: a `---` first line (after an optional byte order mark)
/// through the next `---` or `...` line. A `---` anywhere else is a thematic break,
/// and an opening line with no closing line is body text (design D3, K4).
public enum FrontMatter {
    public struct Cut: Sendable, Equatable {
        /// The opening line's start through the closing line's content end.
        public var range: NSRange
        /// The whole lines between the delimiters, line endings included.
        public var contentRange: NSRange
        /// The closing delimiter line, without its line ending.
        public var closingLineRange: NSRange
    }

    public static func cut(_ text: String) -> Cut? {
        cut(Array(text.utf16))
    }

    static func cut<T: UTF16Text>(_ text: T) -> Cut? {
        let opener = BlockScanner.line(text, at: 0)
        guard BlockScanner.isFrontMatterOpen(text, opener) else { return nil }
        var current = BlockScanner.line(text, at: opener.next)
        while current.start < text.count {
            if BlockScanner.isFrontMatterClose(text, current) {
                let start = BlockScanner.firstContentOffset(text)
                return Cut(
                    range: NSRange(start, current.end),
                    contentRange: NSRange(opener.next, current.start),
                    closingLineRange: NSRange(current.start, current.end))
            }
            if current.next == current.start { break }
            current = BlockScanner.line(text, at: current.next)
        }
        return nil
    }
}

/// Footnote definitions `[^label]: text`, which swift-markdown would read as link
/// reference definitions and drop (K4). Continuation lines are the lazy lines that
/// follow and, after a blank line, indented lines. Definitions inside code are not
/// definitions.
public enum FootnoteDefinitions {
    public struct Cut: Sendable, Equatable {
        public var label: String
        /// The definition, continuation lines included, to its last content end.
        public var range: NSRange
        /// `[^label]:` and the spaces after it.
        public var markerRange: NSRange
        /// The text after the marker.
        public var textRange: NSRange
    }

    public static func cut(_ text: String) -> [Cut] {
        cut(Array(text.utf16))
    }

    static func cut<T: UTF16Text>(_ text: T) -> [Cut] {
        cut(text, blocks: BlockScanner.scanAll(text))
    }

    static func cut<T: UTF16Text>(_ text: T, blocks: [BlockScanner.ScannedBlock]) -> [Cut] {
        var cuts: [Cut] = []
        for block in blocks where block.kind == .footnoteDefinition {
            let line = BlockScanner.line(text, at: block.range.location)
            let (_, first) = text.indentation(line.start, line.end)
            if let markerEnd = BlockScanner.footnoteMarkerEnd(text, first, line.end) {
                var textStart = markerEnd
                while textStart < line.end, Unit.isSpaceOrTab(text[textStart]) { textStart += 1 }
                cuts.append(
                    Cut(
                        label: text.string(NSRange(first + 2, markerEnd - 2)),
                        range: NSRange(block.range.location, block.range.end),
                        markerRange: NSRange(first, textStart),
                        textRange: NSRange(textStart, block.range.end)))
            } else if var previous = cuts.popLast() {
                // An indented continuation after a blank line.
                previous.range = NSRange(previous.range.location, block.range.end)
                previous.textRange = NSRange(previous.textRange.location, block.range.end)
                cuts.append(previous)
            }
        }
        return cuts
    }
}
