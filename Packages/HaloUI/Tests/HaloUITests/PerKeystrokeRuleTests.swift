import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The per-keystroke rule (design D5, R26): an edit scans one block on the main thread;
/// a fence that changes the scanner state hands the following blocks to a background
/// pass, and a newer edit drops a stale pass.
@Suite(.serialized) @MainActor struct PerKeystrokeRuleTests {
    private func editor(_ text: String) async throws -> (EditorHarness, SourceStyler) {
        let harness = EditorHarness(text: text)
        let styler = SourceStyler(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "PerKeystrokeRuleTests"))))
        harness.textView.sourceStyler = styler
        await styler.waitUntilIdle()
        return (harness, styler)
    }

    /// Waits for the background pass, within the timing budget.
    /// Waits for the background pass through its idle signal. Its 2 s budget is a performance claim, checked with
    /// `HALO_PERF_TESTS=1` on an idle Mac; a parallel run under load checks only that the pass ends (round 2, note 7).
    private func settle(_ styler: SourceStyler) async throws {
        let clock = ContinuousClock()
        let measured = ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"
        let deadline = clock.now + (measured ? timingBudget(.seconds(2)) : waitLimit(.seconds(30)))
        await styler.waitUntilIdle()
        #expect(clock.now <= deadline, "the background pass took longer than its budget")
    }

    @Test func oneBlockPerEditInTheLargeFixture() async throws {
        let text = NoteFixture.large(words: 50_000, seed: 15)
        let (harness, styler) = try await editor(text)
        let view = harness.textView
        let blocks = BlockScanner.scanAll(text as NSString)
        func middle(_ matches: (BlockKind) -> Bool) throws -> BlockScanner.ScannedBlock {
            let found = blocks.filter {
                matches($0.kind) && $0.range.length > 8 && !(text as NSString).substring(with: $0.range).contains("---")
            }
            return try #require(found.dropFirst(found.count / 2).first)
        }
        let paragraph = try middle { $0 == .paragraph }
        let item = try middle { if case .listItem = $0 { return true } else { return false } }
        let heading = try middle { if case .heading = $0 { return true } else { return false } }
        let row = try middle { $0 == .tableRow }
        let started = styler.diagnostics.backgroundPassesStarted

        for (name, block) in [("paragraph", paragraph), ("list item", item), ("heading", heading), ("table row", row)] {
            let inside = block.range.location + block.range.length - 3
            view.setSelectedRange(NSRange(location: inside, length: 0))
            view.insertText("x", replacementRange: view.selectedRange())
            #expect(styler.diagnostics.mainThreadBlocksScanned == 1, "insert in a \(name)")
            view.deleteBackward(nil)
            #expect(styler.diagnostics.mainThreadBlocksScanned == 1, "delete in a \(name)")
        }
        #expect(styler.diagnostics.backgroundPassesStarted == started)
        #expect(Array(view.string.utf16) == Array(text.utf16))
    }

    private static let fenceText: String = {
        var text = "Top line\n\n``\n"
        for index in 1...400 { text += "\nParagraph \(index) with a few plain words.\n" }
        return text
    }()

    private func lastParagraphFont(_ view: HaloTextView) -> NSFont? {
        let offset = (view.string as NSString).range(of: "Paragraph 400").location
        return view.textStorage?.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
    }

    @Test func openingAFenceRestylesInTheBackground() async throws {
        let (harness, styler) = try await editor(Self.fenceText)
        let view = harness.textView
        #expect(lastParagraphFont(view)?.fontName.contains("Martian") == false)
        let fence = (view.string as NSString).range(of: "``\n").location + 2
        view.setSelectedRange(NSRange(location: fence, length: 0))
        view.insertText("`", replacementRange: view.selectedRange())
        #expect(styler.diagnostics.mainThreadBlocksScanned == 1)
        #expect(styler.diagnostics.backgroundPassesStarted >= 1)
        try await settle(styler)
        #expect(styler.diagnostics.backgroundPassesApplied >= 1)
        #expect(lastParagraphFont(view)?.fontName.contains("Martian") == true)
        let offset = (view.string as NSString).range(of: "Paragraph 200").location
        #expect(
            view.textStorage?.attribute(.haloBlockDecoration, at: offset, effectiveRange: nil) as? String == "middle")

        view.deleteBackward(nil)
        try await settle(styler)
        #expect(lastParagraphFont(view)?.fontName.contains("Martian") == false)
        #expect(view.string == Self.fenceText)
    }

    @Test func aSecondEditDropsTheStalePass() async throws {
        let (harness, styler) = try await editor(Self.fenceText)
        let view = harness.textView
        let fence = (view.string as NSString).range(of: "``\n").location + 2
        view.setSelectedRange(NSRange(location: fence, length: 0))
        view.insertText("`", replacementRange: view.selectedRange())
        let first = styler.diagnostics
        view.deleteBackward(nil)
        try await settle(styler)
        #expect(styler.diagnostics.backgroundPassesDropped > first.backgroundPassesDropped)
        #expect(lastParagraphFont(view)?.fontName.contains("Martian") == false)
        let offset = (view.string as NSString).range(of: "Paragraph 200").location
        #expect(view.textStorage?.attribute(.haloBlockDecoration, at: offset, effectiveRange: nil) == nil)
        #expect(view.string == Self.fenceText)
    }

    @Test func editsInsideAPendingRegionAreRestyled() async throws {
        let (harness, styler) = try await editor(Self.fenceText)
        let view = harness.textView
        let fence = (view.string as NSString).range(of: "``\n").location + 2
        view.setSelectedRange(NSRange(location: fence, length: 0))
        view.insertText("`", replacementRange: view.selectedRange())
        let later = (view.string as NSString).range(of: "Paragraph 300").location
        view.setSelectedRange(NSRange(location: later, length: 0))
        view.insertText("# ", replacementRange: view.selectedRange())
        try await settle(styler)
        let font = view.textStorage?.attribute(.font, at: later + 3, effectiveRange: nil) as? NSFont
        #expect(font?.fontName.contains("Martian") == true)
        #expect(lastParagraphFont(view)?.fontName.contains("Martian") == true)
    }
}
