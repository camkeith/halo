import Foundation
import Testing

@testable import HaloData

@Suite struct VaultRetainedHistoryTests {
    @Test func pagesOnlyEligibleVersionsAndKeepsAnAtomicEditTogether() async throws {
        try await withIndexedStore { store, _ in
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let a = try await store.createNote(title: "First", body: "old first", at: start)
            let b = try await store.createNote(title: "Second", body: "old second", at: start)
            let oldA = try #require(try await store.noteVersionID(id: a))
            let oldB = try #require(try await store.noteVersionID(id: b))
            let trashed = try await store.createNote(title: "Hidden", body: "private", at: start)
            _ = try await store.trashNote(id: trashed, at: start)
            let edits = [
                NoteEdit(id: a, expectedVersionID: oldA, title: "First", body: "new first"),
                NoteEdit(id: b, expectedVersionID: oldB, title: "Second", body: "new second"),
            ]
            _ = try await store.commitNotes(
                edits, messageKey: "renamed-note", refs: .note(id: a), author: .owner,
                at: start.addingTimeInterval(5))
            let newA = try #require(try await store.noteVersionID(id: a))
            let newB = try #require(try await store.noteVersionID(id: b))
            var cursor: String?
            var result: [VaultRetainedVersion] = []
            while true {
                let page = try await store.vaultRetainedVersionPage(after: cursor, limit: 2)
                guard let end = page.last else { break }
                result += page
                cursor = end.id
            }
            #expect(result.map(\.id) == [oldA, oldB, newA, newB].sorted())
            let group = Set(result.filter { $0.id == newA || $0.id == newB }.compactMap(\.changeSequence))
            #expect(group.count == 1)
            #expect(result.first { $0.id == oldA }?.changeSequence != group.first)
        }
    }
}
