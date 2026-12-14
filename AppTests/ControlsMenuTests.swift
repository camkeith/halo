import AppKit
import Testing

@testable import Halo

/// Controls menu validation (add-transcript-player D13): a disabled item leaves Space and the brackets to the view.
@Suite @MainActor struct ControlsMenuTests {
    @Test func itemsActOnlyWithAPlayableDictationAndNoTextBeingEdited() {
        let reading = NSTextView()
        reading.isEditable = false
        let field = NSTextView()
        field.isEditable = true
        let button = NSButton(title: "Copy", target: nil, action: nil)
        let list = NSView()
        #expect(MainWindowController.playbackEnabled(canControl: true, firstResponder: reading))
        #expect(MainWindowController.playbackEnabled(canControl: true, firstResponder: list))
        #expect(MainWindowController.playbackEnabled(canControl: true, firstResponder: nil))
        #expect(!MainWindowController.playbackEnabled(canControl: true, firstResponder: field))
        #expect(!MainWindowController.playbackEnabled(canControl: true, firstResponder: button))
        #expect(!MainWindowController.playbackEnabled(canControl: false, firstResponder: reading))
    }

    @Test func theControlsMenuSitsBetweenViewAndWindow() throws {
        let titles = MainMenu.make().items.map(\.title)
        let view = try #require(titles.firstIndex(of: "View"))
        #expect(titles[view + 1] == "Controls")
        #expect(titles[view + 2] == "Window")
    }
}
