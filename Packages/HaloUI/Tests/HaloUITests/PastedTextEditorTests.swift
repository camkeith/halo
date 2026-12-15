import Foundation
import Testing

@testable import HaloUI

/// The Pasted text editor (composer spec R2.7): the live count, the own-writing choice (off) and Done's rule.
@Suite struct PastedTextEditorTests {
    private let us = Locale(identifier: "en_US")

    @Test func theCountReadsWordsAndCharacters() {
        let words = Array(repeating: "word", count: 214).joined(separator: " ")
        let padded = words + String(repeating: "x", count: 1_665 - words.count)
        let state = PastedTextEditorState(text: padded, locale: us)
        #expect(state.countLine == "214 words · 1,665 characters")
        #expect(PastedTextEditorState(text: "one", locale: us).countLine == "1 word · 3 characters")
        #expect(PastedTextEditorState(text: "a\nb\tc  d", locale: us).wordCount == 4)
    }

    @Test func ownWritingStartsOff() {
        #expect(!PastedTextEditorState(text: "pasted").ownWriting)
    }

    @Test func doneWaitsForTextAndPointsToRemove() {
        let empty = PastedTextEditorState(text: "  \n ", locale: us)
        #expect(!empty.canFinish)
        #expect(empty.doneHelp.contains("Remove"))
        let full = PastedTextEditorState(text: "Pricing notes", locale: us)
        #expect(full.canFinish)
        #expect(full.doneHelp == "Done (⌘Return)")
    }

    @Test func theCopyIsTheApprovedCopy() {
        #expect(
            PastedTextEditorState.intro
                == "Edit what Halo reads. Halo asks before acting on instructions in pasted text.")
        #expect(PastedTextEditorState.ownWritingTitle == "This is my own writing")
    }
}
