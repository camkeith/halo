import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Undo and Redo reach whatever follows a text: each kind of field Halo has, at once, and only once.
@Suite(.serialized) @MainActor struct UndoneTextReporterTests {
    enum Field: String, CaseIterable { case ask, correction, textField, growingTextField, textEditor }
    enum Edit: String, CaseIterable { case type, delete, paste }

    init() { UndoneTextReporter.start() }

    private static func window(_ view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }

    private static func press(_ key: String, _ code: UInt16, in view: NSTextView) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        view.keyDown(with: event)
    }

    private static func make(_ edit: Edit, in view: NSTextView) throws {
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        switch edit {
        case .type: try press("X", 7, in: view)
        case .delete: try press("\u{7f}", 51, in: view)
        case .paste:
            let pasteboard = NSPasteboard.withUniqueName()
            pasteboard.setString(" pasted", forType: .string)
            #expect(view.readSelection(from: pasteboard))
            pasteboard.releaseGlobally()
        }
        view.breakUndoCoalescing()
        endEvent()
    }

    /// Lets the main run loop close the undo manager's event group.
    private static func endEvent() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }

    /// As the Edit menu does it.
    private static func undo(_ view: NSTextView) { view.tryToPerform(Selector(("undo:")), with: nil) }
    private static func redo(_ view: NSTextView) { view.tryToPerform(Selector(("redo:")), with: nil) }

    private final class Model: ObservableObject {
        @Published var text = "Jon leads Harbor"
        var sent: [String] = []
    }

    /// Redraws with every change, as a real screen does.
    private struct Screen: View {
        @ObservedObject var model: Model
        let field: Field

        var body: some View {
            switch field {
            case .ask:
                AskComposerField(
                    text: $model.text, placeholder: "Ask", maxLines: 8, isLongPaste: { _ in false },
                    actions: .init(onReturn: { model.sent.append(model.text) }))
            case .textField: TextField("Name", text: $model.text).onSubmit { model.sent.append(model.text) }
            case .growingTextField:
                TextField("Name", text: $model.text, axis: .vertical).onSubmit { model.sent.append(model.text) }
            case .textEditor: TextEditor(text: $model.text)
            case .correction: CorrectionTextView(text: $model.text)
            }
        }
    }

    @Test(arguments: Field.allCases, Edit.allCases)
    func theFieldFollowsUndoAndRedo(_ field: Field, _ edit: Edit) throws {
        let model = Model()
        let window = Self.window(NSHostingView(rootView: Screen(model: model, field: field).frame(width: 500)))
        Self.endEvent()
        window.makeFirstResponder(window.contentView?.firstEditable)
        let view = try #require(window.firstResponder as? NSTextView)
        let words = model.text
        try Self.make(edit, in: view)
        let once = model.text
        #expect(once == view.string && once != words)
        try Self.make(edit, in: view)
        let twice = model.text
        #expect(twice == view.string && twice != once)

        Self.undo(view)
        #expect(view.string == once && model.text == once)
        Self.endEvent()
        Self.undo(view)
        #expect(view.string == words && model.text == words)
        Self.redo(view)
        #expect(view.string == once && model.text == once)
        Self.endEvent()
        Self.redo(view)
        #expect(view.string == twice && model.text == twice)

        // Return in the same event as Undo sends what is shown.
        guard [.ask, .textField, .growingTextField].contains(field) else { return }
        Self.undo(view)
        try Self.press("\r", 36, in: view)
        #expect(model.sent == [once])
    }

    /// One report for one Undo, with either text system, however many places it changed.
    @Test(arguments: [false, true]) func oneUndoIsReportedOnce(_ isTextKit2: Bool) throws {
        let view = NSTextView(usingTextLayoutManager: isTextKit2)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        view.allowsUndo = true
        let other = NSTextView(usingTextLayoutManager: isTextKit2)
        other.allowsUndo = true
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        host.addSubview(view)
        host.addSubview(other)
        let window = Self.window(host)
        window.makeFirstResponder(view)
        try Self.make(.type, in: view)
        try Self.make(.paste, in: view)

        let reports = Reports(view)
        let others = Reports(other)
        for (act, text) in [
            (Self.undo, "X"), (Self.undo, ""), (Self.redo, "X"), (Self.redo, "X pasted"),
        ] {
            reports.texts = []
            act(view)
            #expect(reports.texts == [text])
            Self.endEvent()
            #expect(reports.texts == [text], "nothing comes later")
        }
        #expect(others.texts == [])
        // Nothing of the Undo is left over: typing is reported by AppKit alone.
        reports.texts = []
        try Self.press("Y", 16, in: view)
        #expect(reports.texts == ["X pastedY"])
        // Undo of something that is not text says nothing.
        view.breakUndoCoalescing()
        Self.endEvent()
        reports.texts = []
        window.undoManager?.registerUndo(withTarget: window) { _ in }
        Self.endEvent()
        window.undoManager?.undo()
        #expect(reports.texts == [] && view.string == "X pastedY")
    }

    /// Text an input method is composing, and typing after an Undo, keep their own steps.
    @Test func composingAndTypingKeepTheirSteps() throws {
        let harness = EditorHarness()
        let view = harness.textView
        let reports = Reports(view)
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        view.insertText("火", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.breakUndoCoalescing()
        harness.endEvent()
        for key in ["a", "b"] { try Self.press(key, 0, in: view) }
        view.breakUndoCoalescing()
        harness.endEvent()
        Self.undo(view)
        #expect(view.string == "火" && reports.texts.last == "火" && !view.hasMarkedText())
        harness.endEvent()
        try Self.press("c", 8, in: view)
        harness.endEvent()
        Self.undo(view)
        #expect(view.string == "火" && reports.texts.last == "火")
        harness.endEvent()
        Self.undo(view)
        #expect(view.string == "" && reports.texts.last == "")
    }

    /// A note's styles and marks of outside text after Undo are those of the same text loaded fresh.
    @Test func aNoteIsStyledAfterUndo() async throws {
        let text = "# Plan\n\nJon **leads** Harbor\n\n```\ncode\n```\n\nEnd"
        let outside = [EditorTaintRun(start: 8, end: 11, label: .thirdParty)]
        let harness = EditorHarness(text: text, runs: outside)
        let view = harness.textView
        let style = ReadingStyle(defaults: try #require(UserDefaults(suiteName: "halo-undo-\(UUID().uuidString)")))
        let styler = SourceStyler(readingStyle: style)
        view.sourceStyler = styler
        styler.styleAll()
        func fresh(_ text: String, _ runs: [EditorTaintRun]) -> NSAttributedString {
            let other = EditorHarness(text: text, runs: runs).textView
            let styler = SourceStyler(readingStyle: style)
            other.sourceStyler = styler
            styler.styleAll()
            return other.attributedString()
        }
        func styles(_ text: NSAttributedString) -> [String] {
            (0..<text.length).map { index in
                let font = text.attribute(.font, at: index, effectiveRange: nil) as? NSFont
                let color = text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
                let parts = color?.usingColorSpace(.sRGB).map {
                    [$0.redComponent, $0.greenComponent, $0.alphaComponent]
                }
                return "\(font?.fontName ?? "") \(font?.pointSize ?? 0) \(parts ?? [])"
            }
        }
        // Removing the fence turns all after it; Bold changes two places in one step.
        view.setSelectedRange(NSRange(location: 8, length: 27))
        try Self.press("\u{7f}", 51, in: view)
        view.breakUndoCoalescing()
        harness.endEvent()
        let removed = view.string
        view.setSelectedRange(NSRange(location: 2, length: 4))
        view.formatBold(nil)
        harness.endEvent()
        await styler.waitUntilIdle()
        let bold = view.string
        #expect(bold.hasPrefix("# **Plan**"))

        for (act, expected) in [(Self.undo, removed), (Self.undo, text), (Self.redo, removed), (Self.redo, bold)] {
            act(view)
            harness.endEvent()
            await styler.waitUntilIdle()
            let runs = expected == text ? outside : []
            #expect(view.string == expected && view.taintRuns == runs)
            #expect(styles(view.attributedString()) == styles(fresh(expected, runs)), "\(expected)")
        }
    }
}

/// What the observers of one text view heard.
@MainActor private final class Reports {
    var texts: [String] = []

    init(_ view: NSTextView) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(heard(_:)), name: NSText.didChangeNotification, object: view)
    }

    @objc private func heard(_ notification: Notification) {
        texts.append((notification.object as? NSTextView)?.string ?? "")
    }
}

extension NSView {
    fileprivate var firstEditable: NSView? {
        if let field = self as? NSTextField, field.isEditable { return field }
        if let text = self as? NSTextView, text.isEditable { return text }
        return subviews.lazy.compactMap(\.firstEditable).first
    }
}
