import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The Dictionary pane's model over a temporary library (add-personalization task 8.3): each edit is one change set
/// that one Undo reverses, named for Edit › Undo; suggestions are added or dismissed; a duplicate selects the entry
/// it matches and writes nothing; import is confirmed before it writes.
@Suite(.serialized) @MainActor struct DictionaryPaneTests {
    /// Small words are common; names are not.
    private static let spelling = SpellCheckerCommonWords(
        lookup: SpellLookup(languages: { ["en"] }, isCorrect: { word, _ in ["sequel", "the"].contains(word) }))

    @MainActor private struct Rig {
        let library: TemporaryStore
        let store: PersonalizationStore
        let model: DictionaryPaneModel
        let undo: UndoManager

        func entries() async throws -> [DictionaryEntryRecord] { try await library.store.dictionaryEntries() }

        /// Edit › Undo, then waits for the journal's Undo and the reload.
        func undoLast() async {
            undo.undo()
            await model.undoWork?.value
        }
    }

    private func rig(
        boosting: DictionarySettingsViewState.Boosting = .ready,
        post: @escaping @MainActor (SettingsPaneOutcome) -> Void = { _ in },
        teachWords: @escaping @MainActor (String?) -> Void = { _ in }
    ) async throws -> Rig {
        let library = try await TemporaryStore()
        let store = PersonalizationStore(
            backend: library.store,
            hooks: PersonalizationStore.Hooks(publish: { _ in }, prepareBoosting: { _ in }, log: { _ in }))
        let model = DictionaryPaneModel(
            environment: DictionaryPaneModel.Environment(
                store: { store }, commonWords: Self.spelling, language: { .en }, boosting: { boosting },
                downloadBoosting: {}, chooseFile: { nil }, postOutcome: post, teachWords: teachWords))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        await model.reload()
        return Rig(library: library, store: store, model: model, undo: undo)
    }

    @Test func teachOpensTheSessionAndSayItNamesTheRowsWord() async throws {
        var opened: [String?] = []
        let rig = try await rig(teachWords: { opened.append($0) })
        defer { rig.library.remove() }
        #expect(await rig.model.add("Szaphir", aliases: []))
        rig.model.actions.teachWords()
        let row = try #require(rig.model.state.rows.first)
        rig.model.actions.sayIt(row.id)
        rig.model.actions.sayIt("no such row")
        #expect(opened == [nil, "Szaphir"])
    }

    @Test func refusedAndEmptyImportsReleasePendingRowsAndWriteNothing() async throws {
        var notices: [HaloNotice] = []
        let rig = try await rig(post: { notices.append($0.notice) })
        defer { rig.library.remove() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let privateFile = folder.appending(path: "private-fixture-name")
        let valid = Data("Private fixture".utf8)
        for rejected in [Data(repeating: 65, count: VocabularyImport.maximumBytes + 1), Data([0])] {
            rig.model.importData(valid)
            let preview = try #require(rig.model.state.pendingImport)
            #expect(preview.adding == 1)
            try rejected.write(to: privateFile)
            rig.model.importFile(at: privateFile)
            #expect(rig.model.state.pendingImport == nil)
            #expect(rig.model.confirmImport(preview.confirmationID) == nil)
        }
        rig.model.importData(valid)
        let cancelled = try #require(rig.model.state.pendingImport?.confirmationID)
        rig.model.cancelImport(cancelled)
        #expect(rig.model.confirmImport(cancelled) == nil)
        #expect(try await rig.entries().isEmpty)
        #expect(!rig.undo.canUndo)
        #expect(
            notices.map(\.detail) == [
                "Halo imports files up to 3 MB.", "Halo can import plain text, CSV or TSV files.",
            ])
        rig.model.importData(valid)
        let confirmed = try #require(rig.model.state.pendingImport?.confirmationID)
        await rig.model.confirmImport(confirmed)?.value
        rig.undo.removeAllActions()
        let tooLong = String(repeating: "q", count: 61)
        rig.model.importData(Data(("Private fixture\n" + tooLong + "\n!!!").utf8))
        #expect(rig.model.state.pendingImport == nil)
        #expect(rig.model.confirmImport(confirmed) == nil)
        #expect(try await rig.entries().count == 1)
        #expect(!rig.undo.canUndo)
        #expect(notices.count == 3)
        let empty = try #require(notices.last)
        #expect(empty.title == "Nothing new to import.")
        #expect(empty.detail == "1 is already in your dictionary; 1 is longer than 60 characters; 1 is empty.")
        #expect(!notices.contains { $0.announce.text.contains("Private") || $0.action != nil })
    }

