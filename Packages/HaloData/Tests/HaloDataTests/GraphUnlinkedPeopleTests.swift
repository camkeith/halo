import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Names in a note that could be links (add-knowledge-graph 4.2, store half). Nothing here writes to a note.
@Suite struct GraphUnlinkedPeopleTests {
    /// Leaves out code and links as the app's matcher does.
    private struct Indexer: GraphNoteMentionIndexing {
        func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
            -> [GraphNoteMentionMatch]
        {
            let body = snapshot.body as NSString
            let code = try NSRegularExpression(pattern: "`[^`]*`")
                .matches(in: snapshot.body, range: NSRange(location: 0, length: body.length)).map(\.range)
            return try GraphWordIndexer().matches(in: snapshot, mayProceed: mayProceed).filter { match in
                !code.contains { NSIntersectionRange($0, NSRange(match.range)).length > 0 }
            }
        }
    }

    private func settle(_ store: LocalStore) async throws {
        while try await store.advanceGraphNoteWork(indexer: Indexer(), mayProceed: { true }) != .idle {}
    }

    @Test func namesComeWithTheirExactPlace() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: f.start).identity
        let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: f.start).identity
        let oak = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: f.start).identity
        let body = "🚀 jon reed, Cameron and Oak. `Jon Reed` twice: Jon Reed. An oak tree."
        let note = try await store.createNote(title: "Plan", body: body, at: f.start)
        func found() async throws -> GraphUnlinkedPeople {
            try await store.graphUnlinkedPeopleCandidates(noteID: note, scope: f.scope)
        }
        #expect(try await found() == GraphUnlinkedPeople(people: [], isPending: true))
        try await settle(store)
        let first = try await found()
        #expect(!first.isPending)
        // A person's one-word name is not enough, and "oak" is a tree.
        #expect(first.people.map(\.text) == ["jon reed", "Oak", "Jon Reed"])
        #expect(first.people.map(\.owner) == [jon, oak, jon])
        for person in first.people {
            #expect((body as NSString).substring(with: NSRange(person.range)) == person.text)
            #expect(person.versionID == first.people[0].versionID)
        }
        let alias = try await store.confirmGraphAlias("Cameron", for: cameron, at: f.start)
        try await settle(store)
        #expect(try await found().people.map(\.text) == ["jon reed", "Cameron", "Oak", "Jon Reed"])
        _ = try await store.undoChangeSet(id: alias.revision, at: f.start)
        #expect(try await found().people.map(\.text) == ["jon reed", "Oak", "Jon Reed"])

        // Someone else with the name makes it a question for the Inbox.
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: f.start)
        try await settle(store)
        #expect(try await found().people.map(\.text) == ["Oak"])
        // An edit is a new version, and the old places are not offered for it.
        try await store.commitNote(id: note, title: "Plan", body: "Now Oak.", author: .owner, at: f.start + 60)
        #expect(try await found() == GraphUnlinkedPeople(people: [], isPending: true))
        try await settle(store)
        #expect(try await found().people.map(\.range) == [4..<7])
        #expect(try await store.graphUnlinkedPeopleCandidates(noteID: "missing", scope: f.scope).people.isEmpty)
        let narrow = GraphEvidenceScope(notes: .only([]), meetings: .all, ownerIdentities: true)
        #expect(try await store.graphUnlinkedPeopleCandidates(noteID: note, scope: narrow).people.isEmpty)
        _ = try await store.trashNote(id: note, at: f.start)
        #expect(try await found().people.isEmpty)
    }

    /// A passage that is already a link is not offered again, whatever the matcher returned.
    @Test func aLinkedPassageIsLeftOut() async throws {
        try await withIndexedStore { store, _ in
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let scope = GraphEvidenceScope(
                notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
            _ = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start)
            _ = try await store.createNote(title: "Jon Reed", body: "", at: start)
            let note = try await store.createNote(title: "Plan", body: "[[Jon Reed]] and Jon Reed.", at: start)
            try await settle(store)
            let mentions = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM mention")
            }
            #expect(mentions == 2)
            let found = try await store.graphUnlinkedPeopleCandidates(noteID: note, scope: scope)
            #expect(found.people.map(\.range) == [17..<25])
        }
    }
}
