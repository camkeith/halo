import AppKit
import Testing

@testable import HaloUI

/// The Format menu's commands (design D11): each wraps or unwraps Markdown as one Undo and is
/// enabled only in an editable note.
@Suite(.serialized) @MainActor struct FormatCommandTests {
    private func check(
        _ marker: String, _ action: (HaloTextView) -> Void, _ selector: Selector
    ) throws {
        let harness = EditorHarness(text: "a word here")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 2, length: 4))
        action(view)
        harness.endEvent()
        #expect(view.string == "a \(marker)word\(marker) here")
        #expect(view.selectedRange() == NSRange(location: 2 + marker.count, length: 4))
        action(view)
        harness.endEvent()
        #expect(view.string == "a word here")
        undo.undo()
        #expect(view.string == "a \(marker)word\(marker) here")
        undo.undo()
        #expect(view.string == "a word here")
        #expect(view.validateUserInterfaceItem(NSMenuItem(title: "", action: selector, keyEquivalent: "")))
        view.isEditable = false
        #expect(!view.validateUserInterfaceItem(NSMenuItem(title: "", action: selector, keyEquivalent: "")))
    }

    @Test func bold() throws {
        try check("**", { $0.formatBold(nil) }, #selector(HaloTextView.formatBold(_:)))
    }

    @Test func italic() throws {
        try check("*", { $0.formatItalic(nil) }, #selector(HaloTextView.formatItalic(_:)))
    }

    @Test func strikethrough() throws {
        try check("~~", { $0.formatStrikethrough(nil) }, #selector(HaloTextView.formatStrikethrough(_:)))
    }

    @Test func highlight() throws {
        try check("==", { $0.formatHighlight(nil) }, #selector(HaloTextView.formatHighlight(_:)))
    }

    @Test func inlineCode() throws {
        try check("`", { $0.formatInlineCode(nil) }, #selector(HaloTextView.formatInlineCode(_:)))
    }

    @Test func wordAtTheCaretAndSelectedMarkers() {
        let harness = EditorHarness(text: "a word here")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.formatBold(nil)
        #expect(view.string == "a **word** here")
        view.formatItalic(nil)
        #expect(view.string == "a ***word*** here")
        view.formatBold(nil)
        #expect(view.string == "a *word* here")
        view.setSelectedRange(NSRange(location: 2, length: 6))
        view.formatItalic(nil)
        #expect(view.string == "a word here")
        #expect(view.selectedRange() == NSRange(location: 2, length: 4))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.formatBold(nil)
        #expect(view.string == "**a** word here")
        #expect(view.selectedRange() == NSRange(location: 2, length: 1))
        view.load("a , b", runs: [])
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatBold(nil)
        #expect(view.string == "a ****, b")
        #expect(view.selectedRange() == NSRange(location: 4, length: 0))
    }

    @Test func wrappingKeepsProvenance() {
        let harness = EditorHarness(text: "", runs: [])
        let view = harness.textView
        view.load("a word here", runs: [EditorTaintRun(start: 2, end: 6, label: .thirdParty)])
        view.setSelectedRange(NSRange(location: 2, length: 4))
        view.formatBold(nil)
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 8, label: .thirdParty)])
    }

    @Test func headings() throws {
        let harness = EditorHarness(text: "Para\n# Title\n")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\n# Title\n")
        #expect(view.selectedRange() == NSRange(location: 5, length: 0))
        view.setSelectedRange(NSRange(location: 10, length: 0))
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\n## Title\n")
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\nTitle\n")
        undo.undo()
        #expect(view.string == "## Para\n## Title\n")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatHeading1(nil)
        view.formatHeading3(nil)
        #expect(view.string.hasPrefix("### Para\n"))
    }

    @Test func checklist() throws {
        let harness = EditorHarness(text: "Buy milk\n- item\n  nested")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- item\n  nested")
        view.setSelectedRange(NSRange(location: 17, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  nested")
        view.setSelectedRange(NSRange(location: 30, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  - [ ] nested")
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "Buy milk\n- [ ] item\n  - [ ] nested")
        undo.undo()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  - [ ] nested")
    }

    @Test func disabledInTheReadingView() {
        let harness = EditorHarness(text: "word")
        let view = harness.textView
        view.isEditable = false
        for action in HaloTextView.formatActions {
            #expect(!view.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")))
        }
        view.setSelectedRange(NSRange(location: 0, length: 4))
        view.formatBold(nil)
        #expect(view.string == "word")
    }
}
