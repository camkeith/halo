import AppKit
import HaloCore
import Testing

@testable import HaloUI

/// The composer's TextKit 2 field (add-ask D11, D13; composer spec R2.5, R2.8, 8.1). AppKit only: layout needs no
/// window server, and pastes read a private pasteboard so the owner's clipboard is never touched.
@Suite @MainActor struct AskComposerFieldTests {
    private final class Recorder {
        var returns = 0
        var commandReturns = 0
        var escapes = 0
        var history: [AskHistoryDirection] = []
        var longPastes: [String] = []
        var focus: [Bool] = []
    }

    private func makeField(width: CGFloat = 240, maxLines: Int = 10) -> (AskComposerFieldView, Recorder) {
        let view = AskComposerFieldView(frame: NSRect(x: 0, y: 0, width: width, height: 20))
        let recorder = Recorder()
        let field = view.textView
        field.maxLines = maxLines
        field.isLongPaste = { $0.count > 1_000 }
        field.actions = AskComposerFieldActions(
            onReturn: { recorder.returns += 1 },
            onCommandReturn: { recorder.commandReturns += 1 },
            onEscape: { recorder.escapes += 1 },
            onHistory: { direction in
                recorder.history.append(direction)
                return true
            },
            onLongPaste: { recorder.longPastes.append($0) },
            onFocusChange: { recorder.focus.append($0) }
        )
        view.layoutSubtreeIfNeeded()
        return (view, recorder)
    }

    private func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private let returnKey: (UInt16, String) = (36, "\r")
    private let upKey: (UInt16, String) = (126, String(UnicodeScalar(NSUpArrowFunctionKey)!))
    private let downKey: (UInt16, String) = (125, String(UnicodeScalar(NSDownArrowFunctionKey)!))

    @Test func nativeEditsRedrawThePlaceholder() throws {
        let (view, _) = makeField()
        let field = view.textView
        field.placeholder = "Ask anything"
        let hint = try #require(
            field.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Ask anything" })
        #expect(!hint.isHidden)
        #expect(hint.hitTest(.zero) == nil)
        field.insertText("how", replacementRange: NSRange(location: 0, length: 0))
        #expect(hint.isHidden)
        #expect(field.string == "how")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        field.insertText("e", replacementRange: field.selectedRange())
        #expect(hint.isHidden)
        #expect(field.selectedRange().location == 2)
        field.selectAll(nil)
        field.deleteBackward(nil)
        #expect(field.string.isEmpty)
        #expect(!hint.isHidden)
        field.replaceAll(with: "Restored draft")
        #expect(hint.isHidden)
        field.replaceAll(with: "")
        #expect(!hint.isHidden)
    }

    @Test func placeholderMatchesAccessibilityOnFirstLayoutAndResize() throws {
        let field = AskComposerTextView()
        let full = "Ask about your meetings, notes and dictations"
        let compact = "Ask anything"
        field.placeholder = full
        field.shortPlaceholder = compact
        let hint = try #require(field.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(field.bounds.width == 0)
        #expect(hint.stringValue == full)
        #expect(field.accessibilityPlaceholderValue() == full)
        #expect(!hint.isAccessibilityElement())

        for (width, expected) in [(320.0, compact), (440, full), (320, compact), (0, full)] {
            field.setFrameSize(NSSize(width: width, height: AskComposerTextView.lineHeight))
            #expect(hint.stringValue == expected)
            #expect(field.accessibilityPlaceholderValue() == expected)
        }
    }

    @Test func heightGrowsOneLinePerWrappedLineAndStopsAtTheCap() {
        let (view, _) = makeField(width: 240, maxLines: 10)
        let line = AskComposerTextView.lineHeight
        #expect(view.fittingHeight(forWidth: 240) == line)
        var heights: [CGFloat] = []
        var text = ""
        for _ in 0..<160 {
            text += "word "
            view.textView.replaceAll(with: text)
            heights.append(view.fittingHeight(forWidth: 240))
        }
        // Whole lines only, never more than one line per added word, never shrinking while text grows.
        for (previous, next) in zip(heights, heights.dropFirst()) {
            #expect(next == previous || next == previous + line)
        }
        #expect(heights.allSatisfy { $0.truncatingRemainder(dividingBy: line) == 0 })
        #expect(heights.contains(line * 2))
        #expect(heights.last == line * 10)
        #expect(view.textView.visualLineCount(forWidth: 240) > 10)
    }

    @Test func theQuickAskCapIsSixLines() {
        let (view, _) = makeField(width: 240, maxLines: 6)
        view.textView.replaceAll(with: "a\n")
        #expect(view.fittingHeight(forWidth: 240) == AskComposerTextView.lineHeight * 2)
        view.textView.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(view.textView.caretIsOnLastLine)
        #expect(!view.textView.caretIsOnFirstLine)
        view.textView.replaceAll(with: Array(repeating: "line", count: 12).joined(separator: "\n"))
        #expect(view.fittingHeight(forWidth: 240) == AskComposerTextView.lineHeight * 6)
    }

