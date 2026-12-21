import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Where a late Image or PDF… embed goes (add-notes-live-editing D2 "Image or PDF… from a menu"): the place is
/// followed through every edit from the file panel's opening, and the embed is written where any block component
/// from that place goes, as one Undo with its own run.
@Suite @MainActor struct EmbedPlacementTests {
    private static let embed = "![[chart.png]]"

    private final class Heard {
        var lines: [String] = []
    }

    private func editor(_ text: String, runs: [EditorTaintRun] = [], height: CGFloat = 600) -> (
        EditorHarness, Heard
    ) {
        let harness = EditorHarness(text: text, runs: runs, height: height)
        let heard = Heard()
        harness.textView.announce = { heard.lines.append($0) }
        return (harness, heard)
    }

    private func type(_ text: String, into view: HaloTextView) {
        for character in text {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
    }

    private func offset(of needle: String, in view: HaloTextView) -> Int {
        (view.string as NSString).range(of: needle).location
    }

    /// What a table from the same caret writes, with the embed in its place: the caret rule (design D2).
    private func blockFrom(_ caret: Int, in text: String) -> String {
        BlockEdits.insert(.embed(Self.embed), in: text, selection: NSRange(location: caret, length: 0)).change.text
    }

    private func plusPlacement(beside needle: String, in view: HaloTextView) -> EmbedPlacement {
        let block = BlockEdits.plusBlock(in: view.string, at: offset(of: needle, in: view))
        return view.embedPlacement(for: .after(block: block))
    }

    // MARK: Insert › Image or PDF…

    @Test func atTheEndOfTheLastParagraph() throws {
        let (harness, heard) = editor("Done")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Done\n\n![[chart.png]]\n\n")
        #expect(view.selectedRange() == NSRange(location: (view.string as NSString).length, length: 0))
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 20, label: .thirdParty)])
        #expect(view.undoManager?.undoActionName == "Insert Image or PDF")
        #expect(heard.lines == ["Image inserted"])
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == "Done")
        #expect(view.taintRuns.isEmpty)
    }

    /// Mid-note, with third-party text around: the embed's own run is added and the rest kept.
    @Test func atTheEndOfAParagraphMidNote() throws {
        let runs = [EditorTaintRun(start: 7, end: 11, label: .thirdParty)]
        let (harness, _) = editor("Plans\n\nNext", runs: runs)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext")
        #expect(view.selectedRange() == NSRange(location: 23, length: 0))
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 7, end: 21, label: .thirdParty),
                EditorTaintRun(start: 25, end: 29, label: .thirdParty),
            ])
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == "Plans\n\nNext")
        #expect(view.taintRuns == runs)
    }

    /// From the start of "Plans", the embed goes where Insert › Table from that caret goes.
    @Test func fromALineStartWhereATableGoes() {
        let text = "Intro\n\nPlans for Q3\n\nNext"
        let (harness, _) = editor(text)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: view.embedPlacement(for: .atCaret)))
        #expect(view.string == blockFrom(7, in: text))
        #expect(view.string.hasPrefix("Intro\n\nPlans for Q3\n\n![[chart.png]]"))
    }

    /// An empty line between two paragraphs is taken: no empty line is left above the embed.
    @Test func anEmptyLineIsTaken() {
        let text = "Plans\n\n\n\nNext"
        let (harness, _) = editor(text)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: view.embedPlacement(for: .atCaret)))
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]\n\n"))
        #expect(view.string == blockFrom(7, in: text))
    }

    /// A selection that ends at a line's start does not touch that line: the point is the end of the line before.
    @Test func aSelectionEndingAtALineStart() {
        let text = "Plans\nNext\n\nMore"
        let (harness, _) = editor(text)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 0, length: 6))
        let placement = view.embedPlacement(for: .atCaret)
        #expect(placement.point == 5)
        view.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(view.embedPlacement(for: .atCaret).point == 5)
        view.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(view.embedPlacement(for: .atCaret).point == 6)
    }

    // MARK: The block "+"

    /// Beside a block that is not the caret's: the embed after that block, the caret's block unchanged.
    @Test func plusBesideAnotherBlock() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 9, length: 0))
        let placement = plusPlacement(beside: "Plans", in: view)
        #expect(placement.point == 5)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext")
    }

    /// The "+" beside an empty line reuses it.
    @Test func plusBesideAnEmptyLine() {
        let text = "Plans\n\n\n\nNext"
        let (harness, _) = editor(text)
        defer { harness.window.close() }
        let view = harness.textView
        let block = BlockEdits.plusBlock(in: text, at: 7)
        let placement = view.embedPlacement(for: .after(block: block))
        #expect(placement.point == 7)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]\n\n"))
    }

    /// Words added at the caret while the file is stored (dictation): the embed follows them, unlike the "+",
    /// whose block keeps text added at its end.
    @Test func wordsAtTheCaretMoveThePlace() {
        let (harness, _) = editor("Done")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.insertNewline(nil)
        type("Second", into: view)
        #expect(placement.point == 11)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("Done\nSecond\n\n![[chart.png]]"))
    }

    /// An edit before the selection moves where the choice left it, so the caret still goes to the embed.
    @Test func anEditBeforeTheSelectionStillMovesTheCaret() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 7, length: 4))
        let placement = view.embedPlacement(for: .atCaret)
        _ = view.replace(
            [(range: NSRange(location: 0, length: 0), text: "Q3 ", runs: [])],
            selecting: NSRange(location: 10, length: 4), actionName: "Typing")
        let text = view.string
        let expected = BlockEdits.insert(.embed(Self.embed), in: text, selection: NSRange(location: 14, length: 0))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == expected.change.text)
        #expect(view.selectedRange() == expected.selection)
        #expect(view.selectedRange().length == 0)
    }

    /// The spec's "Typing elsewhere while the file is stored".
    @Test func typingElsewhereWhileTheFileIsStored() {
        let (harness, heard) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 11, length: 0))
        let placement = plusPlacement(beside: "Plans", in: view)
        type(" Call Jon", into: view)
        let before = view.selectedRange()
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext Call Jon")
        #expect(view.selectedRange() == NSRange(location: before.location + 18, length: 0))
        #expect(view.selectedRange().location == (view.string as NSString).length)
        #expect(heard.lines == ["Image inserted"])
    }

    /// A dictation into the note while the panel is open moves the place with the text.
    @Test func dictationWhileThePanelIsOpen() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let placement = plusPlacement(beside: "Plans", in: view)
        view.insert("Weekly ")
        #expect(placement.point == 12)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Weekly Plans\n\n![[chart.png]]\n\n\n\nNext")
    }

    /// The spec's "Halo write elsewhere while the file is stored": the embed's Undo is its own step after the
    /// write cleared the view's Undo, and it removes only the embed and its lines.
    @Test func haloWriteElsewhere() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let placement = plusPlacement(beside: "Plans", in: view)
        view.reload("Plans\n\nNext week", runs: [])
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext week")
        #expect(view.undoManager?.undoActionName == "Insert Image or PDF")
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == "Plans\n\nNext week")
        #expect(view.undoManager?.canUndo == false)
    }

    /// The spec's "Halo write over the place": nothing changes and no Undo is added.
    @Test func haloWriteOverThePlace() {
        let (harness, heard) = editor("Intro\n\nPlans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let placement = plusPlacement(beside: "Plans", in: view)
        view.reload("Intro\n\nNext", runs: [])
        #expect(placement.point == nil)
        #expect(!view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Intro\n\nNext")
        #expect(view.undoManager?.canUndo == false)
        #expect(heard.lines.isEmpty)
    }

    /// A forward Delete at the block's end joins the next block and removes the place too.
    @Test func forwardDeleteAtThePlace() {
        let (harness, _) = editor("Plans\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let placement = plusPlacement(beside: "Plans", in: view)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.deleteForward(nil)
        #expect(placement.point == nil)
    }

    /// The spec's "Halo write that keeps the place", and typing that keeps it: the embed after that paragraph.
    @Test(arguments: [
        ("halo", "Goals for Q3"), ("first word", "Goals for Q3"), ("end", "Plans for Q3 now"),
    ])
    func editsThatKeepThePlace(edit: String, paragraph: String) {
        let (harness, _) = editor("Plans for Q3\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 17, length: 0))
        let placement = plusPlacement(beside: "Plans", in: view)
        switch edit {
        case "halo":
            view.reload("Goals for Q3\n\nNext", runs: [])
        case "first word":
            view.setSelectedRange(NSRange(location: 0, length: 5))
            type("Goals", into: view)
        default:
            view.setSelectedRange(NSRange(location: 12, length: 0))
            type(" now", into: view)
        }
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix(paragraph + "\n\n![[chart.png]]\n\n"))
        #expect(view.string.hasSuffix("Next"))
    }

    /// Return alone at the block's end keeps the embed right after it.
    @Test func returnAtTheEnd() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let placement = plusPlacement(beside: "Plans", in: view)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertNewline(nil)
        #expect(placement.point == 5)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]\n\n"))
        #expect(view.string.hasSuffix("Next"))
    }

    /// Return then a word on the new line: one paragraph with a soft break. A letter-led line can start a paragraph,
    /// so the embed goes right after "Plans"; "2nd" cannot, so it goes after the paragraph (design D2).
    @Test(arguments: [("Second", true), ("2nd", false)])
    func returnThenALine(line: String, splits: Bool) {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let placement = plusPlacement(beside: "Plans", in: view)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertNewline(nil)
        type(line, into: view)
        let text = view.string
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == blockFrom(5, in: text))
        if splits {
            #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]"))
            #expect(view.string.contains("\nSecond"))
        } else {
            #expect(view.string.hasPrefix("Plans\n2nd\n\n![[chart.png]]"))
        }
    }

    // MARK: "/"

    /// The spec's "Image from a slash command": the embed replaces `/image`, and Undo restores it.
    @Test func slashImage() {
        let (harness, _) = editor("Plans\n\n/image")
        defer { harness.window.close() }
        let view = harness.textView
        let query = NSRange(location: 7, length: 6)
        view.setSelectedRange(NSRange(location: 13, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: query))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(!view.string.contains("/image"))
        #expect(
            view.string
                == BlockEdits.insert(.embed(Self.embed), in: "Plans\n\n/image", replacingQuery: query).change.text)
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == "Plans\n\n/image")
    }

    /// The embed is its own Undo even when it lands in the run loop pass of the typing before it, as a loaded Mac
    /// can resume the store's answer: Undo restores the typed `/image`, a second Undo the note before it, and Redo
    /// puts both back.
    @Test func slashImageInTheTypingsPass() throws {
        let (harness, _) = editor("Plans\n\n")
        defer { harness.window.close() }
        let view = harness.textView
        let undo = try #require(view.undoManager)
        harness.endEvent()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        type("/image", into: view)
        try #require(undo.groupingLevel == 1)
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 7, length: 6)))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        let written = view.string
        harness.endEvent()
        #expect(undo.undoActionName == "Insert Image or PDF")
        undo.undo()
        #expect(view.string == "Plans\n\n/image")
        undo.undo()
        #expect(view.string == "Plans\n\n")
        undo.redo()
        undo.redo()
        #expect(view.string == written)
    }

    /// The spec's "Image from a slash command inside a line".
    @Test func slashImageInsideALine() {
        let text = "Plans /image for Q3\nCall Jon"
        let (harness, _) = editor(text)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 6, length: 6)))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Plans  for Q3\n\n![[chart.png]]\n\n\n\nCall Jon")
        #expect(view.selectedRange() == NSRange(location: 31, length: 0))
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == text)
    }

    /// A query edited before the file is stored stays as typed; the embed goes where a table from its start goes.
    @Test func anEditedQueryStays() {
        let (harness, _) = editor("Plans\n\n/image")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 13, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 7, length: 6)))
        type("s", into: view)
        let text = view.string
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.contains("/images"))
        #expect(view.string == blockFrom(7, in: text))
    }

    /// Return inside the query: the embed goes where a table from the query's start goes, before the new line.
    @Test func aQuerySplitByReturn() {
        let (harness, _) = editor("Plans /image")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 6, length: 6)))
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.insertNewline(nil)
        let text = view.string
        #expect(placement.query == nil)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == blockFrom(6, in: text))
        #expect(view.string.hasPrefix("Plans /im\n\n![[chart.png]]"))
    }

    /// Text typed before the query moves it, and it is still replaced.
    @Test func typingBeforeTheQueryMovesIt() {
        let (harness, _) = editor("Plans /image")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 6, length: 6)))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        type("Q3 ", into: view)
        #expect(placement.query == NSRange(location: 9, length: 6))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(!view.string.contains("/image"))
        #expect(view.string.hasPrefix("Q3 Plans \n\n![[chart.png]]"))
    }

    /// A paste's place (`followedPoint(at:)`) follows typing in its own paragraph, before and after it: the storage's
    /// processed range is widened to the paragraph, and the place reads the typed character only.
    @Test func aPastedPlaceFollowsTypingInItsParagraph() {
        let (harness, _) = editor("Plans for Q3\nNext line here")
        defer { harness.window.close() }
        let view = harness.textView
        let place = view.followedPoint(at: 9)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        type("x", into: view)
        #expect(place.point == 10)
        view.setSelectedRange(NSRange(location: 12, length: 0))
        type("y", into: view)
        #expect(place.point == 10)
        // Typing exactly at the place moves it past the typed text; a deletion across it removes it.
        view.setSelectedRange(NSRange(location: 10, length: 0))
        type("z", into: view)
        #expect(place.point == 11)
        view.setSelectedRange(NSRange(location: 9, length: 4))
        view.delete(nil)
        #expect(place.point == nil)
        place.stop()
    }

    /// Each replacement of one grouped edit is followed: two on either side of the place move it by the one before.
    @Test func aGroupedEditIsFollowedRangeByRange() {
        let (harness, _) = editor("Alpha\n\nPlans\n\nOmega")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        _ = view.replace(
            [
                (range: NSRange(location: 0, length: 0), text: "A "),
                (range: NSRange(location: 19, length: 0), text: " Z"),
            ],
            selecting: NSRange(location: 14, length: 0), actionName: nil)
        #expect(placement.point == 14)
        // One replacement across the place still removes it.
        _ = view.replace(
            [(range: NSRange(location: 0, length: 1), text: ""), (range: NSRange(location: 12, length: 4), text: "x")],
            selecting: NSRange(location: 0, length: 0), actionName: nil)
        #expect(placement.point == nil)
        #expect(view.editSteps == nil)
    }

    /// `writeBlock` (Insert Template…): a multi-line block from mid-line goes after the paragraph with blank lines,
    /// its runs shifted into place and its outer line breaks dropped, at the place followed through a Halo write.
    @Test func aBlockFromMidLineGoesAfterTheParagraph() {
        let (harness, _) = editor("Plans for Q3\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        var said: [String] = []
        view.announce = { said.append($0) }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.reload("Cameron\n\nPlans for Q3\n\nNext", runs: [])
        #expect(
            view.writeBlock(
                "\n## Q3\n\n- Jon\n", runs: [EditorTaintRun(start: 0, end: 3, label: .thirdParty)], at: placement,
                actionName: "Insert Template", announcement: "Template inserted"))
        #expect(view.string == Self.templated, "\(view.string.debugDescription)")
        #expect(view.selectedRange() == NSRange(location: 37, length: 0))
        #expect(view.taintRuns == [EditorTaintRun(start: 23, end: 25, label: .thirdParty)])
        #expect(view.undoManager?.undoActionName == "Insert Template")
        #expect(said == ["Template inserted"])
    }

    /// The block, then the empty line the caret goes to (BlockEdits' caret rule for a unit).
    static let templated = "Cameron\n\nPlans for Q3\n\n## Q3\n\n- Jon\n\n\n\nNext"

    /// While an input method composes the block is not written and the place keeps following the composition.
    @Test func aBlockWaitsForTheComposition() {
        let (harness, _) = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let placement = view.embedPlacement(for: .after(block: NSRange(location: 0, length: 5)))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.writeBlock("## A", runs: [], at: placement, actionName: "Insert Template", announcement: ""))
        // The committed text is longer than the marked text, so the place moves with the commit.
        view.insertText("仮名", replacementRange: view.markedRange())
        #expect(placement.point == 7)
        #expect(view.writeBlock("## A", runs: [], at: placement, actionName: "Insert Template", announcement: ""))
        #expect(view.string.hasPrefix("仮名Plans\n\n## A"))
        // Only line breaks: nothing is written.
        let again = view.embedPlacement(for: .atCaret)
        #expect(!view.writeBlock("\n\n", runs: [], at: again, actionName: "Insert Template", announcement: ""))
    }

    /// Text typed exactly at the `/query`'s start moves it whole (mutants E4 and E5): it is still replaced, and the
    /// typed text is kept.
    @Test func typingAtTheQueryStartMovesIt() {
        let (harness, _) = editor("Plans /image")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 6, length: 6)))
        view.setSelectedRange(NSRange(location: 6, length: 0))
        type("Q3 ", into: view)
        #expect(placement.query == NSRange(location: 9, length: 6))
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(!view.string.contains("/image"))
        #expect(view.string.hasPrefix("Plans Q3 \n\n![[chart.png]]"), "\(view.string.debugDescription)")
    }

    /// A deletion that pulls `/image` under a table's last row: the embed after the table, `/image` as typed.
    @Test func aQueryPulledIntoATable() {
        let (harness, _) = editor("| a | b |\n| - | - |\n| 1 | 2 |\n\n/image")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 36, length: 0))
        let placement = view.embedPlacement(for: .replacing(query: NSRange(location: 30, length: 6)))
        view.setSelectedRange(NSRange(location: 30, length: 0))
        view.deleteBackward(nil)
        #expect(BlockEdits.region(in: view.string, selection: NSRange(location: 29, length: 0)) == .table)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("| a | b |\n| - | - |\n| 1 | 2 |\n/image\n\n![[chart.png]]"))
    }

    /// A dictation that moves an Insert menu place into a table's lines: the embed after the table.
    @Test func aPlaceMovedIntoATable() {
        let (harness, _) = editor("| a | b |\n| - | - |\n| 1 | 2 |\n\nPlans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 31, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.setSelectedRange(NSRange(location: 30, length: 0))
        view.insert("| 3 | 4 |")
        let point = placement.point ?? -1
        #expect(point == 40)
        #expect(BlockEdits.region(in: view.string, selection: NSRange(location: point, length: 0)) == .table)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(HaloMarkdown.parse(view.string).blocks.map(\.kind).first == .table)
        #expect(view.string.contains("| 3 | 4 |\nPlans\n\n![[chart.png]]"))
    }

    // MARK: The caret and the view

    /// The spec's "Image stored after the caret moved": the view and the selection stay, and VoiceOver hears it.
    @Test func storedAfterTheCaretMoved() throws {
        let lines = (1...80).map { "Line \($0)" }.joined(separator: "\n\n")
        let (harness, heard) = editor("Plans\n\n" + lines, height: 300)
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        let far = offset(of: "Line 70", in: view)
        view.setSelectedRange(NSRange(location: far, length: 0))
        view.scrollRangeToVisible(NSRange(location: far, length: 0))
        let visible = view.visibleRect
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]\n\n"))
        #expect(view.selectedRange() == NSRange(location: offset(of: "Line 70", in: view), length: 0))
        #expect(view.visibleRect == visible)
        #expect(heard.lines == ["Image inserted"])
    }

    /// A late PDF with the selection still where the choice left it: the caret moves and scrolls into view.
    @Test func aLatePDFWithTheSelectionInPlace() throws {
        let lines = (1...80).map { "Line \($0)" }.joined(separator: "\n\n")
        let (harness, heard) = editor(lines + "\n\nDone", height: 300)
        defer { harness.window.close() }
        let view = harness.textView
        let end = (view.string as NSString).length
        view.setSelectedRange(NSRange(location: end, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        #expect(view.writeEmbed(name: "plan.pdf", isPDF: true, at: placement))
        let caret = view.selectedRange()
        #expect(caret.location == (view.string as NSString).length)
        let screen = view.firstRect(forCharacterRange: caret, actualRange: nil)
        let rect = view.convert(try #require(view.window).convertFromScreen(screen), from: nil)
        #expect(view.visibleRect.intersects(rect))
        #expect(heard.lines == ["PDF inserted"])
    }

    // MARK: Choosing

    /// Image or PDF… hands the place to the host, leaving `/query` as typed with the caret after it.
    @Test func chooserHandsThePlaceToTheHost() {
        let (harness, _) = editor("Plans /ima")
        defer { harness.window.close() }
        let view = harness.textView
        var asked: [ComponentPlacement] = []
        view.onChooseAttachment = { asked.append($0) }
        let query = NSRange(location: 6, length: 4)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.insertComponent(.imageOrPDF, placement: .replacing(query: query))
        #expect(asked == [.replacing(query: query)])
        #expect(view.string == "Plans /ima")
        #expect(view.selectedRange() == NSRange(location: 10, length: 0))
        #expect(view.undoManager?.canUndo == false)
    }
}