    @Test func staleImportButtonsCannotConsumeAReplacementPreview() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.model.importData(Data("First".utf8))
        let old = try #require(rig.model.state.pendingImport?.confirmationID)
        rig.model.importData(Data("Second".utf8))
        let new = try #require(rig.model.state.pendingImport?.confirmationID)
        rig.model.actions.confirmImport(old)
        rig.model.actions.cancelImport(old)
        #expect(rig.model.state.pendingImport?.confirmationID == new)
        #expect(!rig.undo.canUndo)
        rig.model.actions.cancelImport(new)
        #expect(rig.model.state.pendingImport == nil)
        #expect(try await rig.entries().isEmpty)
    }

    @Test func unsavedDraftKeepsFeedbackAndClosedOperationsPostOnce() async throws {
        var notices: [HaloNotice] = []
        let rig = try await rig(post: { notices.append($0.notice) })
        defer { rig.library.remove() }
        #expect(!(await rig.model.add("!!!", aliases: [])))
        #expect(rig.model.state.failure == DictionaryPaneModel.tooLongFailure)
        rig.model.actions.dismissFailure()
        #expect(!(await rig.model.add("!!!", aliases: [], editorIsOpen: { false })))
        rig.model.undo("private-nonexistent-change")
        await rig.model.undoWork?.value
        #expect(notices.map(\.title) == [DictionaryPaneModel.writeFailure, DictionaryPaneModel.undoFailure])
        #expect(rig.model.state.failure == nil)
        #expect(!rig.undo.canUndo)
    }

    @Test func addIsOneUndoableChangeSet() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(rig.model.state.isEmpty)

        #expect(await rig.model.add("Szaphir", aliases: ["Safeer"]))
        #expect(rig.undo.undoActionName == "Add Word")
        #expect(rig.model.state.rows.map(\.word) == ["Szaphir"])
        #expect(rig.model.state.rows.first?.aliases == ["Safeer"])
        #expect(rig.model.state.rows.first?.searchKeys == ["szaphir", "safeer"])

        await rig.undoLast()
        #expect(try await rig.entries().isEmpty)
        #expect(try await rig.library.store.aliases().isEmpty)
        #expect(rig.model.state.isEmpty)
    }

    @Test func editStarAndRemoveEachUndo() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("Szaphir", aliases: ["Safeer"]))
        let id = try #require(rig.model.state.rows.first?.id)

        #expect(await rig.model.edit(id, word: "Szaphír", aliases: ["Safeer", "Saphyre"]))
        #expect(rig.undo.undoActionName == "Edit Word")
        #expect(rig.model.state.rows.first?.word == "Szaphír")
        #expect(Set(rig.model.state.rows.first?.aliases ?? []) == ["Safeer", "Saphyre"])
        await rig.undoLast()
        #expect(rig.model.state.rows.first?.word == "Szaphir")
        #expect(rig.model.state.rows.first?.aliases == ["Safeer"])

        await rig.model.setStarred(id, true)
        #expect(rig.undo.undoActionName == "Star Word")
        #expect(rig.model.state.rows.first?.starred == true)
        await rig.undoLast()
        #expect(rig.model.state.rows.first?.starred == false)

        await rig.model.remove([id])
        #expect(rig.undo.undoActionName == "Remove Word")
        #expect(try await rig.entries().isEmpty)
        await rig.undoLast()
        #expect(try await rig.entries().map(\.term) == ["Szaphir"])
        #expect(try await rig.library.store.aliases().map(\.text) == ["Safeer"])
    }

    @Test func importIsConfirmedThenOneUndoableChangeSet() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("pgvector", aliases: []))

        let url = rig.library.support.appending(path: "dictionary.csv")
        try Data("word\nSzaphir\npgvector\nc thirty,calendly.com/call/30-mins\n".utf8).write(to: url)
        rig.model.importFile(at: url)
        let summary = try #require(rig.model.state.pendingImport)
        #expect(summary.title == "Import 2 words and 1 sounds-like spelling.")
        #expect(summary.message == "1 is already in your dictionary.")
        // Nothing is written before the confirmation.
        #expect(try await rig.entries().count == 1)

        await rig.model.confirmImport(summary.confirmationID)?.value
        #expect(rig.model.state.pendingImport == nil)
        #expect(rig.undo.undoActionName == "Import Words")
        let imported = try await rig.entries().filter { $0.source == .imported }.map(\.term)
        #expect(Set(imported) == ["Szaphir", "calendly.com/call/30-mins"])
        #expect(try await rig.library.store.aliases().map(\.text) == ["c thirty"])

        await rig.undoLast()
        #expect(try await rig.entries().map(\.term) == ["pgvector"])
    }

    /// Halo learned the word and its spelling from a dictation; the owner then asks for them by hand, and the
    /// dictation is deleted (add-small-requests D2).
    @Test(arguments: ["add", "add the word only", "edit", "import", "import with a new word", "cancelled import"])
    func aWordAskedForByHandOutlivesTheDictationThatTaughtIt(_ path: String) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let dictation = try await rig.library.store.insertDictation(
            rawText: "ask Safeer", cleanedText: nil, bundleID: nil, createdAt: Date())
        _ = try await rig.store.learnCorrection([LearnedPair(wrong: "Safeer", right: "Szaphir")], from: dictation)
        await rig.model.reload()
        switch path {
        case "add":
            #expect(await !rig.model.add("szaphir", aliases: ["Safeer"]))
            #expect(rig.model.state.duplicate?.word == "Szaphir")
        case "add the word only":
            #expect(await !rig.model.add("Szaphir", aliases: []))
        case "edit":
            #expect(await rig.model.add("Szapphir", aliases: []))
            let typo = try #require(rig.model.state.rows.first { $0.word == "Szapphir" })
            #expect(await !rig.model.edit(typo.id, word: "Szaphir", aliases: ["Safeer"]))
        case "import":
            rig.model.importData(Data("Szaphir\nSafeer,Szaphir".utf8), format: .csv)
            #expect(rig.model.state.pendingImport == nil)
            await rig.model.importWork?.value
        default:
            rig.model.importData(Data("Safeer,Szaphir\npgvector".utf8), format: .csv)
            let pending = try #require(rig.model.state.pendingImport)
            #expect(pending.adding == 1)
            if path == "cancelled import" {
                rig.model.cancelImport(pending.confirmationID)
            } else {
                await rig.model.confirmImport(pending.confirmationID)?.value
            }
        }
        try await rig.library.store.deleteDictation(id: dictation)
        let words = try await rig.entries().map(\.term)
        #expect(words.contains("Szaphir") == (path != "cancelled import"))
        let spellings = try await rig.library.store.aliases().map(\.text)
        #expect(spellings == (["add the word only", "cancelled import"].contains(path) ? [] : ["Safeer"]))
    }

    /// Undo of a removal is the owner asking for the word back, so it no longer follows its dictation
    /// (add-small-requests D2).
    @Test(arguments: ["remove", "clear learned", "take off the spelling"])
    func aWordBroughtBackByUndoStays(_ removal: String) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let dictation = try await rig.library.store.insertDictation(
            rawText: "ask Safeer", cleanedText: nil, bundleID: nil, createdAt: Date())
        _ = try await rig.store.learnCorrection([LearnedPair(wrong: "Safeer", right: "Szaphir")], from: dictation)
        await rig.model.reload()
        let row = try #require(rig.model.state.rows.first)
        switch removal {
        case "remove": await rig.model.remove([row.id])
        case "clear learned": await rig.model.clearLearned()
        default: #expect(await rig.model.edit(row.id, word: "Szaphir", aliases: []))
        }
        _ = try await rig.library.store.trashDictations(ids: [dictation], at: Date())
        await rig.undoLast()
        #expect(rig.model.state.rows.map(\.word) == ["Szaphir"])
        try await rig.library.store.deleteDictation(id: dictation)
        #expect(try await rig.entries().map(\.term) == ["Szaphir"])
        #expect(try await rig.library.store.aliases().map(\.text) == ["Safeer"])
    }

    /// Dismiss holds after the dictation behind the suggestion is deleted (add-small-requests D2).
    @Test(arguments: [false, true]) func aDismissedSuggestionStaysDismissed(_ erased: Bool) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        func dictation(_ words: String) async throws -> String {
            try await rig.library.store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: Date())
        }
        let pair = LearnedPair(wrong: "Safeer", right: "Szaphir")
        let first = try await dictation("ask Safeer")
        await rig.store.learnedInField([pair], from: .dictation(first))
        await rig.model.reload()
        let suggestion = try #require(rig.model.state.suggestions.first)
        await rig.model.dismissSuggestion(suggestion.id)
        #expect(rig.model.state.suggestions.isEmpty)
        if erased {
            try await rig.library.store.deleteDictation(id: first)
        } else {
            _ = try await rig.library.store.trashDictations(ids: [first], at: Date())
        }
        for words in ["tell Safeer", "call Safeer"] {
            await rig.store.learnedInField([pair], from: .dictation(try await dictation(words)))
        }
        await rig.model.reload()
        #expect(rig.model.state.suggestions.isEmpty)
        #expect(try await rig.entries().isEmpty)
    }

    @Test func reimportOfAnExistingAliasHasNoPreviewOrUndo() async throws {
        var notices: [HaloNotice] = []
        let rig = try await rig(post: { notices.append($0.notice) })
        defer { rig.library.remove() }
        #expect(await rig.model.add("Private name", aliases: ["Private spelling"]))
        rig.undo.removeAllActions()
        rig.model.importData(Data("Private spelling,Private name".utf8))
        #expect(rig.model.pendingImport == nil)
        #expect(rig.model.confirmImport(UUID()) == nil)
        #expect(!rig.undo.canUndo)
        #expect(notices.map(\.detail) == ["1 is already in your dictionary."])
        #expect(try await rig.library.store.aliases().count == 1)
    }

    /// QA personalize-2: a plain text list keeps "Acme, Inc." as one word instead of "Inc." sounding like "Acme".
    @Test func plainTextImportKeepsCommasInWords() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let url = rig.library.support.appending(path: "words.txt")
        try Data("Acme, Inc.\nKubernetes\nSmith, John\n".utf8).write(to: url)
        rig.model.importFile(at: url)
        let summary = try #require(rig.model.state.pendingImport)
        #expect(summary.title == "Import 3 words.")
        await rig.model.confirmImport(summary.confirmationID)?.value
        #expect(Set(try await rig.entries().map(\.term)) == ["Acme, Inc.", "Kubernetes", "Smith, John"])
        #expect(try await rig.library.store.aliases().isEmpty)
    }

    /// QA personalize-5: a spelling the dictionary already has is counted as a duplicate, not as a new word.
    @Test func importOfAKnownSpellingIsADuplicate() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("SQL", aliases: ["sequel"]))
        let url = rig.library.support.appending(path: "spellings.csv")
        try Data("sequel,SQL\nsee quell,SQL\n".utf8).write(to: url)
        rig.model.importFile(at: url)
        let summary = try #require(rig.model.state.pendingImport)
        #expect(summary.title == "Import 1 sounds-like spelling.")
        #expect(summary.message == "1 is already in your dictionary.")
    }

    @Test func aRefusedFileSaysWhichFormatsWork() async throws {
        var notices: [HaloNotice] = []
        let rig = try await rig(post: { notices.append($0.notice) })
        defer { rig.library.remove() }
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [["shortcut": "omw", "phrase": "On my way!"]], format: .xml, options: 0)
        let url = rig.library.support.appending(path: "Text Substitutions.plist")
        try plist.write(to: url)
        rig.model.importData(Data("First".utf8))
        let oldID = try #require(rig.model.state.pendingImport?.confirmationID)
        rig.model.importFile(at: url)
        #expect(notices.map(\.detail) == ["Halo can import plain text, CSV or TSV files."])
        #expect(rig.model.state.pendingImport == nil)
        #expect(rig.model.confirmImport(oldID) == nil)
        #expect(try await rig.entries().isEmpty)
        #expect(!rig.undo.canUndo)
    }

    @Test(arguments: [false, true])
    func staleImportActionKeepsTheReplacementPreview(confirm: Bool) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.model.importData(Data("First".utf8))
        let old = try #require(rig.model.state.pendingImport)
        rig.model.importData(Data("Second".utf8))
        let replacement = try #require(rig.model.state.pendingImport)
        #expect(old.title == replacement.title)
        #expect(old.confirmationID != replacement.confirmationID)

        if confirm {
            await rig.model.confirmImport(old.confirmationID)?.value
        } else {
            rig.model.actions.cancelImport(old.confirmationID)
        }
        #expect(rig.model.state.pendingImport?.confirmationID == replacement.confirmationID)
        #expect(try await rig.entries().isEmpty)
        #expect(!rig.undo.canUndo)

        let write = try #require(rig.model.confirmImport(replacement.confirmationID))
        rig.model.actions.cancelImport(replacement.confirmationID)
        #expect(rig.model.confirmImport(replacement.confirmationID) == nil)
        await write.value
        #expect(try await rig.entries().map(\.term) == ["Second"])
    }

    @Test func aSuggestionIsAddedOrDismissed() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        _ = try await rig.library.store.recordCandidate(wrong: "Safeer", right: "Szaphir", from: .notKept)
        _ = try await rig.library.store.recordCandidate(wrong: "Cubectl", right: "kubectl", from: .notKept)
        await rig.model.reload()
        rig.model.filter = .learned
        #expect(rig.model.state.visibleSuggestions.count == 2)

        let safeer = try #require(rig.model.state.suggestions.first { $0.wrong == "Safeer" })
        #expect(safeer.title == "Safeer → Szaphir, seen once")
        await rig.model.addSuggestion(safeer.id)
        #expect(rig.undo.undoActionName == "Learn Words")
        let entry = try #require(try await rig.entries().first)
        #expect(entry.term == "Szaphir")
        #expect(entry.source == .learned)
        #expect(try await rig.library.store.aliases().first?.learnedVia == .field)
        #expect(rig.model.state.suggestions.map(\.wrong) == ["Cubectl"])
        #expect(rig.model.state.visibleRows.map(\.word) == ["Szaphir"])
        #expect(rig.model.state.addedText(rig.model.state.visibleRows[0]).hasSuffix("from the same field"))

        let cubectl = try #require(rig.model.state.suggestions.first)
        await rig.model.dismissSuggestion(cubectl.id)
        #expect(rig.model.state.suggestions.isEmpty)
        let candidates = try await rig.library.store.learnCandidates()
        #expect(candidates.map(\.dismissed) == [true])
        // A dismissed pair is never counted again.
        #expect(try await rig.library.store.recordCandidate(wrong: "Cubectl", right: "kubectl", from: .notKept) == 0)
    }

    @Test func aDuplicateSelectsTheEntryAndWritesNothing() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("pgvector", aliases: []))
        let existing = try #require(rig.model.state.rows.first)

        #expect(await rig.model.add("PG Vector", aliases: []) == false)
        #expect(rig.model.state.duplicateMessage == "Already in your dictionary as “pgvector”.")
        #expect(rig.model.state.duplicate?.id == existing.id)
        #expect(try await rig.entries().map(\.term) == ["pgvector"])
        #expect(rig.undo.undoActionName == "Add Word")
        rig.model.actions.clearDuplicate()
        #expect(rig.model.state.duplicateMessage == nil)
    }

    @Test func aCommonManualAliasGetsItsNote() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("SQL", aliases: ["sequel"]))
        #expect(await rig.model.add("Szaphir", aliases: ["Safeer"]))
        let rows = rig.model.state.rows
        #expect(
            rows.first { $0.word == "SQL" }?.commonAliasNote == "Halo will write “SQL” every time you say “sequel”.")
        #expect(rows.first { $0.word == "Szaphir" }?.commonAliasNote == nil)
    }

    @Test func clearLearnedAndDeleteAllUndoExactly() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(await rig.model.add("pgvector", aliases: []))
        _ = try await rig.library.store.learn(
            pairs: [LearnedPair(wrong: "Safeer", right: "Szaphir")], via: .correction, from: .notKept, author: .owner,
            turnID: nil)
        _ = try await rig.library.store.recordCandidate(wrong: "Cubectl", right: "kubectl", from: .notKept)
        await rig.model.reload()

        await rig.model.clearLearned()
        #expect(rig.undo.undoActionName == "Clear Learned Words")
        #expect(try await rig.entries().map(\.term) == ["pgvector"])
        #expect(try await rig.library.store.learnCandidates().isEmpty)
        await rig.undoLast()
        #expect(Set(try await rig.entries().map(\.term)) == ["pgvector", "Szaphir"])
        #expect(try await rig.library.store.learnCandidates().count == 1)

        await rig.model.deleteAll()
        #expect(rig.undo.undoActionName == "Delete All Words")
        #expect(try await rig.entries().isEmpty)
        await rig.undoLast()
        #expect(try await rig.entries().count == 2)
    }

    @Test func boostingFollowsTheStoreAndTheService() {
        typealias M = DictionaryPaneModel
        #expect(M.boosting(readiness: nil, service: nil) == .missing)
        #expect(M.boosting(readiness: .missing, service: .notInstalled) == .missing)
        #expect(
            M.boosting(readiness: .downloading(completedBytes: 42, totalBytes: 100), service: nil)
                == .downloading(percent: 42))
        #expect(M.boosting(readiness: .queued(position: 1), service: nil) == .downloading(percent: 0))
        #expect(M.boosting(readiness: .paused(completedBytes: 42, totalBytes: 100), service: nil) == .missing)
        #expect(M.boosting(readiness: .verifying, service: nil) == .checking)
        #expect(M.boosting(readiness: .failed(.download(description: "x")), service: nil) == .downloadFailed(.network))
        #expect(
            M.boosting(readiness: .failed(.insufficientSpace(requiredBytes: 2, availableBytes: 1)), service: nil)
                == .downloadFailed(.space))
        let url = URL(filePath: "/tmp/ctc")
        #expect(M.boosting(readiness: .ready(url), service: .loading) == .starting)
        #expect(M.boosting(readiness: .ready(url), service: .ready) == .ready)
        #expect(M.boosting(readiness: .ready(url), service: .failed(description: "x")) == .serviceFailed)
    }

    @Test func aLockedLibrarySaysSo() async {
        let model = DictionaryPaneModel(
            environment: DictionaryPaneModel.Environment(
                store: { nil }, commonWords: Self.spelling, language: { .en }, boosting: { .missing },
                downloadBoosting: {}, chooseFile: { nil }))
        #expect(await model.add("Szaphir", aliases: []) == false)
        #expect(model.state.failure == DictionaryPaneModel.lockedFailure)
    }
}
