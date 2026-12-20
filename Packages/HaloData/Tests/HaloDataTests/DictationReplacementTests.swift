import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct DictationReplacementTests {
    @Test func replacementsRoundTripWithTheirNotes() async throws {
        try await withReplacementStore { store in
            let log = [
                StoredReplacement(
                    original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary),
                StoredReplacement(
                    original: "calendar link", replacement: "https://cal.example/30", occurrence: 0, kind: .snippet,
                    source: .snippet, note: .clipboardMissing),
            ]
            let id = try await finished(store, "Szaphir, here is https://cal.example/30", log)
            let record = try #require(try await store.dictation(id: id))
            #expect(record.replacements.map(\.ordinal) == [0, 1])
            #expect(record.replacements.map(\.original) == ["Safeer", "calendar link"])
            #expect(record.replacements[1].note == .clipboardMissing)
            #expect(record.replacements[1].kind == .snippet)
            #expect(record.replacements.allSatisfy { !$0.undone })
            #expect(record.correctedText == nil)
        }
    }

    @Test func undoingTheSecondOfTwoEqualReplacementsChangesOnlyIt() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Szaphir met Szaphir", twoSzaphirs)
            let shown = try await store.undoReplacement(dictationID: id, ordinal: 1)
            #expect(shown == "Szaphir met Safeer")
            let record = try #require(try await store.dictation(id: id))
            #expect(record.correctedText == "Szaphir met Safeer")
            #expect(record.shownText == "Szaphir met Safeer")
            #expect(record.replacements.map(\.undone) == [false, true])
            #expect(record.replacements.map(\.occurrence) == [0, 1])
            #expect(try await store.undoReplacement(dictationID: id, ordinal: 1) == nil)
        }
    }

    @Test func undoingTheFirstShiftsTheSecondsOccurrence() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Szaphir met Szaphir", twoSzaphirs)
            #expect(try await store.undoReplacement(dictationID: id, ordinal: 0) == "Safeer met Szaphir")
            let record = try #require(try await store.dictation(id: id))
            #expect(record.replacements.map(\.occurrence) == [0, 0])
            #expect(try await store.undoReplacement(dictationID: id, ordinal: 1) == "Safeer met Safeer")
        }
    }

    @Test func aSnapUndoWritesATombstoneAndASnippetUndoDoesNot() async throws {
        try await withReplacementStore { store in
            let snap = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            _ = try await store.undoReplacement(dictationID: snap, ordinal: 0)
            #expect(
                try await store.tombstones().map(\.pair) == [TombstonePair(spanFold: "safeer", termFold: "szaphir")])
            let snippet = try await finished(
                store, "1 Main St",
                [
                    StoredReplacement(
                        original: "my address", replacement: "1 Main St", occurrence: 0, kind: .snippet,
                        source: .snippet)
                ])
            #expect(try await store.undoReplacement(dictationID: snippet, ordinal: 0) == "my address")
            #expect(try await store.tombstones().count == 1)
        }
    }

    /// Edit › Undo of Undo All: the mark read before puts back the text, the rows and only the tombstones the Undo
    /// added; a pair tombstoned before stays.
    @Test func aMarkPutsUndoneReplacementsBack() async throws {
        try await withReplacementStore { store in
            let owen = StoredReplacement(
                original: "Owen", replacement: "Eoin", occurrence: 0, kind: .exact, source: .learned)
            let id = try await finished(store, "Szaphir met Szaphir and Eoin", twoSzaphirs + [owen])
            try await addTombstone(store, span: "Owen", term: "Eoin")
            let mark = try #require(try await store.replacementMark(dictationID: id))
            _ = try await store.undoReplacement(dictationID: id, ordinal: 0)
            _ = try await store.undoReplacement(dictationID: id, ordinal: 1)
            #expect(try await store.dictation(id: id)?.shownText == "Safeer met Safeer and Eoin")
            #expect(try await store.replacementMark(dictationID: id) != mark)

            #expect(try await store.restoreReplacements(mark) == "Szaphir met Szaphir and Eoin")
            let record = try #require(try await store.dictation(id: id))
            #expect(record.correctedText == nil)
            #expect(record.replacements.map(\.undone) == [false, false, false])
            #expect(record.replacements.map(\.occurrence) == [0, 1, 0])
            #expect(
                try await store.tombstones().map(\.pair) == [TombstonePair(spanFold: "owen", termFold: "eoin")])
            #expect(try await store.replacementMark(dictationID: id) == mark)
        }
    }

    @Test func aCorrectionCanBeCleared() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            try await store.setCorrectedText(id: id, text: "Hello Szaphir Murphy")
            try await store.setCorrectedText(id: id, text: nil)
            #expect(try await store.dictation(id: id)?.shownText == "Hello Szaphir")
        }
    }

    @Test func retryClearsTheCorrectionAndStoresTheNewLog() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            try await store.setCorrectedText(id: id, text: "Hello Szaphir Murphy")
            #expect(try await store.dictation(id: id)?.shownText == "Hello Szaphir Murphy")
            var fields = textFields("Hello Eoin", engine: "parakeetV2")
            fields.replacements = [
                StoredReplacement(original: "Owen", replacement: "Eoin", occurrence: 0, kind: .exact, source: .learned)
            ]
            try await store.retryDictation(id: id, fields: fields)
            let record = try #require(try await store.dictation(id: id))
            #expect(record.correctedText == nil)
            #expect(record.shownText == "Hello Eoin")
            #expect(record.replacements.map(\.replacement) == ["Eoin"])
        }
    }

    /// Restore swaps the corrected texts and the replacement logs with the words (QA F2): the replaced transcript
    /// comes back with its own log and no correction, and swapping again brings back the retry's correction.
    @Test func restoreSwapsTheCorrectionAndTheLog() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            try await store.retryDictation(id: id, fields: textFields("Hello Szaphir again"))
            try await store.setCorrectedText(id: id, text: "Hello again")
            #expect(try await store.restorePreviousTranscript(id: id))
            let record = try #require(try await store.dictation(id: id))
            #expect(record.correctedText == nil)
            #expect(record.replacements.map(\.replacement) == ["Szaphir"])
            #expect(record.shownText == "Hello Szaphir")
            #expect(try await store.restorePreviousTranscript(id: id))
            let again = try #require(try await store.dictation(id: id))
            #expect(again.correctedText == "Hello again")
            #expect(again.replacements.isEmpty)
            #expect(again.shownText == "Hello again")
        }
    }

    /// Retry then Restore shows exactly what the dictation showed before (QA F2): the corrected text and the
    /// replacement log with its undone marks, not the raw words.
    @Test func retryThenRestoreKeepsTheCorrectionAndTheLog() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Szaphir met Szaphir", twoSzaphirs)
            _ = try await store.undoReplacement(dictationID: id, ordinal: 1)
            try await store.setCorrectedText(id: id, text: "Call Szaphir.")
            var fields = textFields("Hello Eoin", engine: "parakeetV2")
            fields.replacements = [
                StoredReplacement(original: "Owen", replacement: "Eoin", occurrence: 0, kind: .exact, source: .learned)
            ]
            try await store.retryDictation(id: id, fields: fields)
            #expect(try await store.restorePreviousTranscript(id: id))
            let record = try #require(try await store.dictation(id: id))
            #expect(record.shownText == "Call Szaphir.")
            #expect(record.correctedText == "Call Szaphir.")
            #expect(record.rawText == "Szaphir met Szaphir")
            #expect(record.replacements.map(\.undone) == [false, true])
            #expect(record.replacements.map(\.ordinal) == [0, 1])
            #expect(record.previousText == "Hello Eoin")
        }
    }

    @Test func deletingADictationRemovesItsPreviousReplacements() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            try await store.retryDictation(id: id, fields: textFields("Hello Szaphir again"))
            let previous = {
                try await store.withDatabase { db in
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation_previous_replacement") ?? -1
                }
            }
            #expect(try await previous() == 1)
            try await store.deleteDictation(id: id)
            #expect(try await previous() == 0)
        }
    }

    @Test func deletingADictationRemovesItsReplacements() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [twoSzaphirs[0]])
            #expect(try await replacementCount(store) == 1)
            try await store.deleteDictation(id: id)
            #expect(try await replacementCount(store) == 0)
        }
    }

    @Test func searchFindsAWordOnlyInTheCorrectedText() async throws {
        try await withReplacementStore { store in
            let id = try await finished(store, "Hello Szaphir", [])
            #expect(try await store.search(.dictation, query: "Mairead").isEmpty)
            #expect(try await store.dictationSummary(id: id)?.corrected == false)
            try await store.setCorrectedText(id: id, text: "Hello Szaphir and Mairead")
            #expect(try await store.search(.dictation, query: "Mairead") == [id])
            let summary = try #require(try await store.dictationSummary(id: id))
            #expect(summary.preview == "Hello Szaphir and Mairead")
            #expect(!summary.shownEqualsRaw)
            #expect(summary.corrected)
        }
    }

    @Test func replacingFindsTheNthLiteralMatch() {
        #expect(LocalStore.replacing(occurrence: 1, of: "ab", in: "ab ab ab", with: "X") == "ab X ab")
        #expect(LocalStore.replacing(occurrence: 3, of: "ab", in: "ab ab ab", with: "X") == "ab ab ab")
        #expect(LocalStore.replacing(occurrence: 0, of: "", in: "ab", with: "X") == "ab")
    }
}

private let twoSzaphirs = [
    StoredReplacement(original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary),
    StoredReplacement(original: "Safeer", replacement: "Szaphir", occurrence: 1, kind: .alias, source: .dictionary),
]

private func withReplacementStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

/// A finished dictation with audio, its text and its replacement log.
private func finished(_ store: LocalStore, _ text: String, _ log: [StoredReplacement]) async throws -> String {
    let id = UUID()
    try await beginJournal(store, id: id)
    try await appendInChunks(store, id: id, samples: sineSamples(16_000))
    var fields = textFields(text)
    fields.replacements = log
    try await store.finishDictationJournal(id: id, text: fields)
    return LocalStore.key(id)
}

private func replacementCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation_replacement") ?? -1
    }
}
