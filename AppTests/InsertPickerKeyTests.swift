import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// The insert picker's keys in a real window with a slow library (add-small-requests D3): Return never inserts a row
/// that answers an earlier search, and leaves the key to an input method that is composing.
@Suite(.serialized) @MainActor struct InsertPickerKeyTests {
    /// A library whose answers the test lets go.
    @MainActor private final class Library {
        var rows: [String: [String]] = ["": ["recent", "older"]]
        var answered: Set<String> = [""]
        private(set) var asked: [String] = []

        func load(_ query: String) async -> [InsertSection] {
            asked.append(query)
            while !answered.contains(query), !Task.isCancelled { await Task.yield() }
            return [
                InsertSection(
                    title: "Results",
                    items: (rows[query] ?? []).map { InsertItem(kind: .note, itemID: $0, title: $0, detail: "Today") })
            ]
        }
    }

    @MainActor private struct Rig {
        let library = Library()
        let model: InsertPickerModel
        let window: NSWindow
        let inserted: Box

        @MainActor final class Box { var ids: [String] = [] }

        init() async throws {
            let library = library
            let box = Box()
            inserted = box
            let model = InsertPickerModel { query, _ in await library.load(query) }
            self.model = model
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: InsertPicker(model: model, insert: { box.ids.append($0.itemID) }, chooseFile: {}))
            window.makeKeyAndOrderFront(nil)
            let window = window
            try await waitUntil { model.hasLoaded && window.firstResponder is NSTextView }
            try #require(window.firstResponder is NSTextView)
        }

        var editor: NSTextView? { window.firstResponder as? NSTextView }

        func press(_ key: Key) async {
            window.sendEvent(key.event(in: window))
            try? await Task.sleep(for: .milliseconds(50))
        }

        /// Types a word and waits until its search is running and unanswered.
        func type(_ text: String) async throws {
            editor?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            let (library, model) = (library, model)
            try await waitUntil { library.asked.contains(model.query) }
            try #require(library.asked.last == model.query)
        }
    }

    @Test func returnWaitsForTheRowsOfTheTypedWords() async throws {
        let rig = try await Rig()
        defer { rig.window.close() }
        rig.library.rows["bud"] = ["budget", "recent"]
        try await rig.type("bud")
        await rig.press(.returnKey)
        #expect(rig.inserted.ids.isEmpty)
        rig.library.answered.insert("bud")
        try await waitUntil { !rig.inserted.ids.isEmpty }
        #expect(rig.inserted.ids == ["budget"])
    }

    @Test func returnBeforeMoreTypingInsertsNothing() async throws {
        let rig = try await Rig()
        defer { rig.window.close() }
        rig.library.rows = ["bud": ["budget"], "budapest": ["trip"]]
        try await rig.type("bud")
        await rig.press(.returnKey)
        try await rig.type("apest")
        rig.library.answered = ["bud", "budapest"]
        let model = rig.model
        try await waitUntil { model.selected?.itemID == "trip" }
        #expect(model.selected?.itemID == "trip")
        #expect(rig.inserted.ids.isEmpty)
        await rig.press(.returnKey)
        #expect(rig.inserted.ids == ["trip"])
    }

    /// The keyboard stays in the field, so VoiceOver hears the row the arrow keys choose.
    @Test func theArrowKeysSayTheChosenRow() async throws {
        let rig = try await Rig()
        defer { rig.window.close() }
        var said: [String] = []
        rig.model.announce = { said.append($0) }
        // The Notes segment, so the catalog's Blocks rows, listed first in All, are not among them.
        let model = rig.model
        model.filter = .notes
        try await waitUntil { model.rows.map(\.itemID) == ["recent", "older"] }
        await rig.press(.down)
        await rig.press(.up)
        // At the end of the list the row is said again.
        await rig.press(.up)
        #expect(said == ["older, note, Today", "recent, note, Today", "recent, note, Today"])
    }

    @Test func returnWhileComposingIsLeftToTheInputMethod() async throws {
        let rig = try await Rig()
        defer { rig.window.close() }
        let none = NSRange(location: NSNotFound, length: 0)
        rig.editor?.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(rig.editor?.hasMarkedText() == true)
        rig.library.answered.insert(rig.model.query)
        await rig.press(.returnKey)
        #expect(rig.inserted.ids.isEmpty)
    }
}
