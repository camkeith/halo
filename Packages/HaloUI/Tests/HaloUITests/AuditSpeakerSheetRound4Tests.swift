import AppKit
import Foundation
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// Audit round 4 (run): the reason line through focus, edits and Save in a key window. Kept from the audit.
@MainActor @Suite(.serialized) struct AuditSpeakerSheetRound4Tests {
    private let state = MeetingSpeakersSheetState(
        content: .speakers([
            .init(id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil),
            .init(id: "b", placeholder: "Speaker 2", name: "Jon", timeSpoken: "1 minute", longestLineID: nil),
        ]), audioKept: true)

    private final class Box { var finished: [[String: String?]?] = [] }

    private func settle(_ seconds: Double = 0.4) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func fields(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable { found.append(field) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// Focuses the field and types through its field editor when the window can take the focus, or else sets the
    /// text and tells the field's delegate, as AppKit does after a keystroke.
    private func type(_ text: String, into field: NSTextField, window: NSWindow) async throws {
        let took = window.makeFirstResponder(field)
        try await settle(0.2)
        if let editor = field.currentEditor() as? NSTextView {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        } else {
            print("AUDIT no field editor: took=\(took) key=\(window.isKeyWindow) app=\(NSApp != nil)")
            field.stringValue = text
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        try await settle(0.2)
    }

    private func submit(_ field: NSTextField) async throws {
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertNewline(nil)
        } else {
            field.sendAction(field.action, to: field.target)
        }
        try await settle()
    }

    @Test func theReasonLineLivesUntilAnEdit() async throws {
        let box = Box()
        let host = NSHostingView(rootView: MeetingSpeakersSheet(state: state, focus: "a") { box.finished.append($0) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await settle(1)
        let plain = host.fittingSize.height
        let found = fields(in: host)
        try #require(found.count == 2, "fields: \(found.count)")
        let (a, b) = (found[0], found[1])

        // Save refuses "Me" and keeps the sheet open with the reason.
        try await type("Me", into: a, window: window)
        try await submit(a)
        #expect(box.finished.isEmpty, "Save closed the sheet with a refused name")
        let refused = host.fittingSize.height
        #expect(refused > plain, "no reason line after Save: \(plain) and \(refused)")
        #expect(a.stringValue == "Me", "the typed name changed: \(a.stringValue)")

        // Focus moves away and back: the reason stays.
        window.makeFirstResponder(b)
        try await settle()
        window.makeFirstResponder(a)
        try await settle()
        #expect(host.fittingSize.height == refused, "the reason line went with the focus")

        // An invisible name: refused with its own reason, the field keeps what was typed.
        try await type("\u{2060}", into: a, window: window)
        #expect(host.fittingSize.height == plain, "an edit kept the old reason")
        try await submit(a)
        #expect(box.finished.isEmpty)
        #expect(host.fittingSize.height > plain)

        // A real name in another script saves exactly.
        try await type("M\u{1EB9}", into: a, window: window)
        #expect(host.fittingSize.height == plain)
        try await submit(a)
        let saved = try #require(box.finished.first ?? nil)
        #expect(saved == ["a": "M\u{1EB9}"])
    }

    /// Two refused fields: both reasons show, the first takes the focus, and fixing one keeps the other's reason.
    @Test func twoRefusedFields() async throws {
        let box = Box()
        let host = NSHostingView(rootView: MeetingSpeakersSheet(state: state, focus: "a") { box.finished.append($0) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await settle(1)
        let plain = host.fittingSize.height
        let found = fields(in: host)
        try #require(found.count == 2)
        let (a, b) = (found[0], found[1])
        try await type("Others", into: b, window: window)
        try await type("Speaker 3", into: a, window: window)
        try await submit(a)
        #expect(box.finished.isEmpty)
        let both = host.fittingSize.height
        #expect(both > plain)
        try await type("Ana", into: a, window: window)
        let one = host.fittingSize.height
        #expect(one > plain && one < both, "\(plain) \(one) \(both)")
        try await submit(a)
        #expect(box.finished.isEmpty, "Save went through with a refused second field")
        try await type("Bea", into: b, window: window)
        try await submit(b)
        let saved = try #require(box.finished.first ?? nil)
        #expect(saved == ["a": "Ana", "b": "Bea"])
    }
}
