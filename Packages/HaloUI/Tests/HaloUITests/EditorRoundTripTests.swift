import AppKit
import Testing

@testable import HaloUI

/// Styling never changes a byte (design D3 "Round trip first"): each HaloNotes fixture,
/// loaded, styled, edited and un-edited, leaves the text view's string identical.
@Suite @MainActor struct EditorRoundTripTests {
    @Test func fixturesAreFound() {
        #expect(NoteFixtures.names.count >= 7)
    }

    @Test(arguments: NoteFixtures.names)
    func styledEditedAndUneditedIsIdentical(_ name: String) async throws {
        let text = try NoteFixtures.text(name)
        let harness = EditorHarness(text: text)
        let view = harness.textView
        view.sourceStyler = SourceStyler(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: #function))))
        await view.sourceStyler?.waitUntilIdle()
        #expect(Array(view.string.utf16) == Array(text.utf16))

        let length = (text as NSString).length
        let positions = Set([0, length / 3, length / 2, length]).sorted()
        for position in positions {
            view.setSelectedRange(NSRange(location: position, length: 0))
            for character in "x`[" { view.insertText(String(character), replacementRange: view.selectedRange()) }
            for _ in 0..<3 { view.deleteBackward(nil) }
            await view.sourceStyler?.waitUntilIdle()
            #expect(Array(view.string.utf16) == Array(text.utf16), "after an edit at \(position)")
        }

        if let layoutManager = view.textLayoutManager {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
        }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
        view.cacheDisplay(in: view.visibleRect, to: bitmap)
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
        #expect(Array(view.string.utf16) == Array(text.utf16))
    }
}
