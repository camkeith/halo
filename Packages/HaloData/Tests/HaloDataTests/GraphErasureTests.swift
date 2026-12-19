import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Every way to write a name, each kept and undone, against every way to erase the record that holds it.
@Suite struct GraphErasureTests {
    enum Path: CaseIterable {
        case add, rename, otherName, answer, dismiss, merge, separate, split, addFound, foundMeansAnother
        case renameAnother, mergeKeepingTheOther, workplace
    }

    enum Erasing: CaseIterable { case forget, deleteNow, thirtyDays }

    @Test(arguments: Path.allCases, [false, true])
    func anErasedRecordLeavesNoName(_ path: Path, undone: Bool) async throws {
        for erasing in Erasing.allCases {
            try await scan(path, undone: undone, erasing: erasing)
        }
    }

    private func scan(_ path: Path, undone: Bool, erasing: Erasing) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let words = GraphWordIndexer(detects: [("Pat Quillfeather", .person)])
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        func undo(_ set: String) async throws {
            let result = try await store.undoChangeSet(id: set, at: f.start)
            #expect(result.state == .undone && result.keptFields.isEmpty)
        }
        func note(_ text: String) async throws -> String {
            let id = try await store.createNote(title: "Plan", body: text, at: f.start)
            try await f.index(words)
            return id
        }
        func found() async throws -> GraphNameSuggestion {
            try #require(try await store.graphNameSuggestions(scope: f.scope).first)
        }
        let jon = try await person("Jon Rivera")
        let keeps = try await person("Cameron Park")
        // Notes keep their words when a person is forgotten, so each is gone before the scan.
        var notes: [String] = []
        var erased: [String] = []

