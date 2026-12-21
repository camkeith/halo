import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Switching between styled source and the Reading view (design D5): one scroll view, the
/// top visible block kept in place, the note's text never changed.
@Suite @MainActor struct ModeSwitchTests {
    static let text: String =
        (1...8).map { section in
            "## Section \(section)\n\n"
                + (1...12).map { "Paragraph \($0) of section \(section) with a [[Link \($0)]] and some words to wrap." }
                .joined(separator: "\n\n")
        }.joined(separator: "\n\n") + "\n"

    private func editor() throws -> (NSWindow, NoteEditorScrollView) {
        try? HaloFonts.registerBundledFonts()
        let style = ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ModeSwitchTests")))
        let editor = NoteEditorScrollView(readingStyle: style, actions: .inert)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        editor.sourceView.load(Self.text, runs: [])
        editor.sourceView.sourceStyler = SourceStyler(readingStyle: style)
        window.layoutIfNeeded()
        return (window, editor)
    }

    @Test func switchModes() throws {
        let (_, editor) = try editor()
        let plan = ReadingRenderer.plan(ReadingSource(text: Self.text))
        let third = (Self.text as NSString).range(of: "## Section 3").location
        editor.scroll(editor.sourceView, toOffset: third)
        let sourceTop = try #require(editor.topVisibleOffset(in: editor.sourceView))
        let before = plan.blockIndex(forSource: sourceTop)
        #expect(plan.marks[before].source == third)

        editor.showReading(plan)
        #expect(editor.mode == .reading)
        #expect(editor.documentView === editor.readingView)
        #expect(editor.topBlockIndex() == before)
        let readingTop = try #require(editor.topVisibleOffset(in: editor.readingView))
        #expect((editor.readingView.string as NSString).substring(from: readingTop).hasPrefix("Section 3"))
        #expect(Array(editor.sourceView.string.utf16) == Array(Self.text.utf16))

        editor.showSource()
        #expect(editor.mode == .source)
        #expect(editor.topBlockIndex() == before)
        #expect(Array(editor.sourceView.string.utf16) == Array(Self.text.utf16))
        #expect(editor.sourceView.didSwitchToTextKit1 == false)
        #expect(editor.readingView.didSwitchToTextKit1 == false)
    }

    @Test func oneScrollViewPaintingGroundWithTheMeasure() throws {
        let (_, editor) = try editor()
        #expect(editor.drawsBackground)
        #expect(editor.automaticallyAdjustsContentInsets)
        #expect(srgb(editor.backgroundColor) == HaloTokens.Color.ground.light)
        #expect(editor.sourceView.enclosingScrollView === editor)
        #expect(editor.sourceView.textContainer?.size.width == HaloTokens.Layout.readingMeasure)
        #expect(editor.sourceView.textContainerInset.width == NoteEditorScrollView.textLeading)
        editor.showReading(ReadingRenderer.plan(ReadingSource(text: Self.text)))
        #expect(editor.readingView.enclosingScrollView === editor)
        #expect(editor.readingView.textContainer?.size.width == HaloTokens.Layout.readingMeasure)
        #expect(editor.readingView.isEditable == false)
    }
}
