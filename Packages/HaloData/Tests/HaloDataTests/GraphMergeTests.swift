import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphMergeTests {
    private func day(_ value: TimeInterval) -> GraphRelationshipBound {
        GraphRelationshipBound(
            instant: Date(timeIntervalSince1970: 1_700_006_400 + value * 86_400), zone: "UTC", precision: .day)
    }

    @Test func mergeMovesNamesWorkplacesAndEvidenceAndUndoesAsOne() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let other = try await f.store.createGraphIdentity(kind: .person, displayName: "Jonathan Rivera", at: f.start)
            .identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.confirmGraphAlias("JR", for: other, at: f.start)
        _ = try await f.store.createWorksAt(person: other, company: acme, start: day(0), at: f.start)
        let one = try await f.store.createNote(title: "One", body: "Jon Rivera", at: f.start)
        let two = try await f.store.createNote(title: "Two", body: "Jonathan Rivera", at: f.start)
        try await f.index()

        let set = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        try await f.index()
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries == [jon])
        #expect(try await f.store.trashedGraphIdentities().isEmpty)
        #expect(try await f.linked(to: jon.id) == ["note:\(one)", "note:\(two)"])
        #expect(
            try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
                == ["Jonathan Rivera", "JR"].sorted { GraphResolver.nameKey($0) < GraphResolver.nameKey($1) })
        let works = try await f.store.graphNeighbors(
            .init(nodeID: jon.id, scope: f.scope, time: .during(nil), predicates: [.worksAt]))
        #expect(works.neighbors.map(\.target.id) == [acme.id])
        let merged = try await f.store.mergedGraphIdentities(into: jon.id)
        #expect(merged.map(\.displayName) == ["Jonathan Rivera"])

        let undone = try await f.store.undoChangeSet(id: set, at: f.start)
        try await f.index()
        #expect(undone.keptFields.isEmpty)
        #expect(Set(try await f.store.ownerGraphDirectory(kind: .person).entries.map(\.id)) == [jon.id, other.id])
        #expect(try await f.linked(to: jon.id) == ["note:\(one)"])
        #expect(try await f.linked(to: other.id) == ["note:\(two)"])
        #expect(try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).isEmpty)

        // Redo, then take the record out from the page.
        _ = try await f.store.undoChangeSet(id: try #require(undone.recordedChangeSetID), at: f.start)
        #expect(try await f.store.mergedGraphIdentities(into: jon.id).count == 1)
        _ = try await f.store.separateGraphIdentity(other.id, from: jon, at: f.start)
        #expect(try await f.store.mergedGraphIdentities(into: jon.id).isEmpty)
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.count == 2)
    }

    @Test func forgettingTheSurvivorErasesItsMergedRecords() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Quillfeather", at: f.start)
            .identity
        let other = try await f.store.createGraphIdentity(kind: .person, displayName: "J Quillfeather", at: f.start)
            .identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.createWorksAt(person: other, company: acme, start: day(0), at: f.start)
        let set = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        try await f.store.forgetGraphIdentity(id: jon.id, expectedRevision: jon.revision, at: f.start)
        #expect(try await f.leftover("Quillfeather") == nil)
        #expect(try await f.leftover(String(jon.id.dropFirst("entity:".count))) == nil)
        #expect(try await f.leftover(String(other.id.dropFirst("entity:".count))) == nil)
        #expect(try await f.store.ownerGraphDirectory(kind: .company).entries == [acme])
        #expect(try await f.store.undoChangeSet(id: set, at: f.start).state == .tombstone)
    }

    /// Names, aliases, an Inbox answer, links, a merge and Undo history: none of it is left in a table or in a page
    /// of the file, freed pages included.
    @Test func forgetLeavesNothingInTheFile() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let same = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let other = try await f.store.createGraphIdentity(kind: .person, displayName: "J Quillfeather", at: f.start)
            .identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.confirmGraphAlias("Quillfeather JR", for: jon, at: f.start)
        _ = try await f.store.createWorksAt(person: jon, company: acme, start: day(0), at: f.start)
        let note = try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
        try await f.index()
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: jon, scope: f.scope, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: jon.id) == ["note:\(note)"])
        _ = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)

        try await f.store.forgetGraphIdentity(id: jon.id, expectedRevision: jon.revision, at: f.start)
        let pages = try await decryptedPages(f.store)
        for token in ["Quillfeather", jon.id, other.id].map({ $0.replacingOccurrences(of: "entity:", with: "") }) {
            #expect(try await f.leftover(token) == nil)
            #expect(!contains(Data(token.utf8), in: pages))
        }
        // The note and the other Jon Rivera stay.
        #expect(try await f.store.ownerGraphIdentity(id: same.id) == same)
        #expect(try await f.leftover("Jon Rivera called.") != nil)
    }

    @Test func forgettingAfterASeparationKeepsTheOtherPerson() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let other = try await f.store.createGraphIdentity(kind: .person, displayName: "Cameron Rivera", at: f.start)
            .identity
        _ = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        _ = try await f.store.separateGraphIdentity(other.id, from: jon, at: f.start)
        try await f.store.forgetGraphIdentity(id: jon.id, expectedRevision: jon.revision, at: f.start)
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.map(\.displayName) == ["Cameron Rivera"])
    }

    @Test func mergeNeedsTwoCurrentRecordsOfOneKind() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        await #expect(throws: StoreError.conflict) {
            try await f.store.mergeGraphIdentity(acme, into: jon, at: f.start)
        }
        await #expect(throws: StoreError.conflict) {
            try await f.store.mergeGraphIdentity(jon, into: jon, at: f.start)
        }
    }

    @Test func answersFollowAMergedPerson() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let a = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let b = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let c = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let note = try await f.store.createNote(title: "Plan", body: "Jon Rivera", at: f.start)
        try await f.index()
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: b, scope: f.scope, at: f.start)
        let set = try await f.store.mergeGraphIdentity(b, into: a, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: a.id) == ["note:\(note)"])
        #expect(try await f.linked(to: c.id).isEmpty)
        _ = try await f.store.undoChangeSet(id: set, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: b.id) == ["note:\(note)"])
        #expect(try await f.linked(to: a.id).isEmpty)
    }
}
