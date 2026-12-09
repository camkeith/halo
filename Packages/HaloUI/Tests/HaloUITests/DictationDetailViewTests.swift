import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct DictationDetailViewTests {
    private static let clock = DictationsClock(
        now: Date(timeIntervalSince1970: 1_796_310_000), locale: Locale(identifier: "en_GB"),
        timeZone: TimeZone(secondsFromGMT: 0)!)

    private func state(text: String) -> DictationDetailState {
        let input = DictationDetailInput(
            id: "a", createdAt: Date(timeIntervalSince1970: 1_796_306_520), rawText: text, appName: "Notes",
            audioMilliseconds: 12_000, language: "English", engine: "Parakeet Ultra", decodeMilliseconds: 210,
            fineness: DictationFineness(
                perMille: 1000, line: "100% your words", compactLine: nil, popover: "fineness 1000"),
            retryEngines: [DictationEngineOption(id: "apple", name: "Apple Speech")])
        return DictationsViewState.detail(input, showFineness: true, clock: Self.clock)
    }

    private func host(_ text: String) -> (NSWindow, NSView) {
        let hosting = NSHostingView(
            rootView: DictationDetailView(state: state(text: text), actions: DictationsActions()))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += all(type, in: child) }
        return found
    }

    @Test func detailHasExactlyOneScrollViewHoldingTheText() throws {
        let (window, root) = host("Send the report today.\n\nAnd book the room for Thursday.")
        defer { window.close() }
        let scrolls = all(NSScrollView.self, in: root)
        #expect(scrolls.count == 1)
        let scroll = try #require(scrolls.first as? DictationDetailScrollView)
        let textViews = all(NSTextView.self, in: root)
        #expect(textViews.count == 1)
        #expect(textViews.first === scroll.textView)
        #expect(scroll.textView.isDescendant(of: scroll))
        #expect(scroll.textView.textLayoutManager != nil)
        #expect(!scroll.textView.isEditable && scroll.textView.isSelectable)
        #expect(scroll.textView.frame.width <= HaloTokens.Layout.readingMeasure)
        #expect(scroll.textView.frame.height > 0)
    }

    @Test func longTextLaysOutOnlyTheViewport() throws {
        let paragraph = String(repeating: "word ", count: 20)  // 100 characters
        let text = Array(repeating: paragraph, count: 50_000).joined(separator: "\n")
        #expect(text.utf8.count >= 5_000_000)
        let (window, root) = host(text)
        defer { window.close() }
        let scroll = try #require(all(DictationDetailScrollView.self, in: root).first)
        scroll.layoutSubtreeIfNeeded()
        scroll.textView.layoutSubtreeIfNeeded()
        let manager = try #require(scroll.textView.textLayoutManager)
        var laidOut = 0
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: []) { fragment in
            if fragment.state == .layoutAvailable { laidOut += 1 }
            return true
        }
        #expect(laidOut > 0)
        #expect(laidOut < 1_000)
        #expect(scroll.textView.textLayoutManager != nil)
    }

    /// add-personalization D10: a replacement's words carry a dotted underline in `ink-3`, the letters stay `ink`, and
    /// the rest of the text has no underline.
    @Test func replacementWordsHaveADottedInkThreeUnderline() throws {
        let text = "send it to Siobhan"
        let input = DictationDetailInput(
            id: "a", createdAt: Date(timeIntervalSince1970: 1_796_306_520), rawText: text,
            replacements: [
                DictationReplacementInput(
                    ordinal: 0, original: "Shivon", replacement: "Siobhan", kind: .alias, source: .dictionary)
            ])
        let detail = DictationsViewState.detail(input, showFineness: true, clock: Self.clock)
        let reading = DictationDetailScrollView.reading(text, markers: detail.markers)
        let range = try #require(detail.markers.first?.range)
        let style = reading.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int
        #expect(style == NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue)
        let color = reading.attribute(.underlineColor, at: range.location, effectiveRange: nil) as? NSColor
        #expect(color?.usingColorSpace(.sRGB) == HaloTokens.Color.ink3.nsColor.usingColorSpace(.sRGB))
        #expect(reading.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
    }
}