        switch path {
        case .add:
            let edit = try await store.createGraphIdentity(
                kind: .person, displayName: "Pat Quillfeather", at: f.start)
            erased = [edit.identity.id]
            if undone {
                try await undo(edit.changeSetID)
                erased = [try await person("pat  quillfeather").id]
            }
        case .rename:
            let pat = try await person("Pat Quillfeather")
            let edit = try #require(
                try await store.renameGraphIdentity(
                    id: pat.id, expectedRevision: pat.revision, to: "Pat Zebrawood", at: f.start))
            if undone { try await undo(edit.changeSetID) }
            erased = [pat.id]
        case .otherName:
            let pat = try await person("Pat Quillfeather")
            let alias = try await store.confirmGraphAlias("Zebrawood", for: pat, at: f.start)
            if undone { try await undo(alias.revision) }
            erased = [pat.id]
        case .answer:
            let pat = try await person("Pat Quillfeather")
            for owner in [pat, jon] { _ = try await store.confirmGraphAlias("Coach", for: owner, at: f.start) }
            notes = [try await note("Coach called.")]
            let item = try #require(try await store.graphInbox(scope: f.scope).first)
            let set = try await store.answerGraphInboxItem(item, with: pat, scope: f.scope, at: f.start)
            if undone { try await undo(set) }
            erased = [pat.id]
        case .dismiss:
            notes = [try await note("Pat Quillfeather called.")]
            let set = try await store.dismissGraphNameSuggestion(try await found(), at: f.start)
            if undone { try await undo(set) }
            erased = [try await person("Pat Quillfeather").id]
        case .merge, .mergeKeepingTheOther:
            let pat = try await person("Pat Quillfeather")
            _ = try await store.confirmGraphAlias("Zebrawood", for: pat, at: f.start)
            let set = try await store.mergeGraphIdentity(pat, into: jon, at: f.start)
            if undone { try await undo(set) }
            erased = [path == .merge && undone ? pat.id : jon.id]
        case .separate:
            let pat = try await person("Pat Quillfeather")
            _ = try await store.confirmGraphAlias("Zebrawood", for: pat, at: f.start)
            _ = try await store.mergeGraphIdentity(pat, into: jon, at: f.start)
            let set = try await store.separateGraphIdentity(pat.id, from: jon, at: f.start)
            if undone { try await undo(set) }
            erased = [undone ? jon.id : pat.id]
        case .split:
            let pat = try await person("Pat Quillfeather")
            let half = try await store.createGraphIdentity(
                kind: .person, displayName: "Pat Quillfeather", at: f.start)
            if undone { try await undo(half.changeSetID) }
            erased = undone ? [pat.id] : [pat.id, half.identity.id]
        case .addFound:
            notes = [try await note("Pat Quillfeather called.")]
            // Taken back as a company: the name is what counts, not the kind.
            let edit = try await store.addGraphNameSuggestion(
                try await found(), as: undone ? .company : .person, at: f.start)
            erased = [edit.identity.id]
            if undone {
                try await undo(edit.changeSetID)
                erased = [
                    try await store.addGraphNameSuggestion(try await found(), as: .person, at: f.start).identity.id
                ]
            }
        case .foundMeansAnother:
            notes = [try await note("Pat Quillfeather called.")]
            let set = try await store.confirmGraphNameSuggestion(try await found(), means: jon, at: f.start)
            erased = [jon.id]
            if undone {
                try await undo(set)
                // Offered again, at once.
                erased = [
                    try await store.addGraphNameSuggestion(try await found(), as: .person, at: f.start).identity.id
                ]
            }
        case .renameAnother:
            let edit = try #require(
                try await store.renameGraphIdentity(
                    id: jon.id, expectedRevision: jon.revision, to: "Pat Quillfeather", at: f.start))
            erased = [jon.id]
            if undone {
                try await undo(edit.changeSetID)
                erased = [try await person("Pat Quillfeather").id]
            }
        case .workplace:
            let pat = try await person("Pat Quillfeather")
            let company = try await store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start)
            let start = GraphRelationshipBound(
                instant: Date(timeIntervalSince1970: 1_700_006_400), zone: "UTC", precision: .day)
            let job = try await store.createWorksAt(person: pat, company: company.identity, start: start, at: f.start)
            if undone { try await undo(job.changeSetID) }
            erased = [pat.id]
        }
        try await f.index(words)
        for id in notes { try await store.deleteNoteNow(id: id) }

        for id in erased {
            let now = try #require(try await store.ownerGraphIdentity(id: id))
            if erasing == .forget {
                try await store.forgetGraphIdentity(id: id, expectedRevision: now.revision, at: f.start)
                continue
            }
            let hidden = try await store.trashGraphIdentity(id: id, expectedRevision: now.revision, at: f.start)
            if erasing == .deleteNow {
                try await store.deleteGraphIdentityNow(id: id, expectedRevision: hidden.identity.revision)
            }
        }
        if erasing == .thirtyDays { try await store.runRetention(at: f.start.addingTimeInterval(31 * 86_400)) }

        let label = "\(path) undone=\(undone) \(erasing)"
        let survives = !erased.contains(jon.id)
        // With the merge taken back, Pat is still here and only Jon goes.
        let pat = path == .mergeKeepingTheOther && undone ? [] : ["uillfeather", "ebrawood"]
        let names = pat + (survives ? [] : ["Rivera"])
        let pages = try await decryptedPages(store)
        for token in names + erased.map({ String($0.dropFirst("entity:".count)) }) {
            #expect(try await f.leftover(token) == nil, "\(label): \(token.prefix(12))")
            #expect(!contains(Data(token.utf8), in: pages), "\(label): \(token.prefix(12)) in a page")
        }
        // Nobody else lost anything.
        let people = try await store.ownerGraphDirectory(kind: .person).entries
        #expect(people.contains { $0.id == keeps.id && $0.displayName == keeps.displayName }, "\(label)")
        #expect(people.contains { $0.id == jon.id && $0.displayName == jon.displayName } == survives, "\(label)")
        let sound = try await store.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
                && Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
        }
        #expect(sound, "\(label)")
    }

    /// Redo needs a record that was taken back, so it stays for as long as Trash would keep it.
    @Test func aRecordTakenBackCanReturnForThirtyDays() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let day: TimeInterval = 86_400
        let added = try await f.store.createGraphIdentity(kind: .person, displayName: "Pat Quillfeather", at: f.start)
        let back = try #require(
            try await f.store.undoChangeSet(id: added.changeSetID, at: f.start).recordedChangeSetID)
        try await f.store.runRetention(at: f.start + 29 * day)
        let redone = try #require(
            try await f.store.undoChangeSet(id: back, at: f.start + 29 * day).recordedChangeSetID)
        #expect(try await f.store.ownerGraphIdentity(id: added.identity.id) == added.identity)

        // The 30 days start at the last Undo, not at the first.
        let last = try #require(
            try await f.store.undoChangeSet(id: redone, at: f.start + 29 * day).recordedChangeSetID)
        try await f.store.runRetention(at: f.start + 58 * day)
        #expect(try await f.leftover("Quillfeather") != nil)
        try await f.store.runRetention(at: f.start + 59 * day)
        #expect(try await f.leftover("Quillfeather") == nil)
        #expect(!contains(Data("Quillfeather".utf8), in: try await decryptedPages(f.store)))
        #expect(try await f.store.undoChangeSet(id: last, at: f.start + 59 * day).state == .tombstone)
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.isEmpty)
    }

    /// Someone real can be merged into a record whose Add is then taken back. Cleaning up must not erase them.
    @Test func expiryKeepsAPersonMergedIntoARecordTakenBack() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let pat = try await f.store.createGraphIdentity(kind: .person, displayName: "Pat Quillfeather", at: f.start)
        _ = try await f.store.mergeGraphIdentity(jon, into: pat.identity, at: f.start)
        let back = try #require(try await f.store.undoChangeSet(id: pat.changeSetID, at: f.start).recordedChangeSetID)
        try await f.store.runRetention(at: f.start.addingTimeInterval(31 * 86_400))
        _ = try await f.store.undoChangeSet(id: back, at: f.start.addingTimeInterval(31 * 86_400))
        #expect(try await f.store.mergedGraphIdentities(into: pat.identity.id).map(\.displayName) == ["Jon Rivera"])
    }

    /// Only what was taken back goes: a name another person had, or has, stays in their own history.
    @Test func forgettingKeepsNamesOthersReallyHad() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Pat Ortiz", at: f.start).identity
        let edit = try #require(
            try await store.renameGraphIdentity(
                id: jon.id, expectedRevision: jon.revision, to: "Jon Rivera", at: f.start))
        _ = try await store.confirmGraphAlias("Coach", for: edit.identity, at: f.start)
        let pat = try await store.createGraphIdentity(kind: .person, displayName: "Pat Ortiz", at: f.start).identity
        _ = try await store.confirmGraphAlias("Coach", for: pat, at: f.start)
        try await store.forgetGraphIdentity(id: pat.id, expectedRevision: pat.revision, at: f.start)
        let names = try await store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
        #expect(names == ["Coach"])
        _ = try await store.undoChangeSet(id: edit.changeSetID, at: f.start)
        #expect(try await store.ownerGraphIdentity(id: jon.id) == jon)
    }

    /// A name the owner removed by hand was answered, so it is not offered. One taken back with Undo was not.
    @Test(arguments: [false, true]) func onlyAnUndoneAnswerIsOfferedAgain(undone: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        _ = try await f.store.createNote(title: "Plan", body: "Pat Quillfeather called.", at: f.start)
        try await f.index(GraphWordIndexer(detects: [("Pat Quillfeather", .person)]))
        let item = try #require(try await f.store.graphNameSuggestions(scope: f.scope).first)
        let set = try await f.store.confirmGraphNameSuggestion(item, means: jon, at: f.start)
        if undone {
            let back = try #require(try await f.store.undoChangeSet(id: set, at: f.start).recordedChangeSetID)
            #expect(try await f.store.graphNameSuggestions(scope: f.scope) == [item])
            _ = try await f.store.undoChangeSet(id: back, at: f.start)
            #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        } else {
            let alias = try #require(
                try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).first)
            _ = try await f.store.removeGraphAlias(alias, from: jon, at: f.start)
            #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        }
    }
}

