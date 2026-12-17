import Foundation
import Testing

@testable import HaloData

@Suite struct GraphOwnerDirectoryTests {
    @Test func pagesAreScopedAndStableForDuplicateNames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date()
        let a = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let b = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Pat", at: start)
        _ = try await store.createGraphIdentity(kind: .person, displayName: "alex", at: start)
        let first = try await store.ownerGraphDirectory(kind: .person, matching: "AT", limit: 1)
        let cursor = try #require(first.next)
        let last = try await store.ownerGraphDirectory(kind: .person, matching: "AT", after: cursor)
        #expect((first.entries + last.entries).map(\.id) == [a.identity.id, b.identity.id].sorted())
        #expect(last.next == nil)
        #expect(try await store.ownerGraphDirectory(kind: .company).entries == [company.identity])
        #expect(try await store.ownerGraphDirectory(kind: .person).entries.first?.displayName == "alex")
        await #expect(throws: StoreError.conflict) {
            try await store.ownerGraphDirectory(kind: .company, matching: "AT", after: cursor)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.ownerGraphDirectory(kind: .person, matching: "at", after: cursor)
        }
        _ = try await store.undoChangeSet(id: a.changeSetID, at: start.addingTimeInterval(1))
        await #expect(throws: StoreError.conflict) {
            try await store.ownerGraphDirectory(kind: .person, matching: "AT", after: cursor)
        }
        #expect(try await store.ownerGraphDirectory(kind: .person, matching: "pat").entries == [b.identity])
        await store.close()
    }

    @Test(.timeLimit(.minutes(1))) func observerFollowsCommittedChangesAndPagesAreCapped() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let changes = try await store.observeOwnerGraphDirectoryChanges()
        var iterator = changes.makeAsyncIterator()
        #expect(try await iterator.next() == 0)
        for _ in 0..<21 {
            _ = try await store.createGraphIdentity(kind: .person, displayName: "River", at: Date())
        }
        let seq = try await iterator.next()
        #expect((seq ?? 0) > 0)
        let first = try await store.ownerGraphDirectory(kind: .person, limit: .max)
        #expect(first.entries.count == 20)
        let next = try #require(first.next)
        let last = try await store.ownerGraphDirectory(kind: .person, after: next)
        #expect(last.entries.count == 1)
        #expect(Set((first.entries + last.entries).map(\.id)).count == 21)
        await store.close()
    }
}
