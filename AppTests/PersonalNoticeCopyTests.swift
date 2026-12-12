import Testing

@testable import Halo

@MainActor @Suite struct PersonalNoticeCopyTests {
    @Test func learnedWordAndClipboardConfirmationNameTheirActions() {
        let alias = PersonalNotice.Kind.learned(term: "Siobhan", alias: "Shivon")
        #expect(alias.message == "Halo will write “Siobhan” for “Shivon”.")
        #expect(alias.actionTitle == "Undo")
        #expect(alias.actionHint == "Undoes this change to your dictionary")

        let word = PersonalNotice.Kind.learned(term: "pgvector", alias: nil)
        #expect(word.message == "Added “pgvector” to your dictionary.")
        #expect(word.actionTitle == "Undo")

        let confirm = PersonalNotice.Kind.teachHaloConfirm(text: "Siobhan")
        #expect(confirm.message == "Add “Siobhan” to your dictionary?")
        #expect(confirm.actionTitle == "Add")
        #expect(confirm.actionHint == "Adds it to your dictionary")
    }

    @Test(arguments: [
        (PersonalNotice.Kind.teachHaloNeedsSelection, "Select a word, then use Teach Halo."),
        (.teachHaloNeedsCopy, "Copy the word, then use Teach Halo."),
        (.teachHaloTooLong, "Teach Halo works on a word or a name, up to three words."),
        (.teachHaloKnown(term: "Siobhan"), "“Siobhan” is already in your dictionary."),
        (.teachHaloLocked, "Halo's library is locked, so it can't add words right now."),
        (.teachHaloFailed, "Couldn't add that word to your dictionary."),
    ])
    func teachHaloHintsOfferNoWriteAction(kind: PersonalNotice.Kind, message: String) {
        #expect(kind.message == message)
        #expect(kind.actionTitle == nil)
        #expect(kind.actionHint == nil)
    }
}
