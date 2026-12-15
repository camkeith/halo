import AppKit
import HaloUI
import Observation

/// Reads only the current singleton's authoritative shown words, never the grid's summary preview.
typealias CalendarDictationTextReader = @Sendable (String) async throws -> String?

struct CalendarDictationExcerptRequest: Equatable {
    let id: String
    let revision: Int
    let period: CalendarPeriod
    let lifetime: UUID
}

/// Owned by one mounted dictation details view. Tests retain it to observe late completions without querying AX.
@MainActor @Observable final class CalendarDictationExcerptState {
    private var request: CalendarDictationExcerptRequest?
    private(set) var text: String?
    var width: CGFloat = 320 - 2 * HaloTokens.Spacing.lg

    var displayedText: String { CalendarDictationExcerptLayout.text(text ?? "", width: width) }

    func begin(_ request: CalendarDictationExcerptRequest) {
        self.request = request
        text = nil
    }

    func accept(_ text: String?, for request: CalendarDictationExcerptRequest) {
        guard self.request == request else { return }
        self.text = text
    }

    func currentText(for request: CalendarDictationExcerptRequest?) -> String? {
        guard let request, self.request == request else { return nil }
        return text
    }

    func invalidate() {
        request = nil
        text = nil
    }
}

/// The same fixed system font and exact line height as the selectable SwiftUI callout.
@MainActor enum CalendarDictationExcerptLayout {
    static func text(_ full: String, width: CGFloat, maxLines: Int = 3) -> String {
        let measured = layout(full, width: width, maxLines: maxLines)
        guard measured.lines > maxLines else { return full }
        let string = full as NSString
        let composed = string.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: measured.end))
        let end =
            composed.length > measured.end
            ? string.rangeOfComposedCharacterSequence(at: measured.end - 1).location : measured.end
        var cutoff = String.Index(utf16Offset: end, in: full)
        var candidates: Set<String.Index> = [full.startIndex]
        full.enumerateSubstrings(in: full.startIndex..<full.endIndex, options: [.byWords, .substringNotRequired]) {
            _, range, _, stop in
            if range.lowerBound >= cutoff {
                stop = true
                return
            }
            if range.upperBound > cutoff {
                cutoff = range.lowerBound
                stop = true
                return
            }
            candidates.insert(range.lowerBound)
            candidates.insert(range.upperBound)
        }
        candidates.insert(cutoff)
        for index in full[..<cutoff].indices where full[index].isWhitespace {
            candidates.insert(index)
            candidates.insert(full.index(after: index))
        }
        for end in candidates.filter({ $0 <= cutoff }).sorted(by: >) {
            var prefix = String(full[..<end])
            while let last = prefix.last, last.isWhitespace,
                !last.unicodeScalars.contains(where: CharacterSet.newlines.contains)
            {
                prefix.removeLast()
            }
            let shown = prefix + "…"
            if layout(shown, width: width, maxLines: maxLines).lines <= maxLines { return shown }
        }
        return "…"
    }

    private static func layout(_ text: String, width: CGFloat, maxLines: Int) -> (lines: Int, end: Int) {
        let style = HaloTokens.Typography.callout
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        let storage = NSTextStorage(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: style.size, weight: .regular),
                .paragraphStyle: paragraph, .kern: (style.tracking ?? 0) * style.size,
            ])
        let manager = NSLayoutManager()
        manager.usesFontLeading = false
        let container = NSTextContainer(size: NSSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = maxLines + 1
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        var lines = 0
        var end = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, range, _ in
            lines += 1
            if lines == maxLines {
                end = NSMaxRange(manager.characterRange(forGlyphRange: range, actualGlyphRange: nil))
            }
        }
        if manager.extraLineFragmentTextContainer === container, !manager.extraLineFragmentRect.isEmpty { lines += 1 }
        return (lines, end)
    }
}
