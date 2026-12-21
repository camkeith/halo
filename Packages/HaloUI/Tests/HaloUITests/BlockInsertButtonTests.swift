import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The block "+" in the gutter (add-notes-live-editing D2, D16): beside the block at the pointer's height or the
/// caret's block, its catalog placed after that block, never a character in the note.
@Suite(.serialized) @MainActor struct BlockInsertButtonTests {
    private func editor(_ text: String, runs: [EditorTaintRun] = [], height: CGFloat = 600) throws -> (
        NSWindow, NoteEditorScrollView
    ) {
        try? HaloFonts.registerBundledFonts()
        let style = ReadingStyle(defaults: try #require(UserDefaults(suiteName: "BlockInsertButtonTests")))
        let editor = NoteEditorScrollView(readingStyle: style, actions: .inert)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: height), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        editor.sourceView.load(text, runs: runs)
        editor.sourceView.completionSource = CompletionSource(notes: { [NoteCandidate(title: "Roadmap")] })
        window.layoutIfNeeded()
        window.orderFront(nil)
        window.makeFirstResponder(editor.sourceView)
        return (window, editor)
    }

    /// The vertical middle of the line holding `offset`, in view coordinates.
    private func lineMidY(_ view: HaloTextView, _ offset: Int) throws -> CGFloat {
        let layout = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage)
        let location = try #require(storage.location(storage.documentRange.location, offsetBy: offset))
        layout.ensureLayout(for: layout.documentRange)
        let fragment = try #require(layout.textLayoutFragment(for: location))
        let lineOffset =
            offset - storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        let line = try #require(
            fragment.textLineFragments.first { NSLocationInRange(lineOffset, $0.characterRange) }
                ?? fragment.textLineFragments.last)
        return fragment.layoutFragmentFrame.minY + line.typographicBounds.midY + view.textContainerOrigin.y
    }

    private func move(_ view: HaloTextView, to point: NSPoint) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0,
                pressure: 0))
        view.mouseMoved(with: event)
    }

    private func leave(_ view: HaloTextView) throws {
        let event = try #require(
            NSEvent.enterExitEvent(
                with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0,
                userData: nil))
        view.mouseExited(with: event)
    }

    private func choose(_ component: NoteComponent, from view: HaloTextView) throws {
        let item = try #require(view.blockPlusMenu().items.first { $0.identifier == component.itemIdentifier })
        #expect(view.validateUserInterfaceItem(item))
        view.insertNoteComponent(item)
    }

    private func range(of needle: String, in view: HaloTextView) -> NSRange {
        (view.string as NSString).range(of: needle)
    }

    @Test func checklistAfterAParagraph() throws {
        let (window, editor) = try editor("Plans for Jon\n\nNext")
        defer { window.close() }
        let view = editor.sourceView
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 2)))
        #expect(view.blockPlus.block == NSRange(location: 0, length: 13))
        try choose(.checklist, from: view)
        #expect(view.string.hasPrefix("Plans for Jon\n\n- [ ] "))
        #expect(view.string.hasSuffix("Next"))
        #expect(HaloMarkdown.parse(view.string).blocks.first?.kind == .paragraph)
        #expect(view.undoManager?.undoActionName == "Insert Checklist")
    }

    @Test func followsThePointerThenTheCaret() throws {
        let (window, editor) = try editor("Alpha\n\nBeta\n\nGamma")
        defer { window.close() }
        let view = editor.sourceView
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let beta = range(of: "Beta", in: view)
        let y = try lineMidY(view, beta.location)
        try move(view, to: NSPoint(x: 300, y: y))
        #expect(view.blockPlus.block == beta)
        #expect(!view.blockPlus.isHidden)
        #expect(abs(view.blockPlus.frame.midY - y) < 1)
        // Left over the gutter, then onto the "+" and to its lower edge: it keeps its block.
        try move(view, to: NSPoint(x: 2, y: y))
        #expect(view.blockPlus.block == beta)
        let button = view.blockPlus.frame
        try move(view, to: NSPoint(x: button.midX, y: button.maxY - 1))
        #expect(view.blockPlus.block == beta)
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, range(of: "Gamma", in: view).location)))
        #expect(view.blockPlus.block == range(of: "Gamma", in: view))
        // The pointer leaves the text view: the caret's block.
        try leave(view)
        #expect(view.blockPlus.block == NSRange(location: 0, length: 5))
        view.setSelectedRange(NSRange(location: beta.location + 1, length: 0))
        #expect(view.blockPlus.block == beta)
    }

    @Test func linkBesideAnotherBlockGoesAfterIt() throws {
        let (window, editor) = try editor("Alpha\n\nBeta")
        defer { window.close() }
        let view = editor.sourceView
        view.presentChooser = { _, _, done in done(.text("[[Roadmap]]")) }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 8)))
        try choose(.link, from: view)
        #expect(view.string.hasPrefix("Alpha\n\nBeta\n\n[[Roadmap]]"))
    }

    /// With the pointer at the second of three lines typed with Return, the "+" and a table from it go there.
    @Test func linesTypedWithReturn() throws {
        let (window, editor) = try editor("One\nTwo\nThree")
        defer { window.close() }
        let view = editor.sourceView
        view.presentChooser = { _, _, done in done(.table(columns: 2, rows: 1)) }
        let y = try lineMidY(view, 5)
        try move(view, to: NSPoint(x: 300, y: y))
        #expect(view.blockPlus.block == NSRange(location: 4, length: 3))
        #expect(abs(view.blockPlus.frame.midY - y) < 1)
        try choose(.table, from: view)
        #expect(view.string.hasPrefix("One\nTwo\n\n|"))
        #expect(view.string.hasSuffix("\nThree"))
    }

    /// A table beside a top-level item whose nested items reach below the visible rect goes after them, scrolls
    /// into view and is announced once.
    @Test func tableAfterANestedItem() throws {
        let nested = (1...80).map { "  - n\($0)" }.joined(separator: "\n")
        let (window, editor) = try editor("- a\n" + nested + "\n- b", height: 300)
        defer { window.close() }
        let view = editor.sourceView
        var heard: [String] = []
        view.announce = { heard.append($0) }
        view.presentChooser = { _, _, done in done(.table(columns: 2, rows: 1)) }
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 1)))
        #expect(view.blockPlus.block.location == 0)
        try choose(.table, from: view)
        let table = range(of: "\n\n|", in: view)
        #expect(table.location == range(of: "  - n80", in: view).location + 7)
        #expect(view.string.hasSuffix("- b"))
        let caret = view.selectedRange()
        #expect(caret.location > table.location)
        let screen = view.firstRect(forCharacterRange: caret, actualRange: nil)
        let rect = view.convert(try #require(view.window).convertFromScreen(screen), from: nil)
        #expect(view.visibleRect.intersects(rect))
        #expect(heard == ["Table inserted"])
    }

    /// Beside front matter or a code block, inline items go on a new body line after it; beside the caret's table
    /// row they go at the caret, escaped (the spec's "Note link from the plus beside a code block").
    @Test func inlineItemsBesideClosedBlocks() throws {
        for (text, caret, block) in [
            ("---\ntitle: x\n---\n\nPlans", 6, "---\ntitle: x\n---"), ("```\ncode\n```\n\nPlans", 5, "```\ncode\n```"),
        ] {
            for component in [NoteComponent.noteLink, .todaysDate] {
                let (window, editor) = try editor(text)
                defer { window.close() }
                let view = editor.sourceView
                view.presentChooser = { _, _, done in done(.text("[[Roadmap]]")) }
                view.setSelectedRange(NSRange(location: caret, length: 0))
                #expect(view.blockPlus.block.location == 0)
                try choose(component, from: view)
                #expect(view.string.hasPrefix(block + "\n\n"), "\(component) \(text)")
                #expect(view.string.hasSuffix("\n\nPlans"), "\(component) \(text)")
                let added = (view.string as NSString).substring(
                    with: NSRange(location: (block as NSString).length + 2, length: 2))
                #expect(component == .noteLink ? added == "[[" : added.allSatisfy(\.isNumber), "\(component)")
            }
        }
        let row = "| Plan | the plan |"
        let (window, editor) = try editor("| a | b |\n| --- | --- |\n" + row)
        defer { window.close() }
        let view = editor.sourceView
        view.presentChooser = { _, _, done in done(.text("[[Roadmap|text]]")) }
        let caret = (view.string as NSString).length - 2
        view.setSelectedRange(NSRange(location: caret, length: 0))
        try choose(.noteLink, from: view)
        #expect(view.string.hasSuffix("| Plan | the plan[[Roadmap\\|text]] |"))
    }

    @Test func hiddenOutOfTheAccessibilityTree() throws {
        let (window, editor) = try editor("Plans")
        defer { window.close() }
        let view = editor.sourceView
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 1)))
        #expect(!view.blockPlus.isHidden)
        #expect(view.accessibilityChildren()?.contains { ($0 as AnyObject) === view.blockPlus } == true)
        #expect(view.blockPlus.accessibilityLabel() == "Insert block")
        #expect(view.blockPlus.isAccessibilityElement())
        view.insertText("x", replacementRange: view.selectedRange())
        #expect(view.blockPlus.isHidden)
        #expect(view.accessibilityChildren()?.contains { ($0 as AnyObject) === view.blockPlus } != true)
        #expect(!view.blockPlus.isAccessibilityElement())
    }

    @Test func hidesOnTypingAndReturnsOnAMove() throws {
        let (window, editor) = try editor("Plans")
        defer { window.close() }
        let view = editor.sourceView
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 1)))
        #expect(!view.blockPlus.isHidden)
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false,
                keyCode: 124))
        // Any keystroke, a caret move included.
        view.keyDown(with: key)
        #expect(view.string == "Plans")
        #expect(view.blockPlus.isHidden)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.blockPlus.isHidden)
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 1)))
        #expect(!view.blockPlus.isHidden)
        // Read-only and busy hide it.
        view.isBusy = true
        #expect(view.blockPlus.isHidden)
        view.isBusy = false
        #expect(!view.blockPlus.isHidden)
        view.isEditable = false
        #expect(view.blockPlus.isHidden)
        #expect(editor.readingView.blockPlus.superview == nil || editor.readingView.blockPlus.isHidden)
    }

    /// The frame spans 38 to 18 pt left of the text and clears the margin rule's column.
    @Test func geometry() throws {
        let (window, editor) = try editor(
            "Mine\n\nPasted words", runs: [EditorTaintRun(start: 6, end: 18, label: .thirdParty)])
        defer { window.close() }
        let view = editor.sourceView
        let text = view.textContainerOrigin.x
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 8)))
        let frame = view.blockPlus.frame
        #expect(frame.minX == text - 38)
        #expect(frame.maxX == text - 18)
        #expect(frame.width == 20 && frame.height == 20)
        let rule = NSRange(
            location: Int(text - NoteLayoutFragment.ruleOffset - NoteLayoutFragment.ruleWidth),
            length: Int(NoteLayoutFragment.ruleWidth + NoteLayoutFragment.ruleOffset))
        #expect(frame.maxX < CGFloat(rule.location))
        #expect(frame.minX >= 0)
        // The text column starts after the gutter in every view, where the title starts.
        #expect(text == NoteEditorScrollView.textLeading)
        #expect(NoteEditorScrollView.textLeading == HaloTokens.Layout.contentInset + 24)
        editor.showReading(ReadingRenderer.plan(ReadingSource(text: view.string)))
        #expect(editor.readingView.textContainerOrigin.x == text)
        let (asOfWindow, asOf) = try self.editor("Mine")
        defer { asOfWindow.close() }
        #expect(asOf.sourceView.textContainerOrigin.x == text)
    }

    @Test func addsNoCharacter() throws {
        let text = "Plans\n\n- a\n- b"
        let (window, editor) = try editor(text)
        defer { window.close() }
        let view = editor.sourceView
        try move(view, to: NSPoint(x: 300, y: try lineMidY(view, 9)))
        try move(view, to: NSPoint(x: 2, y: try lineMidY(view, 1)))
        try leave(view)
        #expect(view.string == text)
        #expect(view.textStorage?.length == (text as NSString).length)
        #expect(view.undoManager?.canUndo == false)
    }
}
