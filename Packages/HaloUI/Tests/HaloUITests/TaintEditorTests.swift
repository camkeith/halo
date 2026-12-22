import AppKit
import Testing

@testable import HaloUI

/// Provenance in the editor (design D8, D19): what is first-party, what is third-party,
/// and how runs travel through paste, copy, dictation and the accessibility setter.
@Suite(.serialized) @MainActor struct TaintEditorTests {
    private func harness(_ text: String, runs: [EditorTaintRun] = []) -> (EditorHarness, FakeNotePasteboard) {
        let harness = EditorHarness(text: text, runs: runs)
        let provider = FakeNotePasteboard()
        harness.textView.pasteboardProvider = provider
        return (harness, provider)
    }

    @Test func pasteFromABrowser() {
        let (harness, provider) = harness("Before after")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let pasteboard = FakePasteboard(strings: [.string: "twelve chars"])
        #expect(view.readPaste(from: pasteboard, matchStyle: false))
        #expect(view.string == "Before twelve charsafter")
        #expect(view.taintRuns == [EditorTaintRun(start: 7, end: 19, label: .thirdParty)])
        provider.keepsFormatting = false
        #expect(view.readPaste(from: FakePasteboard(strings: [.string: "x", .html: "<b>x</b>"]), matchStyle: false))
        #expect(view.taintRuns.last?.label == .thirdParty)
    }

    @Test func htmlIsConvertedOnlyWhenKeepingFormatting() {
        let (harness, provider) = harness("")
        let view = harness.textView
        let pasteboard = FakePasteboard(strings: [.string: "Bold", .html: "<p><b>Bold</b></p>"])
        view.readPaste(from: pasteboard, matchStyle: false)
        #expect(view.string == "**Bold**")
        #expect(view.taintRuns == [EditorTaintRun(start: 0, end: 8, label: .thirdParty)])
        view.readPaste(from: pasteboard, matchStyle: true)
        #expect(view.string == "**Bold**Bold")
        provider.keepsFormatting = false
        view.readPaste(from: pasteboard, matchStyle: false)
        #expect(view.string == "**Bold**BoldBold")
        #expect(view.taintRuns == [EditorTaintRun(start: 0, end: 16, label: .thirdParty)])
        let rtfOnly = FakePasteboard(datas: [.rtf: Data("{\\rtf1 x}".utf8)])
        #expect(view.readPaste(from: rtfOnly, matchStyle: false) == false)
    }

    @Test func forgedHaloType() throws {
        let (harness, _) = harness("")
        let view = harness.textView
        let forged = try JSONEncoder().encode(NotePaste.TaintPayload(token: "some-other-launch", runs: []))
        let pasteboard = FakePasteboard(strings: [.string: "forged text"], datas: [NotePaste.taintRunsType: forged])
        view.readPaste(from: pasteboard, matchStyle: false)
        #expect(view.taintRuns == [EditorTaintRun(start: 0, end: 11, label: .thirdParty)])
    }

