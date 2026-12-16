import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor struct CalendarDictationExcerptLayoutTests {
    @Test func shortAuthoredLinesRemainUnchanged() {
        let full = "First line\n第二行\nThird line"
        #expect(CalendarDictationExcerptLayout.text(full, width: 288) == full)
    }

    @Test func overflowKeepsVisibleAuthoredBlankLines() {
        #expect(CalendarDictationExcerptLayout.text("first\n\nthird\nfourth", width: 288) == "first\n\nthird…")
        #expect(CalendarDictationExcerptLayout.text("\n\n\nfourth", width: 288) == "\n\n…")
    }

    @Test func anOversizedFirstWordHasNoPartialWord() {
        #expect(CalendarDictationExcerptLayout.text(String(repeating: "a", count: 600), width: 288) == "…")
    }

    @Test(arguments: [100.0, 180.0, 288.0])
    func wordCutsFitTheRealCalloutGeometry(width: Double) {
        let full = String(repeating: "alpha bravo charlie delta echo foxtrot ", count: 40)
        let shown = CalendarDictationExcerptLayout.text(full, width: width)
        #expect(shown.hasSuffix("…"))
        #expect(full.hasPrefix(String(shown.dropLast())))
        #expect(!String(shown.dropLast()).hasSuffix(" "))
        #expect(drawnHeight(shown, width: width) <= HaloTokens.Typography.callout.lineHeight * 3 + 0.5)
        let prefix = String(shown.dropLast())
        #expect(["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"].contains { prefix.hasSuffix($0) })
    }

    @Test(arguments: ["Café e\u{301}lan 👨‍👩‍👧‍👦 ", "你好世界今天去学校 ", "กรุงเทพมหานคร ภาษาไทย "])
    func nativeUnicodeBreaksKeepValidPrefixes(fragment: String) {
        let full = String(repeating: fragment, count: 60)
        let shown = CalendarDictationExcerptLayout.text(full, width: 180)
        #expect(shown.hasSuffix("…") && full.hasPrefix(String(shown.dropLast())))
        #expect(drawnHeight(shown, width: 180) <= HaloTokens.Typography.callout.lineHeight * 3 + 0.5)
    }

    @Test func narrowGeometryNeverProducesMoreVisibleRows() {
        let full = String(repeating: "authoritative transcript words ", count: 60)
        let wide = CalendarDictationExcerptLayout.text(full, width: 288)
        let narrow = CalendarDictationExcerptLayout.text(full, width: 160)
        #expect(narrow.count < wide.count)
        #expect(drawnHeight(narrow, width: 160) <= HaloTokens.Typography.callout.lineHeight * 3 + 0.5)
    }

    private func drawnHeight(_ text: String, width: CGFloat) -> CGFloat {
        let style = HaloTokens.Typography.callout
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: style.size, weight: .regular), .paragraphStyle: paragraph]
        )
        .boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
        .height
    }
}
