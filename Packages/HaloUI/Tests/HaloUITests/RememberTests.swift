import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Remember… on chosen words (add-agent-memory D4).
@Suite(.serialized) @MainActor struct RememberTests {
    @Test func aDictationOffersItOverSelectedWords() throws {
        let reading = ReadingTextView(usingTextLayoutManager: true)
        reading.string = "Jon leads Harbor"
        reading.setSelectedRange(NSRange(location: 0, length: 3))
        func titles() throws -> [String] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return reading.menu(for: event)?.items.map(\.title) ?? []
        }
        #expect(try !titles().contains("Remember…"), "memory is off")
        var words: [String] = []
        reading.remember = { words.append($0) }
        #expect(try titles().first == "Remember…")
        reading.rememberSelection(nil)
        #expect(words == [(reading.string as NSString).substring(with: reading.selectedRange())])
    }

    @Test func theSheetFitsItsWords() {
        let sheet = NSHostingView(
            rootView: MemoryEditorSheet(
                input: "Jon leads Harbor", caption: "Halo keeps this as a fact.", save: { _, _ in .saved }, close: {}))
        #expect(sheet.fittingSize.width == 520 && sheet.fittingSize.height > 100)
    }
}