    @Test func dictatedTokenMatchesOnlyThisLaunch() {
        let (harness, provider) = harness("")
        let view = harness.textView
        view.readPaste(
            from: FakePasteboard(
                strings: [.string: "spoken", NotePaste.dictatedType: provider.dictatedToken(for: "spoken")]),
            matchStyle: false)
        #expect(view.string == "spoken")
        #expect(view.taintRuns.isEmpty)
        // The proof fits only the text it was made for (review round 1): reused on other text, it is foreign.
        view.readPaste(
            from: FakePasteboard(strings: [
                .string: " other", NotePaste.dictatedType: provider.dictatedToken(for: "spoken"),
            ]),
            matchStyle: false)
        #expect(view.string == "spoken other")
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
        view.readPaste(
            from: FakePasteboard(strings: [.string: " stale", NotePaste.dictatedType: "previous-launch"]),
            matchStyle: false)
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 18, label: .thirdParty)])
    }

    @Test func filesAndImagesGoToTheApp() {
        let (harness, provider) = harness("")
        let view = harness.textView
        let pasteboard = FakePasteboard(strings: [.string: "photo.png"], datas: [.png: Data([0x89, 0x50])])
        #expect(view.readPaste(from: pasteboard, matchStyle: false))
        #expect(provider.attachmentPastes == 1)
        #expect(view.string.isEmpty)
    }

    @Test func haloDictationIntoANote() throws {
        let (harness, _) = harness("Typed pasted", runs: [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        harness.endEvent()
        let changeCount = NSPasteboard.general.changeCount
        view.insert(" dictated words")
        #expect(view.string == "Typed pasted dictated words")
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
        #expect(NSPasteboard.general.changeCount == changeCount)
        let undo = try #require(view.undoManager)
        #expect(undo.undoActionName == HaloTextView.dictationActionName)
        undo.undo()
        #expect(view.string == "Typed pasted")
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
    }

    @Test func accessibilitySetterIsFirstParty() {
        let (harness, _) = harness("Typed pasted", runs: [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        view.setAccessibilitySelectedText(" from an assistant")
        #expect(view.string == "Typed pasted from an assistant")
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 12, label: .thirdParty)])
        view.isEditable = false
        view.setAccessibilitySelectedText("refused")
        #expect(view.string == "Typed pasted from an assistant")
    }

    /// An assistive app setting the whole value: the units it left keep their labels, the units it put in are
    /// third-party, and the edit is one Undo. With two changes, the units between them are inside the one smallest
    /// edit and are put in too, so they can only rise.
    @Test func accessibilityValueSetterKeepsTheLabelsItLeft() throws {
        let (harness, _) = harness("Own\nBuy milk 2", runs: [EditorTaintRun(start: 4, end: 14, label: .thirdParty)])
        let view = harness.textView
        view.setAccessibilityValue("Own\nBuy milk 2!")
        harness.endEvent()
        #expect(view.string == "Own\nBuy milk 2!")
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 15, label: .thirdParty)])
        view.setAccessibilityValue("Own!\nBuy milk 2!")
        harness.endEvent()
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 3, end: 4, label: .thirdParty),
                EditorTaintRun(start: 5, end: 16, label: .thirdParty),
            ])
        view.setAccessibilityValue("Own!\nBuy milk 3!")
        harness.endEvent()
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 3, end: 4, label: .thirdParty),
                EditorTaintRun(start: 5, end: 16, label: .thirdParty),
            ])
        view.setAccessibilityValue("Mine!\nBuy milk 3?")
        harness.endEvent()
        #expect(view.taintRuns == [EditorTaintRun(start: 0, end: 17, label: .thirdParty)])
        let undo = try #require(view.undoManager)
        // Each set is one Undo.
        undo.undo()
        #expect(view.string == "Own!\nBuy milk 3!")
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 3, end: 4, label: .thirdParty),
                EditorTaintRun(start: 5, end: 16, label: .thirdParty),
            ])
        undo.undo()
        #expect(view.string == "Own!\nBuy milk 2!")
        undo.undo()
        undo.undo()
        undo.undo()
        #expect(view.string == "Own\nBuy milk 2")
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 14, label: .thirdParty)])
    }

    /// A value that only deletes, an unchanged value, a value that is not text, and a read-only view: labels stay.
    @Test func accessibilityValueSetterOnlyChangesWhatDiffers() {
        let (harness, _) = harness("Own\nBuy milk", runs: [EditorTaintRun(start: 4, end: 12, label: .thirdParty)])
        let view = harness.textView
        view.setAccessibilityValue("Own\nBuy milk")
        view.setAccessibilityValue(42)
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 12, label: .thirdParty)])
        view.setAccessibilityValue("Own\nBuy")
        #expect(view.string == "Own\nBuy")
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 7, label: .thirdParty)])
        view.isEditable = false
        view.setAccessibilityValue("refused")
        #expect(view.string == "Own\nBuy")
    }

    @Test func dictationWaitsWhileReadOnly() {
        let (harness, _) = harness("One two")
        let view = harness.textView
        view.isEditable = false
        view.insert(" three")
        #expect(view.string == "One two")
        #expect(view.pendingDictationCount == 1)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.isEditable = true
        #expect(view.string == "One three two")
        #expect(view.pendingDictationCount == 0)
        #expect(view.taintRuns.isEmpty)
    }

    @Test func partialEditSplitsARun() {
        let (harness, _) = harness("abcdefghij", runs: [EditorTaintRun(start: 0, end: 10, label: .thirdParty)])
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText("X", replacementRange: view.selectedRange())
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 0, end: 5, label: .thirdParty),
                EditorTaintRun(start: 6, end: 11, label: .thirdParty),
            ])
        view.setSelectedRange(NSRange(location: 8, length: 2))
        view.insertText("YZ", replacementRange: view.selectedRange())
        #expect(
            view.taintRuns == [
                EditorTaintRun(start: 0, end: 5, label: .thirdParty),
                EditorTaintRun(start: 6, end: 8, label: .thirdParty),
                EditorTaintRun(start: 10, end: 11, label: .thirdParty),
            ])
    }

    @Test func runsSurviveAHaloToHaloCopy() throws {
        let runs = [
            EditorTaintRun(start: 4, end: 9, label: .thirdParty), EditorTaintRun(start: 12, end: 14, label: .mixed),
        ]
        let (source, provider) = harness("Own pasted and mix end", runs: runs)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("HaloTaintEditorTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        source.textView.setSelectedRange(NSRange(location: 2, length: 14))
        #expect(source.textView.writeSelection(to: pasteboard, types: source.textView.writablePasteboardTypes))
        #expect(pasteboard.types?.contains(NotePaste.taintRunsType) == true)

        let (target, _) = harness("")
        target.textView.pasteboardProvider = provider
        target.textView.readPaste(from: pasteboard, matchStyle: false)
        #expect(target.textView.string == "n pasted and m")
        #expect(
            target.textView.taintRuns == [
                EditorTaintRun(start: 2, end: 7, label: .thirdParty), EditorTaintRun(start: 10, end: 12, label: .mixed),
            ])

        let other = FakeNotePasteboard()
        other.taintRunsKey = "next-launch"
        let (stale, _) = harness("")
        stale.textView.pasteboardProvider = other
        stale.textView.readPaste(from: pasteboard, matchStyle: false)
        #expect(stale.textView.taintRuns == [EditorTaintRun(start: 0, end: 14, label: .thirdParty)])
    }

    @Test func rotorListsTheThirdPartyRanges() throws {
        let runs = [
            EditorTaintRun(start: 0, end: 4, label: .thirdParty), EditorTaintRun(start: 10, end: 15, label: .mixed),
            EditorTaintRun(start: 20, end: 25, label: .thirdParty),
        ]
        let (harness, _) = harness("Copy mine more owned text here.", runs: runs)
        let view = harness.textView
        let rotor = try #require(
            view.accessibilityCustomRotors().first { $0.label == HaloTextView.foreignTextRotorLabel })
        var visited: [NSRange] = []
        var current: NSAccessibilityCustomRotor.ItemResult?
        while true {
            let parameters = NSAccessibilityCustomRotor.SearchParameters()
            parameters.searchDirection = .next
            parameters.currentItem = current
            guard let result = rotor.itemSearchDelegate?.rotor(rotor, resultFor: parameters) else { break }
            visited.append(result.targetRange)
            current = result
        }
        #expect(visited == runs.map { NSRange(location: $0.start, length: $0.end - $0.start) })
    }

    @Test func marginRuleFragmentAndHelpTag() throws {
        let (harness, _) = harness(
            "Mine.\n\nPasted paragraph.\n\nMine again.",
            runs: [
                EditorTaintRun(start: 7, end: 24, label: .thirdParty)
            ])
        let view = harness.textView
        let layout = try #require(view.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        let storage = try #require(view.textContentStorage)
        func fragment(at offset: Int) -> NSTextLayoutFragment? {
            storage.location(storage.documentRange.location, offsetBy: offset).flatMap {
                layout.textLayoutFragment(for: $0)
            }
        }
        #expect(fragment(at: 8) is NoteLayoutFragment)
        #expect(!(fragment(at: 1) is NoteLayoutFragment))
        let pasted = try #require(fragment(at: 8))
        let y = pasted.layoutFragmentFrame.midY + view.textContainerOrigin.y
        let help = view.view(view, stringForToolTip: 0, point: NSPoint(x: 2, y: y), userData: nil)
        #expect(help == HaloTextView.foreignTextHelp)
        let mine = try #require(fragment(at: 1))
        let none = view.view(
            view, stringForToolTip: 0,
            point: NSPoint(x: 2, y: mine.layoutFragmentFrame.midY + view.textContainerOrigin.y),
            userData: nil)
        #expect(none.isEmpty)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        #expect(view.didSwitchToTextKit1 == false)
    }
}