    @Test func returnSendsOnlyWithoutMarkedText() {
        let (view, recorder) = makeField()
        let field = view.textView
        field.keyDown(with: key(returnKey.0, returnKey.1))
        #expect(recorder.returns == 1)
        field.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        #expect(field.hasMarkedText())
        field.keyDown(with: key(returnKey.0, returnKey.1))
        #expect(recorder.returns == 1)
    }

    @Test func modifiedReturnsAddALineOrSendNow() {
        let (view, recorder) = makeField()
        let field = view.textView
        field.replaceAll(with: "a")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        field.keyDown(with: key(returnKey.0, returnKey.1, modifiers: .shift))
        field.keyDown(with: key(returnKey.0, returnKey.1, modifiers: .option))
        #expect(field.string == "a\n\n")
        #expect(recorder.returns == 0)
        field.keyDown(with: key(returnKey.0, returnKey.1, modifiers: .command))
        #expect(recorder.commandReturns == 1)
    }

    @Test func escapeReportsAndNeverClears() {
        let (view, recorder) = makeField()
        view.textView.replaceAll(with: "draft")
        view.textView.keyDown(with: key(53, "\u{1b}"))
        #expect(recorder.escapes == 1)
        #expect(view.textView.string == "draft")
    }

    @Test func historyKeysYieldToMarkedTextMenusAndDictation() {
        let (view, recorder) = makeField()
        let field = view.textView
        field.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        field.keyDown(with: key(upKey.0, upKey.1))
        field.keyDown(with: key(downKey.0, downKey.1))
        #expect(recorder.history.isEmpty)
        field.unmarkText()
        field.replaceAll(with: "")

        field.menuOpen = true
        field.keyDown(with: key(upKey.0, upKey.1))
        field.keyDown(with: key(downKey.0, downKey.1))
        #expect(recorder.history.isEmpty)
        field.menuOpen = false

        field.dictating = true
        field.keyDown(with: key(upKey.0, upKey.1))
        field.keyDown(with: key(downKey.0, downKey.1))
        #expect(recorder.history.isEmpty)
        field.dictating = false

        field.keyDown(with: key(upKey.0, upKey.1))
        #expect(recorder.history == [.up])
    }

    @Test func firstAndLastLineDetectionFollowsWrappedLines() {
        let (view, recorder) = makeField(width: 160)
        let field = view.textView
        let text = "one two three four five six seven eight nine ten"
        field.replaceAll(with: text)
        #expect(field.visualLineCount(forWidth: 160) >= 2)

        field.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(field.caretIsOnFirstLine)
        #expect(!field.caretIsOnLastLine)

        field.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        #expect(!field.caretIsOnFirstLine)
        #expect(field.caretIsOnLastLine)

        // Up on the wrapped last line moves the caret instead of recalling history.
        field.keyDown(with: key(upKey.0, upKey.1))
        #expect(recorder.history.isEmpty)
        field.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(!field.caretIsOnFirstLine)
    }

    @Test func aLongPasteBecomesACardAndLeavesTheText() {
        let (view, recorder) = makeField()
        let field = view.textView
        let board = NSPasteboard(name: NSPasteboard.Name("halo-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        field.pasteboard = board
        field.replaceAll(with: "keep")
        field.setSelectedRange(NSRange(location: 4, length: 0))

        let long = String(repeating: "x", count: 1_200)
        board.clearContents()
        board.setString(long, forType: .string)
        field.paste(nil)
        #expect(recorder.longPastes == [long])
        #expect(field.string == "keep")

        board.clearContents()
        board.setString(" short", forType: .string)
        field.paste(nil)
        #expect(field.string == "keep short")
        #expect(recorder.longPastes.count == 1)
    }

    @Test func focusIsPublishedOnBecomeAndResign() {
        let (view, recorder) = makeField()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view.textView))
        #expect(view.textView.isFocused)
        #expect(window.makeFirstResponder(nil))
        #expect(!view.textView.isFocused)
        #expect(recorder.focus == [true, false])
    }

    @Test func theHandleInsertsAtTheCaretWithoutThePasteboard() {
        let (view, _) = makeField()
        let handle = AskComposerFieldHandle()
        handle.textView = view.textView
        let before = NSPasteboard.general.changeCount
        handle.replace(with: AskInput("Hello world"), caretAtStart: false)
        view.textView.setSelectedRange(NSRange(location: 5, length: 0))
        handle.insert(" there")
        #expect(view.textView.string == "Hello there world")
        handle.replace(with: AskInput("recalled"), caretAtStart: true)
        #expect(view.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(NSPasteboard.general.changeCount == before)
    }
}
