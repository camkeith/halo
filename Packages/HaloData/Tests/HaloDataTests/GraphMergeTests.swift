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

    /// A merge copies workplaces. A copy of what a meeting said is still what a meeting said, and one that was replaced
    /// is still replaced, through Separate and Undo too.
    @Test func aCopiedWorkplaceKeepsItsTaintAndItsStatus() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func identity(_ kind: GraphOwnerIdentity.Kind, _ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: kind, displayName: name, at: f.start).identity
        }
        let jon = try await identity(.person, "Jon Reed")
        let twin = try await identity(.person, "Jonathan Reed")
        let oak = try await identity(.company, "Oak")
        let elm = try await identity(.company, "Elm")
        let pine = try await identity(.company, "Pine")
        // One the owner wrote, and one that a meeting replaced.
        _ = try await f.store.createWorksAt(person: jon, company: pine, start: day(100), at: f.start)
        let job = try await f.store.createWorksAt(person: jon, company: oak, start: day(100), at: f.start)
        let meeting = try await f.meeting("Jon Reed moved to Elm.")
        let block = try #require(try await f.store.snapshotGraphMeetingMentions(id: meeting))
        _ = try await f.store.proposeWorkplaceReplacement(
            GraphWorkplaceTarget(relationship: job.relationship, person: jon, company: oak), with: elm,
            start: day(200),
            from: .meeting(id: meeting, revision: block.revision, block: block.blockID, range: 0..<22), at: f.start)
        let proposal = try #require(try await f.store.workplaceProposals(scope: f.scope).first)
        _ = try await f.store.approveWorkplaceProposal(proposal, scope: f.scope, at: f.start)
        func jobs(_ person: GraphOwnerIdentity) async throws -> [String] {
            try await f.store.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT c.display_name||' '||e.status||' '||ev.taint||' '||m.taint FROM edge e
                        JOIN edge_evidence ev ON ev.edge_id=e.id JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                        JOIN graph_lineage l ON l.id=g.lineage_id JOIN graph_membership m ON m.id=l.primary_member
                        JOIN entity c ON c.node_key=e.dst_key
                        WHERE e.src_key=? AND e.layer='E' AND e.expired_at IS NULL ORDER BY 1
                        """, arguments: [person.id])
            }
        }
        let expected = [
            "Elm accepted mixed mixed", "Oak superseded mixed mixed", "Pine accepted first-party first-party",
        ]
        #expect(try await jobs(jon) == expected)
        let merge = try await f.store.mergeGraphIdentity(jon, into: twin, at: f.start)
        #expect(try await jobs(twin) == expected)
        // The copies can be read, so each one matches its own journal.
        let readable = try await f.store.read { db in try GraphRelationshipJournal.assertions(db, of: twin.id).count }
        #expect(readable == 3)
        let undone = try await f.store.undoChangeSet(id: merge, at: f.start)
        #expect(try await jobs(twin).isEmpty)
        #expect(try await jobs(jon) == expected)
        _ = try await f.store.undoChangeSet(id: #require(undone.recordedChangeSetID), at: f.start)
        #expect(try await jobs(twin) == expected)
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

    enum Ending: CaseIterable { case undo, separate, redoneThenUndone }

    /// The names and workplaces a merge copied are switched off when it ends. Erasing the record erases them too.
    @Test(arguments: Ending.allCases, [false, true])
    func erasingAPersonWhoseMergeEndedLeavesNoNameBehind(ending: Ending, throughTrash: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let other = try await f.store.createGraphIdentity(
            kind: .person, displayName: "Cameron Quillfeather", at: f.start
        )
        .identity
        let same = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Park", at: f.start).identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.confirmGraphAlias("JR", for: jon, at: f.start)
        for person in [other, same] { _ = try await f.store.confirmGraphAlias("Zebrawood", for: person, at: f.start) }
        _ = try await f.store.createWorksAt(person: other, company: acme, start: day(0), at: f.start)
        let note = try await f.store.createNote(title: "Plan", body: "Ask Zebrawood.", at: f.start)
        try await f.index()
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: other, scope: f.scope, at: f.start)

        let set = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        if ending == .separate {
            _ = try await f.store.separateGraphIdentity(other.id, from: jon, at: f.start)
        } else {
            let undone = try await f.store.undoChangeSet(id: set, at: f.start)
            if ending == .redoneThenUndone {
                let redone = try await f.store.undoChangeSet(
                    id: try #require(undone.recordedChangeSetID), at: f.start)
                _ = try await f.store.undoChangeSet(id: try #require(redone.recordedChangeSetID), at: f.start)
            }
        }
        let now = try #require(try await f.store.ownerGraphIdentity(id: other.id))
        if throughTrash {
            _ = try await f.store.trashGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
            try await f.store.runRetention(at: f.start.addingTimeInterval(31 * 86_400))
        } else {
            try await f.store.forgetGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
        }
        #expect(try await f.leftover("Quillfeather") == nil)
        #expect(try await f.leftover(String(other.id.dropFirst("entity:".count))) == nil)
        // Jon Park still has that other name. Nothing of it stays on Jon Rivera, who keeps their own.
        let left = try await f.store.read { db in
            try [
                "SELECT COUNT(*) FROM graph_alias_revision a JOIN entity e ON e.id=a.entity_id WHERE e.node_key=?",
                "SELECT COUNT(*) FROM graph_name_choice c JOIN entity e ON e.id=c.entity_id WHERE e.node_key=?",
                "SELECT COUNT(*) FROM edge WHERE src_key=? AND type='WORKS_AT'",
                "SELECT COUNT(*) FROM change_field WHERE after_value LIKE '%'||?||'%' AND object_kind='graph_relationship'",
            ].map { try Int.fetchOne(db, sql: $0, arguments: [jon.id]) }
        }
        #expect(left == [1, 0, 0, 0])
        #expect(
            try await f.store.graphAliases(for: [jon.id, same.id], scope: f.scope, time: .during(nil))
                .map(\.spelling).sorted() == ["JR", "Zebrawood"])
        try await f.index()
        #expect(try await f.linked(to: same.id) == [])
        #expect(try await f.leftover("Ask Zebrawood.") != nil, "\(note)")
    }

    /// Undoing a Separate merges again, under a new change. The older Undo of that merge has to end it all the same,
    /// so each Undo and Redo, newest first as the window does it, takes exactly one step.
    @Test func undoAndRedoStepThroughASeparateInOrder() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let pat = try await person("Pat Quillfeather")
        let bea = try await person("Bea Park")
        let cat = try await person("Cat Rivera")
        func state() async throws -> [String] {
            var rows: [String] = []
            for person in [pat, bea, cat] {
                guard try await f.store.ownerGraphIdentity(id: person.id) != nil else { continue }
                let names = try await f.store.graphAliases(for: [person.id], scope: f.scope, time: .during(nil))
                rows.append("\(person.displayName): \(names.map(\.spelling).sorted())")
            }
            return rows
        }
        let apart = ["Pat Quillfeather: []", "Bea Park: []", "Cat Rivera: []"]
        let first = ["Bea Park: [\"Pat Quillfeather\"]", "Cat Rivera: []"]
        let both = ["Cat Rivera: [\"Bea Park\", \"Pat Quillfeather\"]"]

        var undos = [try await f.store.mergeGraphIdentity(pat, into: bea, at: f.start)]
        undos.append(try await f.store.mergeGraphIdentity(bea, into: cat, at: f.start))
        #expect(try await state() == both)
        undos.append(try await f.store.separateGraphIdentity(bea.id, from: cat, at: f.start))
        #expect(try await state() == first)

        for _ in 0..<2 {
            var redos: [String] = []
            for expected in [both, first, apart] {
                let set = undos.removeLast()
                let result = try await f.store.undoChangeSet(id: set, at: f.start)
                redos.append(try #require(result.recordedChangeSetID))
                #expect(try await state() == expected)
            }
            for expected in [first, both, first] {
                let set = redos.removeLast()
                let result = try await f.store.undoChangeSet(id: set, at: f.start)
                undos.append(try #require(result.recordedChangeSetID))
                #expect(try await state() == expected)
            }
        }
        for set in undos.reversed() { _ = try await f.store.undoChangeSet(id: set, at: f.start) }
        let now = try #require(try await f.store.ownerGraphIdentity(id: pat.id))
        try await f.store.forgetGraphIdentity(id: pat.id, expectedRevision: now.revision, at: f.start)
        #expect(try await f.leftover("Quillfeather") == nil)
    }

    enum LaterChange: CaseIterable { case redo, undoSeparate, circle, trash, renamed, elsewhere }

    /// Two windows, each with its own Undo. The first takes a merge apart, the second merges or trashes the person it
    /// went into, and then the first asks for its merge again. That would put each person inside the other, or inside
    /// someone in Trash, where nobody finds them. Or the person was renamed or merged elsewhere, and only their names would
    /// move. So nothing is merged, and the caller learns that a later change stays.
    @Test(arguments: LaterChange.allCases) func mergingAgainLeavesALaterChange(_ change: LaterChange) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        var people: [String: GraphOwnerIdentity] = [:]
        for name in ["Ann Reed", "Cat Rivera", "Dan Park"] {
            people[name] =
                try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
            _ = try await f.store.createNote(title: name, body: "Ask \(name).", at: f.start)
        }
        let (ann, cat, dan) = (
            try #require(people["Ann Reed"]), try #require(people["Cat Rivera"]), try #require(people["Dan Park"])
        )
        func current(_ person: GraphOwnerIdentity) async throws -> GraphOwnerIdentity {
            try #require(try await f.store.ownerGraphIdentity(id: person.id))
        }
        func state() async throws -> [String] {
            try await f.index()
            var rows: [String] = []
            for person in try await f.store.ownerGraphDirectory(kind: .person).entries {
                let merged = try await f.store.mergedGraphIdentities(into: person.id).map(\.displayName).sorted()
                let names = try await f.store.graphAliases(for: [person.id], scope: f.scope, time: .during(nil))
                let notes = try await f.linked(to: person.id).count
                rows.append("\(person.displayName) \(merged) \(names.map(\.spelling).sorted()) \(notes)")
            }
            return rows.sorted()
                + (try await f.store.trashedGraphIdentities()).map { "Trash \($0.identity.displayName)" }
        }

        let merge = try await f.store.mergeGraphIdentity(ann, into: dan, at: f.start)
        let again: String
        switch change {
        case .redo, .circle, .renamed, .elsewhere:
            again = try #require(try await f.store.undoChangeSet(id: merge, at: f.start).recordedChangeSetID)
        case .undoSeparate, .trash:
            again = try await f.store.separateGraphIdentity(ann.id, from: dan, at: f.start)
        }
        switch change {
        case .redo, .undoSeparate:
            _ = try await f.store.mergeGraphIdentity(current(dan), into: current(ann), at: f.start)
        case .circle:
            _ = try await f.store.mergeGraphIdentity(current(dan), into: cat, at: f.start)
            _ = try await f.store.mergeGraphIdentity(cat, into: current(ann), at: f.start)
        case .trash:
            _ = try await f.store.trashGraphIdentity(
                id: dan.id, expectedRevision: try await current(dan).revision, at: f.start)
        case .renamed:
            _ = try await f.store.renameGraphIdentity(
                id: ann.id, expectedRevision: try await current(ann).revision, to: "Ann Reed-Lane", at: f.start)
        case .elsewhere:
            _ = try await f.store.mergeGraphIdentity(current(ann), into: cat, at: f.start)
        }
        let before = try await state()
        #expect(
            before
                == [
                    .redo: ["Ann Reed [\"Dan Park\"] [\"Dan Park\"] 2", "Cat Rivera [] [] 1"],
                    .undoSeparate: ["Ann Reed [\"Dan Park\"] [\"Dan Park\"] 2", "Cat Rivera [] [] 1"],
                    .circle: ["Ann Reed [\"Cat Rivera\"] [\"Cat Rivera\", \"Dan Park\"] 3"],
                    .trash: ["Ann Reed [] [] 1", "Cat Rivera [] [] 1", "Trash Dan Park"],
                    .renamed: ["Ann Reed-Lane [] [] 0", "Cat Rivera [] [] 1", "Dan Park [] [] 1"],
                    .elsewhere: ["Cat Rivera [\"Ann Reed\"] [\"Ann Reed\"] 2", "Dan Park [] [] 1"],
                ][change])

        let result = try await f.store.undoChangeSet(id: again, at: f.start)
        #expect(result.state == .undone)
        #expect(result.keptFields == ["state"])
        #expect(result.recordedChangeSetID == nil)
        #expect(try await state() == before)
    }

    /// The same Redo still merges when nothing stands in its way: right away, after unrelated changes, and after the
    /// other person was renamed in a second window.
    @Test func mergingAgainStillWorksWhenBothAreShown() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let (ann, cat, dan) = (
            try await person("Ann Reed"), try await person("Cat Rivera"), try await person("Dan Park")
        )
        func redo(_ set: String) async throws -> String {
            let result = try await f.store.undoChangeSet(id: set, at: f.start)
            #expect(result.keptFields.isEmpty)
            #expect(try await f.store.mergedGraphIdentities(into: dan.id).map(\.id).contains(ann.id))
            return try #require(result.recordedChangeSetID)
        }
        func undo(_ set: String) async throws -> String {
            let result = try await f.store.undoChangeSet(id: set, at: f.start)
            #expect(result.keptFields.isEmpty)
            #expect(try await f.store.ownerGraphIdentity(id: ann.id) != nil)
            return try #require(result.recordedChangeSetID)
        }

        var merge = try await f.store.mergeGraphIdentity(ann, into: dan, at: f.start)
        for _ in 0..<3 { merge = try await redo(try await undo(merge)) }

        // Someone else is added, renamed and merged into the person who stays.
        var again = try await undo(merge)
        _ = try await person("Jon Lane")
        _ = try await f.store.renameGraphIdentity(
            id: cat.id, expectedRevision: cat.revision, to: "Cat Lane", at: f.start)
        let other = try #require(try await f.store.ownerGraphIdentity(id: cat.id))
        _ = try await f.store.mergeGraphIdentity(other, into: dan, at: f.start)
        merge = try await redo(again)

        // The person who stays is renamed, and later moved to Trash and back.
        again = try await undo(merge)
        _ = try await f.store.renameGraphIdentity(
            id: dan.id, expectedRevision: dan.revision, to: "Dan Stone", at: f.start)
        merge = try await redo(again)
        again = try await undo(merge)
        let renamed = try #require(try await f.store.ownerGraphIdentity(id: dan.id))
        let trash = try await f.store.trashGraphIdentity(
            id: dan.id, expectedRevision: renamed.revision, at: f.start)
        _ = try await f.store.undoChangeSet(id: trash.changeSetID, at: f.start)
        merge = try await redo(again)
        _ = try await undo(merge)
        #expect(try await f.store.mergedGraphIdentities(into: dan.id).map(\.displayName) == ["Cat Lane"])
    }

    enum Brought: CaseIterable { case name, workplace }

    /// What a merge brought is removed by hand, so the Separate cannot take it back. Undo of the removal brings it
    /// back, and then it must still end with the merge, by Undo or by a second Separate.
    @Test(arguments: Brought.allCases, [false, true])
    func whatAMergeBroughtEndsWithItAfterARemovalIsUndone(_ brought: Brought, bySeparate: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let pat = try await person("Pat Quillfeather")
        let jon = try await person("Jon Rivera")
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.createWorksAt(person: pat, company: acme, start: day(0), at: f.start)
        let note = try await f.store.createNote(title: "Plan", body: "Ask Pat Quillfeather.", at: f.start)
        func jobs(_ person: GraphOwnerIdentity) async throws -> [GraphNeighbor] {
            try await f.store.graphNeighbors(
                .init(nodeID: person.id, scope: f.scope, time: .during(nil), includeMentions: true)
            ).neighbors.filter { $0.predicate == .worksAt && $0.status == .accepted }
        }
        func names() async throws -> [String] {
            try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
        }
        func undo(_ set: String) async throws -> String {
            try #require(try await f.store.undoChangeSet(id: set, at: f.start).recordedChangeSetID)
        }

        let merge = try await f.store.mergeGraphIdentity(pat, into: jon, at: f.start)
        let removal: String
        switch brought {
        case .name:
            let alias = try #require(
                try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).first)
            removal = try await f.store.removeGraphAlias(alias, from: jon, at: f.start)
        case .workplace:
            let proof = try #require(try await jobs(jon).first).evidenceID
            let target = try #require(
                try await f.store.workplaceTarget(
                    evidenceID: proof, scope: f.scope, time: .during(nil), action: .remove))
            removal = try await f.store.removeWorksAt(target, at: f.start).changeSetID
        }
        let separate = try await f.store.separateGraphIdentity(pat.id, from: jon, at: f.start)
        _ = try await undo(separate)
        _ = try await undo(removal)
        #expect(try await names() == ["Pat Quillfeather"])
        #expect(try await jobs(jon).count == 1)

        let end =
            bySeparate
            ? try await f.store.separateGraphIdentity(pat.id, from: jon, at: f.start) : try await undo(merge)
        #expect(try await names().isEmpty)
        #expect(try await jobs(jon).isEmpty)
        #expect(try await jobs(pat).count == 1)
        // Redo, or Undo of the Separate, brings all of it once, and taking that back leaves nothing either.
        let again = try await undo(end)
        #expect(try await names() == ["Pat Quillfeather"])
        #expect(try await jobs(jon).count == 1)
        _ = try await undo(again)
        try await f.index()
        #expect(try await f.linked(to: pat.id) == ["note:\(note)"])

        let now = try #require(try await f.store.ownerGraphIdentity(id: pat.id))
        try await f.store.forgetGraphIdentity(id: pat.id, expectedRevision: now.revision, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: jon.id).isEmpty)
        #expect(try await jobs(jon).isEmpty)
        #expect(try await names().isEmpty)
    }

    /// The same name given by hand belongs to the other person, so it stays when the merge ends.
    @Test func aNameGivenByHandOutlivesTheMerge() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let pat = try await f.store.createGraphIdentity(kind: .person, displayName: "Pat Ortiz", at: f.start).identity
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        _ = try await f.store.mergeGraphIdentity(pat, into: jon, at: f.start)
        let alias = try #require(
            try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).first)
        _ = try await f.store.removeGraphAlias(alias, from: jon, at: f.start)
        _ = try await f.store.confirmGraphAlias("Pat Ortiz", for: jon, at: f.start)
        _ = try await f.store.separateGraphIdentity(pat.id, from: jon, at: f.start)
        let names = try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
        #expect(names == ["Pat Ortiz"])
    }

    /// Undo in another window can leave a newer merge open with someone else. Separate ends the one it is asked about.
    @Test func separateEndsTheMergeIntoThisRecord() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let pat = try await person("Pat Ortiz")
        let jon = try await person("Jon Rivera")
        let cameron = try await person("Cameron Park")
        _ = try await f.store.mergeGraphIdentity(pat, into: jon, at: f.start)
        let separate = try await f.store.separateGraphIdentity(pat.id, from: jon, at: f.start)
        let now = try #require(try await f.store.ownerGraphIdentity(id: pat.id))
        _ = try await f.store.mergeGraphIdentity(now, into: cameron, at: f.start)
        _ = try await f.store.undoChangeSet(id: separate, at: f.start)

        _ = try await f.store.separateGraphIdentity(pat.id, from: cameron, at: f.start)
        #expect(try await f.store.ownerGraphIdentity(id: pat.id) == now)
        #expect(try await f.store.mergedGraphIdentities(into: cameron.id).isEmpty)
        #expect(
            try await f.store.graphAliases(for: [cameron.id], scope: f.scope, time: .during(nil)).isEmpty)
    }

    /// Forgetting a company erases the copied workplace. The people can still come apart.
    @Test(arguments: [false, true]) func aMergeEndsAfterACompanyItCarriedIsForgotten(bySeparate: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let pat = try await f.store.createGraphIdentity(kind: .person, displayName: "Pat Ortiz", at: f.start).identity
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        _ = try await f.store.createWorksAt(person: pat, company: acme, start: day(0), at: f.start)
        let merge = try await f.store.mergeGraphIdentity(pat, into: jon, at: f.start)
        try await f.store.forgetGraphIdentity(id: acme.id, expectedRevision: acme.revision, at: f.start)

        func names() async throws -> [String] {
            try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
        }
        let end =
            bySeparate
            ? try await f.store.separateGraphIdentity(pat.id, from: jon, at: f.start)
            : try #require(try await f.store.undoChangeSet(id: merge, at: f.start).recordedChangeSetID)
        #expect(try await f.store.ownerGraphIdentity(id: pat.id) == pat)
        #expect(try await names().isEmpty)
        _ = try await f.store.undoChangeSet(id: end, at: f.start)
        #expect(try await f.store.mergedGraphIdentities(into: jon.id).map(\.id) == [pat.id])
        #expect(try await names() == ["Pat Ortiz"])
    }

    /// The name went on to a third record through a second merge. It is followed there too.
    @Test func erasingAPersonFollowsTheirNameThroughASecondMerge() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let other = try await person("Cameron Quillfeather")
        let jon = try await person("Jon Rivera")
        let park = try await person("Jon Park")
        let first = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        let second = try await f.store.mergeGraphIdentity(jon, into: park, at: f.start)
        for set in [second, first] { _ = try await f.store.undoChangeSet(id: set, at: f.start) }
        let now = try #require(try await f.store.ownerGraphIdentity(id: other.id))
        try await f.store.forgetGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
        #expect(try await f.leftover("Quillfeather") == nil)
        #expect(
            Set(try await f.store.ownerGraphDirectory(kind: .person).entries.map(\.displayName))
                == ["Jon Rivera", "Jon Park"])
    }

    /// A name the owner gave the survivor themselves stays, and so does one a merge still in effect brought.
    @Test func erasingAPersonKeepsTheNamesOthersHoldNow() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
        }
        let jon = try await person("Jon Rivera")
        let other = try await person("Cameron Ortiz")
        let third = try await person("Cameron Ortiz")
        let park = try await person("Jon Park")
        let set = try await f.store.mergeGraphIdentity(other, into: jon, at: f.start)
        _ = try await f.store.undoChangeSet(id: set, at: f.start)
        _ = try await f.store.confirmGraphAlias("Cameron Ortiz", for: jon, at: f.start)
        _ = try await f.store.mergeGraphIdentity(third, into: park, at: f.start)
        let carried = try #require(
            try await f.store.graphAliases(for: [park.id], scope: f.scope, time: .during(nil)).first)
        _ = try await f.store.removeGraphAlias(carried, from: park, at: f.start)

        let now = try #require(try await f.store.ownerGraphIdentity(id: other.id))
        try await f.store.forgetGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
        #expect(
            try await f.store.graphAliases(for: [jon.id], scope: f.scope, time: .during(nil)).map(\.spelling)
                == ["Cameron Ortiz"])
        _ = try await f.store.separateGraphIdentity(third.id, from: park, at: f.start)
        #expect(
            Set(try await f.store.ownerGraphDirectory(kind: .person).entries.map(\.id)) == [jon.id, third.id, park.id])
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

    /// An answer given by hand stays when the merge ends, although an earlier merge had brought the same one.
    @Test(arguments: [false, true]) func anAnswerGivenByHandOutlivesTheMerge(bySeparate: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let (people, note) = try await undoneAnswerAndMerge(f, ["Alex Kim", "Alex Jones"])
        let (kim, jones) = (people[0], people[1])
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: jones, scope: f.scope, at: f.start)

        let merge = try await f.store.mergeGraphIdentity(kim, into: jones, at: f.start)
        if bySeparate {
            _ = try await f.store.separateGraphIdentity(kim.id, from: jones, at: f.start)
        } else {
            _ = try await f.store.undoChangeSet(id: merge, at: f.start)
        }
        try await f.index()
        #expect(try await f.linked(to: jones.id) == ["note:\(note)"])
        #expect(try await f.linked(to: kim.id).isEmpty)
    }

    /// So does an answer that came with someone who is still merged.
    @Test(arguments: [false, true]) func anAnswerAnotherMergeBroughtStays(bySeparate: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let (people, note) = try await undoneAnswerAndMerge(f, ["Alex Kim", "Alex Jones", "Alex Lane"])
        let (kim, jones, lane) = (people[0], people[1], people[2])
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: lane, scope: f.scope, at: f.start)
        let standing = try await f.store.mergeGraphIdentity(lane, into: jones, at: f.start)

        let merge = try await f.store.mergeGraphIdentity(kim, into: jones, at: f.start)
        if bySeparate {
            _ = try await f.store.separateGraphIdentity(kim.id, from: jones, at: f.start)
        } else {
            _ = try await f.store.undoChangeSet(id: merge, at: f.start)
        }
        try await f.index()
        #expect(try await f.linked(to: jones.id) == ["note:\(note)"])

        // The answer still goes back with the merge that brought it.
        _ = try await f.store.undoChangeSet(id: standing, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: lane.id) == ["note:\(note)"])
        #expect(try await f.linked(to: jones.id).isEmpty)
    }

    /// People who share the name Alex, and a note that says it. The first was the answer and was merged into the second;
    /// both were undone, so the note is a question again.
    private func undoneAnswerAndMerge(_ f: GraphNameFixture, _ names: [String]) async throws
        -> (people: [GraphOwnerIdentity], note: String)
    {
        var people: [GraphOwnerIdentity] = []
        for name in names {
            let person = try await f.store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
            _ = try await f.store.confirmGraphAlias("Alex", for: person, at: f.start)
            people.append(person)
        }
        let note = try await f.store.createNote(title: "Plan", body: "Alex sent it.", at: f.start)
        try await f.index()
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        let answer = try await f.store.answerGraphInboxItem(item, with: people[0], scope: f.scope, at: f.start)
        let merge = try await f.store.mergeGraphIdentity(people[0], into: people[1], at: f.start)
        _ = try await f.store.undoChangeSet(id: merge, at: f.start)
        _ = try await f.store.undoChangeSet(id: answer, at: f.start)
        try await f.index()
        return (people, note)
    }
}