extension GraphErasureTests {
    /// Search by meaning reads notes, meetings and dictations only. What the owner writes about people is never in it,
    /// so a name that Separate or Forget takes away has no passage or vector to leave behind.
    @Test func aPersonsNamesAreNeverFoundByMeaning() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let embedder = FakePassageEmbedder()
        func found(_ text: String) async throws -> [String] {
            try await indexEverything(store, embedder)
            return try await store.semanticPassages(
                near: embedder.vector(text),
                query: RetrievalLexicalQuery(query: AskQuery(terms: []), notes: .all, meetings: true),
                dictations: true, space: embedder.space, limit: 10
            ).map(\.id)
        }
        // The note says the name; the record's other name and workplace are close in meaning to the questions.
        let note = try await store.createNote(title: "Plan", body: "Quillfeather fixed the gutter.", at: f.start)
        let jon = try await store.createGraphIdentity(
            kind: .person, displayName: "Jon Quillfeather", at: f.start
        ).identity
        _ = try await store.confirmGraphAlias("Furnace", for: jon, at: f.start)
        let company = try await store.createGraphIdentity(
            kind: .company, displayName: "Liability Lawyer", at: f.start
        ).identity
        let since = GraphRelationshipBound(instant: f.start, zone: "UTC", precision: .instant)
        _ = try await store.createWorksAt(person: jon, company: company, start: since, at: f.start)
        try await f.index()
        #expect(try await found("boiler").isEmpty)
        #expect(try await found("contract").isEmpty)
        #expect(try await found("shingles") == [note])

        let cameron = try await store.createGraphIdentity(
            kind: .person, displayName: "Cameron Park", at: f.start
        ).identity
        _ = try await store.mergeGraphIdentity(jon, into: cameron, at: f.start)
        #expect(try await found("boiler").isEmpty)
        #expect(try await found("contract").isEmpty)
        _ = try await store.separateGraphIdentity(jon.id, from: cameron, at: f.start)
        #expect(try await found("boiler").isEmpty)
        #expect(try await found("contract").isEmpty)

        let now = try #require(try await store.ownerGraphIdentity(id: jon.id))
        try await store.forgetGraphIdentity(id: jon.id, expectedRevision: now.revision, at: f.start)
        #expect(try await found("boiler").isEmpty)
        #expect(try await f.leftover("Furnace") == nil)
        // Forget leaves the owner's note as it is, so it is still found. Deleting the note takes the name with it.
        #expect(try await found("shingles") == [note])
        try await store.deleteNoteNow(id: note)
        #expect(try await found("shingles").isEmpty)
        #expect(try await f.leftover("Quillfeather") == nil)
        #expect(!contains(Data("Quillfeather".utf8), in: try await decryptedPages(store)))
        let vectors = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM semantic_passage")
        }
        #expect(vectors == 0)
    }
}
