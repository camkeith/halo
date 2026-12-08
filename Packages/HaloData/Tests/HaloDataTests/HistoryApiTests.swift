import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-notes-editor D14 and the notes-history spec at the store level: the version list, version text, the line
/// diff, restore with one Undo, and named versions that thinning keeps and purge removes.
@Suite struct HistoryApiTests {
    /// notes-history "Two saves".
    @Test func twoSavesListTwoVersionsAfterCreation() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: try storeInstant("2026-12-01T10:00:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "alpha", author: .owner, at: try storeInstant("2026-12-01T10:00:05Z"))
            try await store.commitNote(
                id: note, title: "N", body: "alpha\nbeta", author: .owner,
                at: try storeInstant("2026-12-01T10:00:10Z"))

            let versions = try await store.noteVersions(id: note)
            #expect(versions.count == 3)
            #expect(
                versions.map(\.createdAt) == [
                    try storeInstant("2026-12-01T10:00:10Z"), try storeInstant("2026-12-01T10:00:05Z"),
                    try storeInstant("2026-12-01T10:00:00Z"),
                ])
            #expect(versions.allSatisfy { $0.author == .owner && $0.name == nil })
            #expect(versions[0].message == "Edited a note \"N\"")
            #expect(versions[2].message == "Created a note \"N\"")
            let newest = try #require(try await store.noteVersionText(versionID: versions[0].versionID))
            let previous = try #require(try await store.noteVersionText(versionID: versions[1].versionID))
            #expect(LineDiff.lines(before: previous, after: newest) == [.unchanged("alpha"), .added("beta")])
        }
    }

    @Test func aNonEmptyCreateListsOneVersion() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", body: "hello", at: Date())
            let versions = try await store.noteVersions(id: note)
            #expect(versions.count == 1)
            #expect(try await store.noteVersionText(versionID: versions[0].versionID) == "hello")
            #expect(try await store.noteVersionText(versionID: "no-such-version") == nil)
        }
    }

    /// notes-history "Restore and undo", with the restored version's own taint runs: typed text pasted over comes
    /// back first-party.
    @Test func restoreWritesTheTextAndRunsAndOneUndoRevertsIt() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: try storeInstant("2026-12-01T10:00:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "alpha", author: .owner, at: try storeInstant("2026-12-01T10:00:05Z"))
            let pasted = [TaintRun(start: 0, end: 10, label: .thirdParty)]
            try await store.commitNote(
                id: note, title: "N", body: "alpha\nbeta", author: .owner, runs: pasted,
                at: try storeInstant("2026-12-01T10:00:10Z"))
            let alpha = try #require(try await store.noteVersions(id: note).first { $0.createdAt == alphaTime() })

            let set = try await store.restoreNoteVersion(
                id: note, versionID: alpha.versionID, at: try storeInstant("2026-12-01T10:01:00Z"))
            #expect(try await store.noteBody(id: note) == "alpha")
            #expect(try await store.noteTaintRuns(id: note) == [])
            #expect(try await store.changeMessage(id: set) == "Restored an earlier version of \"N\"")
            #expect(try await store.noteVersions(id: note).first?.changeSetID == set)

            _ = try await store.undoChangeSet(id: set, at: try storeInstant("2026-12-01T10:02:00Z"))
            #expect(try await store.noteBody(id: note) == "alpha\nbeta")
            #expect(try await store.noteTaintRuns(id: note) == pasted)
        }
    }

    @Test func normalizationOnlyEditKeepsExactBytesThroughHistory() async throws {
        try await withIndexedStore { store, _ in
            let composed = "Intro\ncaf\u{00E9}\nEnd"
            let decomposed = "Intro\ncafe\u{0301}\nEnd"
            let start = try storeInstant("2026-12-01T10:00:00Z")
            let note = try await store.createNote(title: "N", body: composed, at: start)
            let original = try #require(try await store.noteVersions(id: note).first)

            try await store.commitNote(
                id: note, title: "N", body: decomposed, author: .owner, runs: [], at: start.addingTimeInterval(1))
            let versions = try await store.noteVersions(id: note)
            #expect(versions.count == 2)
            let saved = try #require(versions.first)
            let savedText = try #require(try await store.noteVersionText(versionID: saved.versionID))
            #expect(Array(savedText.utf8) == Array(decomposed.utf8))
            #expect(try await store.noteBody(id: note).map { Array($0.utf8) } == Array(decomposed.utf8))

            let restore = try await store.restoreNoteVersion(
                id: note, versionID: original.versionID, at: start.addingTimeInterval(2))
            #expect(try await store.noteBody(id: note).map { Array($0.utf8) } == Array(composed.utf8))

            let undo = try await store.undoChangeSet(id: restore, at: start.addingTimeInterval(3))
            #expect(try await store.noteBody(id: note).map { Array($0.utf8) } == Array(decomposed.utf8))
            #expect(try await store.noteTaintRuns(id: note) == [])

            let inverse = try #require(undo.recordedChangeSetID)
            _ = try await store.undoChangeSet(id: inverse, at: start.addingTimeInterval(4))
            #expect(try await store.noteBody(id: note).map { Array($0.utf8) } == Array(composed.utf8))
        }
    }

    @Test func lineDiffDistinguishesNormalizationOnlyChanges() {
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        let lines = LineDiff.lines(before: composed, after: decomposed)
        guard lines.count == 2, case .removed(let old) = lines[0], case .added(let new) = lines[1] else {
            Issue.record("Expected a removed line and an added line")
            return
        }
        #expect(Array(old.utf8) == Array(composed.utf8))
        #expect(Array(new.utf8) == Array(decomposed.utf8))
    }

    @Test func aVersionOfAnotherNoteIsRefused() async throws {
        try await withIndexedStore { store, _ in
            let first = try await store.createNote(title: "A", body: "a", at: Date())
            let second = try await store.createNote(title: "B", body: "b", at: Date())
            let version = try #require(try await store.noteVersions(id: second).first)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.restoreNoteVersion(id: first, versionID: version.versionID, at: Date())
            }
        }
    }

    /// notes-history "Thinning keeps the name".
    @Test func thinningKeepsTheNamedVersion() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: try storeInstant("2026-09-01T10:00:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "alpha", author: .owner, at: try storeInstant("2026-09-01T10:10:00Z"))
            let named = try await store.nameNoteVersion(
                id: note, name: "  Before review ", at: try storeInstant("2026-09-01T10:11:00Z"))
            #expect(try await store.changeMessage(id: named) == "Named a version of \"N\"")
            try await store.commitNote(
                id: note, title: "N", body: "alpha\nbeta", author: .owner,
                at: try storeInstant("2026-09-01T10:20:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "alpha\nbeta\ngamma", author: .owner,
                at: try storeInstant("2026-09-01T10:30:00Z"))
            #expect(try await store.noteVersions(id: note).count == 4)

            _ = try await store.thinHistory(at: try storeInstant("2026-11-30T10:00:00Z"))
            let versions = try await store.noteVersions(id: note)
            // The day keeps its latest version (the current one) and the named one; the rest are thinned.
            #expect(versions.count == 2)
            let kept = try #require(versions.first { $0.name != nil })
            #expect(kept.name == "Before review")
            #expect(try await store.noteVersionText(versionID: kept.versionID) == "alpha")
        }
    }

    @Test func undoOfANameRemovesItAndRedoBringsItBack() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", body: "alpha", at: Date())
            try await store.nameNoteVersion(id: note, name: "Draft", at: Date())
            let renamed = try await store.nameNoteVersion(id: note, name: "Final", at: Date())
            #expect(try await store.noteVersions(id: note).first?.name == "Final")

            let undo = try await store.undoChangeSet(id: renamed, at: Date())
            #expect(try await store.noteVersions(id: note).first?.name == "Draft")
            #expect(try await pinnedSets(store) == 1)
            let redo = try await store.undoChangeSet(id: try #require(undo.recordedChangeSetID), at: Date())
            #expect(redo.state == .undone)
            #expect(try await store.noteVersions(id: note).first?.name == "Final")
            #expect(try await pinnedSets(store) == 1)

            try await store.nameNoteVersion(id: note, name: nil, at: Date())
            #expect(try await store.noteVersions(id: note).first?.name == nil)
            #expect(try await pinnedSets(store) == 0)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.nameNoteVersion(id: note, name: " ", at: Date())
            }
        }
    }

    /// notes-history "Purge removes the name".
    @Test func purgeRemovesTheName() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", body: "alpha", at: Date())
            try await store.nameNoteVersion(id: note, name: "Before review", at: Date())
            #expect(try await nameRows(store) == 1)
            try await store.deleteNoteNow(id: note)
            #expect(try await nameRows(store) == 0)
        }
    }

    @Test func removeFromHistoryRemovesTheNamesOfRemovedVersions() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", body: "alpha", at: Date())
            try await store.nameNoteVersion(id: note, name: "Before review", at: Date())
            try await store.commitNote(id: note, title: "N", body: "alpha beta", author: .owner, at: Date())
            try await store.removeNoteHistory(id: note)
            #expect(try await nameRows(store) == 0)
            #expect(try await store.noteVersions(id: note).map(\.name) == [nil])
        }
    }

    /// notes-history "Before creation", at the store level.
    @Test func beforeCreationThereIsNoText() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(
                title: "N", body: "alpha", at: try storeInstant("2026-12-05T09:00:00Z"))
            #expect(try await store.noteText(id: note, asOf: try storeInstant("2026-12-01T09:00:00Z")) == nil)
            #expect(try await store.noteText(id: note, asOf: try storeInstant("2026-12-05T09:00:00Z")) == "alpha")
        }
    }

    @Test func lineDiffShowsAddedRemovedAndChangedLines() {
        #expect(LineDiff.lines(before: "a\nb", after: "a\nb\nc") == [.unchanged("a"), .unchanged("b"), .added("c")])
        #expect(LineDiff.lines(before: "a\nb\nc", after: "a\nc") == [.unchanged("a"), .removed("b"), .unchanged("c")])
        #expect(
            LineDiff.lines(before: "one\ntwo\nthree", after: "one\n2\nthree") == [
                .unchanged("one"), .removed("two"), .added("2"), .unchanged("three"),
            ])
        #expect(LineDiff.lines(before: "", after: "") == [.unchanged("")])
    }

    private func alphaTime() -> Date { StoreTime.date(from: "2026-12-01T10:00:05Z") ?? .distantPast }

    private func nameRows(_ store: LocalStore) async throws -> Int {
        try await rowCount(
            store, "SELECT COUNT(*) FROM change_field WHERE before_value = ? OR after_value = ?",
            ["Before review", "Before review"])
    }

    private func pinnedSets(_ store: LocalStore) async throws -> Int {
        try await rowCount(store, "SELECT COUNT(*) FROM change_set WHERE pin_until IS NOT NULL")
    }
}
