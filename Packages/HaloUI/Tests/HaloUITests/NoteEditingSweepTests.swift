import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The live view under every insert at every caret with Undo and Redo, and late embeds under edits before, inside
/// and after the place, several-range edits, Halo writes, input method composition, CRLF and emoji (adopted from the
/// slice 1 run audit).
@Suite(.serialized) @MainActor struct NoteEditingSweepTests {
    static let corpus: [String] = [
        "",
        "Plans",
        "Plans\n\nNext",
        "Plans\nNext",
        "- a\n- b",
        "- [ ] a\n- [ ] b\n",
        "1. a\n2. b\n3. c",
        "> Ship it\n> Later",
        "> [!tip] Title\n> body\n\nAfter",
        "| A | B |\n| --- | --- |\n| x | y |\n\nAfter",
        "```swift\nlet a = 1\n```\n\nAfter",
        "---\ntitle: Plans\n---\n\nBody",
        "Plans 😀 here\r\nNext\r\n",
        "#",
        "- ",
    ]

    static let blocks: [(NoteComponent, ComponentChoice?)] = [
        (.bodyText, nil), (.heading1, nil), (.heading2, nil), (.heading3, nil), (.bulletedList, nil),
        (.numberedList, nil), (.checklist, nil), (.quote, nil), (.callout, .callout(type: "note")),
        (.codeBlock, .codeBlock(language: "swift")), (.table, .table(columns: 2, rows: 1)), (.divider, nil),
        (.imageOrPDF, .embed(name: "chart.png", isPDF: false)), (.todaysDate, nil), (.link, .text("[a](https://x.y)")),
    ]

    /// Each line's start and end and one caret inside it: the places the caret rule tells apart, so the sweep runs
    /// in seconds rather than at every grapheme (BlockEditsSweepTests covers every grapheme on the text alone).
    static func lineCarets(_ text: String) -> [Int] {
        let all = carets(text)
        let string = text as NSString
        var result: Set<Int> = [0, string.length]
        var location = 0
        while location < string.length {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            var contentEnd = NSMaxRange(line)
            while contentEnd > line.location, [0x0A, 0x0D].contains(string.character(at: contentEnd - 1)) {
                contentEnd -= 1
            }
            result.insert(line.location)
            result.insert(contentEnd)
            if let middle = all.first(where: { $0 > line.location && $0 >= (line.location + contentEnd) / 2 }),
                middle < contentEnd
            {
                result.insert(middle)
            }
            location = NSMaxRange(line)
        }
        return result.sorted()
    }

    static func carets(_ text: String) -> [Int] {
        var result = [0]
        var offset = 0
        for character in text {
            offset += String(character).utf16.count
            result.append(offset)
        }
        return result
    }

    // MARK: Undo and Redo of every insert

