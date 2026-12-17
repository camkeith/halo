import Foundation
import Testing

@testable import HaloData

@Suite struct GraphConfirmedPersonTests {
    @Test func lookupRequiresAUniqueCurrentPerson() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try await store.createGraphIdentity(kind: .person, displayName: "Zoë Kim", at: start)
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Zoe Kim", at: start)

        #expect(try await store.confirmedPerson(id: first.identity.id) == .confirmed(first.identity))
        #expect(try await store.confirmedPerson(id: company.identity.id) == .unavailable)
        #expect(try await store.confirmedPerson(name: "  ZOE  kim ") == .confirmed(first.identity))
        #expect(try await store.confirmedPerson(name: "Zoe") == .unavailable)

        let duplicate = try await store.createGraphIdentity(kind: .person, displayName: "Zoe Kim", at: start)
        #expect(try await store.confirmedPerson(name: "Zoë Kim") == .ambiguous)
        #expect(try await store.confirmedPerson(id: duplicate.identity.id) == .confirmed(duplicate.identity))

        _ = try await store.trashGraphIdentity(
            id: duplicate.identity.id, expectedRevision: duplicate.identity.revision, at: start.addingTimeInterval(1))
        #expect(try await store.confirmedPerson(id: duplicate.identity.id) == .unavailable)
        #expect(try await store.confirmedPerson(name: "Zoe Kim") == .confirmed(first.identity))

        let moved = try await store.trashGraphIdentity(
            id: first.identity.id, expectedRevision: first.identity.revision, at: start.addingTimeInterval(2))
        #expect(try await store.confirmedPerson(name: "Zoe Kim") == .unavailable)
        let restored = try await store.restoreGraphIdentity(
            id: first.identity.id, expectedRevision: moved.identity.revision, at: start.addingTimeInterval(3))
        let rename = try #require(
            try await store.renameGraphIdentity(
                id: first.identity.id, expectedRevision: restored.identity.revision, to: "Zoë Park",
                at: start.addingTimeInterval(4)))
        #expect(try await store.confirmedPerson(name: "Zoe Kim") == .unavailable)
        #expect(try await store.confirmedPerson(name: "Zoe Park") == .confirmed(rename.identity))
    }
}
