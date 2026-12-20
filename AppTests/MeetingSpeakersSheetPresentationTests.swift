import AppKit
import Foundation
import HaloUI
import SwiftUI
import Testing

/// The Speakers sheet presented over a page in Halo, where an application runs and AppKit applies a sheet window's
/// size (add-meeting-speakers round 4, U5): Save that refuses a name grows the sheet by its reason line, and the
/// reason is not clipped. `swift test` has no running application, so HaloUI's tests only check what the sheet asks
/// of its window.
@MainActor @Suite(.serialized) struct MeetingSpeakersSheetPresentationTests {
    private struct Page: View {
        let sheet: MeetingSpeakersSheet
        @State var shown = true
        var body: some View {
            Color.clear.frame(width: 640, height: 560).sheet(isPresented: $shown) { sheet }
        }
    }

    private func firstField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        let fields = view.subviews.compactMap(firstField)
        return fields.max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
    }

    @Test func aRefusedNameGrowsThePresentedSheet() async throws {
        let state = MeetingSpeakersSheetState(
            content: .speakers([
                .init(id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil),
                .init(id: "b", placeholder: "Speaker 2", name: "Jon", timeSpoken: "1 minute", longestLineID: nil),
            ]), audioKept: true)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: Page(sheet: MeetingSpeakersSheet(state: state, focus: "a") { _ in }))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try #require(await eventually { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        try await Task.sleep(for: .milliseconds(500))
        let before = sheet.frame.height
        let field = try #require(firstField(in: content), "no name field")
        sheet.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(200))
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("Me", replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
        } else {
            // Another window has the focus: type as AppKit reports a keystroke, then press Return.
            field.stringValue = "Me"
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
            field.sendAction(field.action, to: field.target)
        }
        #expect(await eventually { sheet.frame.height > before }, "the sheet did not grow from \(before)")
        #expect(window.attachedSheet === sheet, "Save closed the sheet with a refused name")
        #expect(
            await eventually { content.fittingSize.height <= sheet.contentLayoutRect.height + 1 },
            "the reason is clipped: \(content.fittingSize) in \(sheet.contentLayoutRect)")
    }
}
