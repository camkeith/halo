import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Task boxes in both modes and the system find bar (design D11), on TextKit 2 throughout.
@Suite(.serialized) @MainActor struct TaskToggleTests {
    static let text = "- [ ] Buy milk\n- [x] Call Sam\n\n```\n- [ ] not a task\n```\n"

    private func differences(_ a: String, _ b: String) -> Int {
        let left = Array(a.utf16)
        let right = Array(b.utf16)
        guard left.count == right.count else { return Int.max }
        return zip(left, right).filter { $0 != $1 }.count
    }

    @Test func toggleInSourceMode() throws {
        let harness = EditorHarness(text: Self.text)
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.layoutSubtreeIfNeeded()
        let screen = view.firstRect(forCharacterRange: NSRange(location: 3, length: 1), actualRange: nil)
        let point = harness.window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(view.taskMarker(containing: view.characterIndex(at: event)) == 2)
        view.mouseDown(with: event)
        harness.endEvent()
        #expect(view.string.hasPrefix("- [x] Buy milk\n"))
        #expect(differences(view.string, Self.text) == 1)
        undo.undo()
        #expect(view.string == Self.text)

        #expect(view.toggleTask(markerAt: 17))
        #expect(view.string.contains("- [ ] Call Sam"))
        #expect(differences(view.string, Self.text) == 1)
        // A box inside a fence and a non-box offset are left alone.
        let fenced = (Self.text as NSString).range(of: "- [ ] not").location
        #expect(view.taskMarker(containing: fenced + 3) == nil)
        #expect(view.taskMarker(containing: 8) == nil)
        #expect(!view.toggleTask(markerAt: 8))
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
    }

    @Test func toggleInTheReadingView() throws {
        try? HaloFonts.registerBundledFonts()
        let style = ReadingStyle(defaults: try #require(UserDefaults(suiteName: "TaskToggleTests")))
        let editor = NoteEditorScrollView(readingStyle: style, actions: .inert)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        editor.sourceView.load(Self.text, runs: [])
        window.layoutIfNeeded()
        editor.showReading(ReadingRenderer.plan(ReadingSource(text: Self.text)))
        let reading = editor.readingView
        if let layoutManager = reading.textLayoutManager {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
        }
        reading.layoutSubtreeIfNeeded()
        let bitmap = try #require(reading.bitmapImageRepForCachingDisplay(in: reading.bounds))
        reading.cacheDisplay(in: reading.bounds, to: bitmap)
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let boxes = descendants(reading).compactMap { $0 as? TaskBoxView }
        #expect(boxes.count == 2)
        let first = try #require(
            boxes.min { $0.convert($0.bounds, to: reading).minY < $1.convert($1.bounds, to: reading).minY })
        #expect(first.state == .off)
        first.performClick(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        #expect(first.state == .on)
        #expect(editor.sourceView.string.hasPrefix("- [x] Buy milk"))
        #expect(differences(editor.sourceView.string, Self.text) == 1)
        let undo = try #require(editor.sourceView.undoManager)
        undo.undo()
        #expect(editor.sourceView.string == Self.text)
        #expect(reading.textLayoutManager != nil)
        #expect(reading.didSwitchToTextKit1 == false)
        #expect(editor.sourceView.didSwitchToTextKit1 == false)
    }

    @Test func findBar() throws {
        let harness = EditorHarness(text: "Find the word here and the word there.")
        let view = harness.textView
        #expect(view.usesFindBar)
        let item = NSMenuItem(
            title: "Find\u{2026}", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        #expect(view.validateUserInterfaceItem(item))
        view.performTextFinderAction(item)
        #expect(harness.scrollView.isFindBarVisible)
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
    }
}
