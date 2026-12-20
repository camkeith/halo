import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphReadToolTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true)

    @Test func exactNamesRespectKindScopeAndAmbiguity() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Sam Li", at: start).identity
        let personNode = try #require(try await store.graphNode(id: person.id, scope: scope, time: .during(nil)))
        let companyNode = try #require(try await store.graphNode(id: company.id, scope: scope, time: .during(nil)))
        #expect(
            try await store.graphEntity(named: " sÁm  LI ", kind: .person, scope: scope, time: .during(nil))
                == .found(personNode))
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .organization, scope: scope, time: .during(nil))
                == .found(companyNode))

        _ = try await store.createGraphIdentity(kind: .person, displayName: "Sám  Li", at: start)
        let denied = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: false)
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: denied, time: .during(nil))
                == .unavailable)
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: scope, time: .during(nil))
                == .ambiguous)
        for name in ["Sam", "sam@example.com"] {
            #expect(
                try await store.graphEntity(named: name, kind: .person, scope: scope, time: .during(nil))
                    == .unavailable)
        }
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .note, scope: scope, time: .during(nil))
                == .unavailable)
        let range = DateInterval(start: start, duration: 1)
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .organization, scope: scope, time: .during(range))
                == .unavailable)
    }

    @Test func exactNameTracksTheSelectedRevisionAndCurrentVisibility() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start).identity
        let renamed = try #require(
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: person.revision, to: "Sam Lee", at: start.addingTimeInterval(1)))
        let past = GraphTimeFilter.asOf(start)
        let pastNode = try #require(try await store.graphNode(id: person.id, scope: scope, time: past))
        let currentNode = try #require(try await store.graphNode(id: person.id, scope: scope, time: .during(nil)))
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: scope, time: past) == .found(pastNode))
        #expect(
            try await store.graphEntity(named: "Sam Lee", kind: .person, scope: scope, time: .during(nil))
                == .found(currentNode))
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: scope, time: .during(nil))
                == .unavailable)

        let trashTime = start.addingTimeInterval(2)
        let trashed = try await store.trashGraphIdentity(
            id: person.id, expectedRevision: renamed.identity.revision, at: trashTime)
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: scope, time: past) == .unavailable)
        _ = try await store.restoreGraphIdentity(
            id: person.id, expectedRevision: trashed.identity.revision, at: start.addingTimeInterval(3))
        #expect(
            try await store.graphEntity(named: "Sam Li", kind: .person, scope: scope, time: past) == .found(pastNode))
        #expect(
            try await store.graphEntity(named: "Sam Lee", kind: .person, scope: scope, time: .asOf(trashTime))
                == .unavailable)
    }
}