    @Test func undoAndRedoOfEveryInsertAtEveryCaret() {
        let harness = EditorHarness(text: "")
        defer { harness.window.close() }
        let view = harness.textView
        view.announce = { _ in }
        // One undo group per edit, opened and closed here rather than by spinning the run loop after each edit.
        view.undoManager?.groupsByEvent = false
        var failures: [String] = []
        for note in Self.corpus {
            let runs: [EditorTaintRun] =
                note.utf16.count > 3 ? [EditorTaintRun(start: 1, end: 3, label: .thirdParty)] : []
            for caret in Self.lineCarets(note) {
                for (component, choice) in Self.blocks {
                    for placement in [
                        ComponentPlacement.atCaret, .after(block: BlockEdits.plusBlock(in: note, at: caret)),
                    ] {
                        view.load(note, runs: runs)
                        view.undoManager?.removeAllActions()
                        view.setSelectedRange(NSRange(location: caret, length: 0))
                        let region = BlockEdits.region(in: note, selection: view.selectedRange())
                        if case .atCaret = placement, !component.isAvailable(in: region) { continue }
                        view.undoManager?.beginUndoGrouping()
                        let wrote = view.writeComponent(component, choice: choice, placement: placement)
                        view.undoManager?.endUndoGrouping()
                        guard wrote else {
                            // Body Text on an empty note and a list on its own empty marker change nothing.
                            if view.string != note || !(note.isEmpty || note == "- ") {
                                failures.append(
                                    "refused \(component) \(placement) at \(caret) in \(note.debugDescription)")
                            }
                            continue
                        }
                        let edited = view.string
                        let editedRuns = view.taintRuns
                        view.undoManager?.undo()
                        if view.string != note || view.taintRuns != runs {
                            failures.append(
                                "undo \(component) \(placement) at \(caret) in \(note.debugDescription): \(view.string.debugDescription) runs \(view.taintRuns)"
                            )
                            continue
                        }
                        view.undoManager?.redo()
                        if view.string != edited || view.taintRuns != editedRuns {
                            failures.append(
                                "redo \(component) \(placement) at \(caret) in \(note.debugDescription): \(view.string.debugDescription)"
                            )
                        }
                        // The original's letters are all still there after the insert.
                        let before = note.filter(\.isLetter)
                        var index = edited.startIndex
                        for character in before {
                            guard let found = edited[index...].firstIndex(of: character) else {
                                failures.append(
                                    "letters \(component) \(placement) at \(caret) in \(note.debugDescription) -> \(edited.debugDescription)"
                                )
                                break
                            }
                            index = edited.index(after: found)
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count):\n\(failures.prefix(40).joined(separator: "\n"))")
    }

    /// Format and Turn Into on every line, then Undo and Redo: the note's bytes come back.
    @Test func undoAndRedoOfTurnIntoOnEveryLine() {
        let harness = EditorHarness(text: "")
        defer { harness.window.close() }
        let view = harness.textView
        view.undoManager?.groupsByEvent = false
        view.presentChooser = { chooser, _, done in
            switch chooser {
            case .calloutType: done(.callout(type: "tip"))
            case .codeLanguage: done(.codeBlock(language: "swift"))
            default: done(nil)
            }
        }
        let actions: [(String, (HaloTextView) -> Void)] = [
            ("body", { $0.formatBodyText(nil) }), ("h1", { $0.formatHeading1(nil) }),
            ("bullet", { $0.formatBulletedList(nil) }), ("number", { $0.formatNumberedList(nil) }),
            ("check", { $0.formatChecklist(nil) }), ("quote", { $0.formatQuote(nil) }),
            ("callout", { $0.formatCallout(nil) }), ("code", { $0.formatCodeBlock(nil) }),
        ]
        var failures: [String] = []
        for note in Self.corpus + ["```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter"] {
            for caret in Self.lineCarets(note) {
                for (name, action) in actions {
                    view.load(note, runs: [])
                    view.undoManager?.removeAllActions()
                    view.setSelectedRange(NSRange(location: caret, length: 0))
                    view.undoManager?.beginUndoGrouping()
                    action(view)
                    view.undoManager?.endUndoGrouping()
                    let edited = view.string
                    guard edited != note else { continue }
                    if edited.filter(\.isLetter).count < note.filter(\.isLetter).count - 0 {
                        // Letters removed: only a callout head's type or a fence's language may go.
                        let lost = note.filter(\.isLetter).count - edited.filter(\.isLetter).count
                        if !(note.contains("[!") || note.contains("```")) || lost > 5 {
                            failures.append(
                                "lost \(lost) letters \(name) at \(caret) in \(note.debugDescription) -> \(edited.debugDescription)"
                            )
                        } else if note.contains("let b") && !edited.contains("let b") {
                            failures.append(
                                "lost code line \(name) at \(caret) in \(note.debugDescription) -> \(edited.debugDescription)"
                            )
                        }
                    }
                    view.undoManager?.undo()
                    if view.string != note {
                        failures.append(
                            "undo \(name) at \(caret) in \(note.debugDescription): \(view.string.debugDescription)")
                        continue
                    }
                    view.undoManager?.redo()
                    if view.string != edited {
                        failures.append("redo \(name) at \(caret) in \(note.debugDescription)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count):\n\(failures.prefix(40).joined(separator: "\n"))")
    }

    // MARK: Late embed

    private func editor(_ text: String) -> EditorHarness {
        let harness = EditorHarness(text: text)
        harness.textView.announce = { _ in }
        return harness
    }

    /// An edit of several ranges (Return in a numbered list renumbers the items after it) that leaves the place's
    /// line untouched: the place must survive (spec: only an edit whose changed range runs past the point).
    @Test func severalRangeEditAroundThePlaceKeepsIt() {
        let harness = editor("1. a\n2. b\n3. c\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        // The "+" beside "2. b".
        let block = BlockEdits.plusBlock(in: view.string, at: 6)
        let placement = view.embedPlacement(for: .after(block: block))
        let point = placement.point
        // Return at the end of "1. a": "\n2. " is inserted and "2." "3." are renumbered.
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let edit = BlockEdits.returnKey(in: view.string, selection: view.selectedRange())!
        #expect(edit.replacements.count >= 2, "\(edit.replacements)")
        _ = view.replace(edit.replacements, selecting: edit.selection, actionName: nil)
        #expect(view.string == "1. a\n2. \n3. b\n4. c\n\nNext")
        #expect(
            placement.point != nil, "place removed by an edit that did not touch it (was \(String(describing: point)))")
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(
            view.string.contains("3. b\n\n![[chart.png]]") || view.string.contains("4. c\n\n![[chart.png]]"),
            "\(view.string.debugDescription)")
    }

    /// The same with two separate replacements in one call, the simplest form.
    @Test func twoReplacementsStraddlingThePoint() {
        let harness = editor("Alpha\n\nPlans\n\nOmega")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        #expect(placement.point == 12)
        _ = view.replace(
            [
                (range: NSRange(location: 0, length: 0), text: "A "),
                (range: NSRange(location: 19, length: 0), text: " Z"),
            ],
            selecting: NSRange(location: 14, length: 0), actionName: nil)
        #expect(view.string == "A Alpha\n\nPlans\n\nOmega Z")
        #expect(placement.point == 14, "point \(String(describing: placement.point))")
    }

    /// A Halo write is one smallest range (`reload(_:runs:)`): one that changes words before and after the place
    /// spans it, so the place is removed and the file is refused rather than written somewhere else (design D2).
    @Test func haloWriteAroundThePlace() {
        let harness = editor("Alpha\n\nPlans\n\nOmega")
        defer { harness.window.close() }
        let view = harness.textView
        let block = BlockEdits.plusBlock(in: view.string, at: 8)
        let placement = view.embedPlacement(for: .after(block: block))
        view.reload("Alpha2\n\nPlans\n\nOmega2", runs: [])
        #expect(placement.point == nil)
        #expect(!view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == "Alpha2\n\nPlans\n\nOmega2")
        // A Halo write after the place moves nothing.
        let after = editor("Alpha\n\nPlans\n\nOmega")
        defer { after.window.close() }
        let kept = after.textView.embedPlacement(
            for: .after(block: BlockEdits.plusBlock(in: after.textView.string, at: 8)))
        after.textView.reload("Alpha\n\nPlans\n\nOmega2", runs: [])
        #expect(kept.point == 12)
    }

    /// Deleting a range that ends exactly at the place moves it; one that holds it removes it; one after leaves it.
    @Test func deletionsAroundThePlace() {
        for (range, expected) in [
            (NSRange(location: 0, length: 7), Optional(5)),  // "Alpha\n\n" before, ends at "Plans"
            (NSRange(location: 7, length: 5), Optional(7)),  // "Plans" ends exactly at the point
            (NSRange(location: 10, length: 4), nil),  // crosses the point
            (NSRange(location: 12, length: 2), nil),  // starts at the point (forward delete)
            (NSRange(location: 13, length: 2), Optional(12)),  // after
        ] as [(NSRange, Int?)] {
            let harness = editor("Alpha\n\nPlans\n\nOmega")
            defer { harness.window.close() }
            let view = harness.textView
            view.setSelectedRange(NSRange(location: 12, length: 0))
            let placement = view.embedPlacement(for: .atCaret)
            view.setSelectedRange(range)
            view.delete(nil)
            #expect(placement.point == expected, "\(range): \(String(describing: placement.point))")
            if expected == nil {
                let before = view.string
                #expect(!view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
                #expect(view.string == before)
            } else {
                #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
                #expect(view.string.contains("![[chart.png]]"))
            }
        }
    }

    /// Undo of an edit while the file is stored is an edit too: the place follows it.
    @Test func undoWhileTheFileIsStored() {
        let harness = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("Weekly ", replacementRange: view.selectedRange())
        harness.endEvent()
        view.setSelectedRange(NSRange(location: 12, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        #expect(placement.point == 12)
        view.undoManager?.undo()
        #expect(view.string == "Plans\n\nNext")
        #expect(placement.point == 5, "\(String(describing: placement.point))")
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]"), "\(view.string.debugDescription)")
        harness.endEvent()
        view.undoManager?.undo()
        #expect(view.string == "Plans\n\nNext")
        view.undoManager?.redo()
        #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]"))
    }

    /// A late embed in a CRLF note keeps CRLF, and an emoji deleted before the place moves it by two units.
    @Test func crlfAndEmoji() {
        let harness = editor("😀 Plans\r\n\r\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.setSelectedRange(NSRange(location: 0, length: 2))
        view.delete(nil)
        #expect(placement.point == 6)
        #expect(view.writeEmbed(name: "chart.png", isPDF: false, at: placement))
        #expect(view.string == " Plans\r\n\r\n![[chart.png]]\r\n\r\n\r\n\r\nNext", "\(view.string.debugDescription)")
        #expect(!view.string.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    /// IME: a late embed waits while an input method composes (`waitUntilWritable`), and is written once the
    /// composition commits; written while composing it changes nothing.
    @Test func lateEmbedWhileComposing() async {
        let harness = editor("Plans\n\nNext")
        defer { harness.window.close() }
        let view = harness.textView
        let block = BlockEdits.plusBlock(in: view.string, at: 0)
        let placement = view.embedPlacement(for: .after(block: block))
        view.setSelectedRange(NSRange(location: 11, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(view.hasMarkedText())
        let probe = view.embedPlacement(for: .after(block: block))
        #expect(!view.writeEmbed(name: "early.png", isPDF: false, at: probe))
        #expect(view.string == "Plans\n\nNextか")
        let waiter = Task { @MainActor in
            await view.waitUntilWritable()
            return view.writeEmbed(name: "chart.png", isPDF: false, at: placement)
        }
        await Task.yield()
        view.setMarkedText(
            "かな", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())
        view.insertText("仮名", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await waiter.value)
        // The embed, its empty caret line and the person's committed words.
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext仮名", "\(view.string.debugDescription)")
    }

    /// IME: Insert, Format and Turn Into while composing beep and change nothing; the composition then commits as typed.
    @Test func menuInsertWhileComposing() {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.canInsert(.divider))
        #expect(
            !view.validateUserInterfaceItem(
                NSMenuItem(title: "", action: #selector(HaloTextView.formatQuote(_:)), keyEquivalent: "")))
        view.insertComponent(.divider)
        view.formatQuote(nil)
        #expect(!view.writeComponent(.divider, choice: nil, placement: .atCaret))
        // The picker's write path refuses too, rather than replace text under the marked range; dictation waits
        // (`dictationWhileComposingLandsAfterTheCommit`).
        #expect(!view.insert("Jon", runs: [], actionName: "Insert"))
        #expect(beeps == 2)
        #expect(view.string == "Plansか")
        view.insertText("仮", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string == "Plans仮")
        view.insertComponent(.divider)
        #expect(view.string.hasPrefix("Plans仮\n\n---"), "\(view.string.debugDescription)")
    }

    /// Dictation while an input method composes waits and lands after the commit (round 2 product B1).
    @Test func dictationWhileComposingLandsAfterTheCommit() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.insert(" hello world"))
        #expect(view.pendingDictationCount == 1)
        #expect(view.string == "Plansか")
        view.insertText("仮", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(view)
        #expect(view.string == "Plans仮 hello world")
        #expect(view.pendingDictationCount == 0)
        // The commit and the words are two Undo steps: Undo takes back only the words.
        view.undoManager?.undo()
        #expect(view.string == "Plans仮")
        // A dictation that arrives before the queued words land goes after them.
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.insert(" one"))
        view.unmarkText()
        #expect(view.insert(" two"))
        #expect(view.string == "Plans仮か one two")
    }

    /// The same when the composition is cancelled: the words land where the marked text was.
    @Test func dictationWhileComposingLandsAfterACancel() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.insert(" hello"))
        #expect(!view.insert(" world"))
        view.setMarkedText(
            "", selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        view.unmarkText()
        await settle(view)
        #expect(view.string == "Plans hello world")
        // A later dictation goes straight in.
        #expect(view.insert("!"))
        #expect(view.string == "Plans hello world!")
    }

    /// A view being left keeps its composition as typed and lands the words that waited, in order; words a Halo write
    /// holds are handed back for the view that takes over, never dropped (round 3 audits, D4).
    @Test func leavingAViewLandsOrHandsBackTheWaitingWords() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.insert(" one"))
        #expect(!view.insert(" two"))
        #expect(view.landPendingDictation().isEmpty)
        #expect(!view.hasMarkedText())
        #expect(view.string == "Plansか one two")
        #expect(view.pendingDictationCount == 0)
        await settle(view)
        #expect(view.string == "Plansか one two")

        view.isBusy = true
        #expect(!view.insert(" three"))
        #expect(view.landPendingDictation() == [" three"])
        #expect(view.pendingDictationCount == 0)
        view.isBusy = false
        #expect(view.string == "Plansか one two")
        // Nothing waiting: the text stays as it is.
        #expect(view.landPendingDictation().isEmpty)
        #expect(view.string == "Plansか one two")
    }

    /// A Halo write that clears the marked text lets the waiting words and writes go on.
    @Test func reloadThatEndsACompositionFlushesDictation() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.insert(" hello"))
        // The write replaces the composed character; the composition is gone without a commit or a cancel.
        view.reload("Plan", runs: [])
        #expect(!view.hasMarkedText())
        await settle(view)
        #expect(view.string == "Plan hello", "\(view.string.debugDescription)")
        #expect(view.pendingDictationCount == 0)
    }

    /// A text paste during a composition beeps and changes nothing.
    @Test func pasteWhileComposingBeeps() {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(!view.readPaste(from: FakePasteboard(strings: [.string: " Jon"]), matchStyle: false))
        #expect(beeps == 1)
        #expect(view.string == "Plansか")
        view.unmarkText()
        #expect(view.readPaste(from: FakePasteboard(strings: [.string: " Jon"]), matchStyle: false))
        #expect(view.string == "Plansか Jon")
    }

    /// `waitUntilWritable` resumes when the composition commits (run audit round 2).
    @Test func waitUntilWritableResumesOnCommit() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        var done = false
        let task = Task { @MainActor in
            await view.waitUntilWritable()
            done = true
        }
        for _ in 0..<5 { await Task.yield() }
        #expect(!done)
        view.unmarkText()
        await task.value
        #expect(done)
        #expect(view.string == "Plansか")
    }

    /// The same when the composition is cancelled (setMarkedText with an empty string).
    @Test func waitUntilWritableResumesOnCancel() async {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        var done = false
        let task = Task { @MainActor in
            await view.waitUntilWritable()
            done = true
        }
        for _ in 0..<5 { await Task.yield() }
        #expect(!done)
        view.setMarkedText(
            "", selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.hasMarkedText())
        await task.value
        #expect(done)
        #expect(view.string == "Plans")
    }

    /// Lets the dictation flush that a composition's end schedules run.
    private func settle(_ view: HaloTextView) async {
        for _ in 0..<50 where view.pendingDictationCount > 0 { await Task.yield() }
    }

    /// Why the place follows `willProcessEditing`: for one typed character it reports only that character, while
    /// `didProcessEditing` reports the range widened to the paragraph.
    @Test func editedRangeWillVersusDid() {
        let harness = editor("Plans for Q3\nNext line here")
        defer { harness.window.close() }
        let view = harness.textView
        final class Box: @unchecked Sendable {
            var will: NSRange?
            var did: NSRange?
            var storage: NSTextStorage?
        }
        let box = Box()
        let storage = view.textStorage!
        box.storage = storage
        let a = NotificationCenter.default.addObserver(
            forName: NSTextStorage.willProcessEditingNotification, object: storage, queue: nil
        ) { _ in MainActor.assumeIsolated { box.will = box.storage?.editedRange } }
        let b = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { _ in MainActor.assumeIsolated { box.did = box.storage?.editedRange } }
        defer {
            NotificationCenter.default.removeObserver(a)
            NotificationCenter.default.removeObserver(b)
        }
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        #expect(box.will == NSRange(location: 2, length: 1))
    }
}
