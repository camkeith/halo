import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct EdgeTests {
    @Test func noteReindexAndGhostAdoptionLeaveOtherProducersAlone() async throws {
        try await withIndexedStore { store, _ in
            let source = try await store.createNote(title: "A", body: "[[Later]]", at: Date())
            let target = try await store.createNote(title: "Draft", at: Date())
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO edge (id, src_key, dst_key, type, layer, recorded_at, status, author)
                        VALUES ('attendance', ?1, 'ghost:later', 'ATTENDS', 'A', '2000-01-01', 'accepted', 'owner'),
                               ('parallel', ?1, ?2, 'LINKS_TO', 'E', '2000-01-01', 'accepted', 'owner'),
                               ('external', 'person:1', 'ghost:later', 'LINKS_TO', 'A', '2000-01-01', 'accepted', 'owner'),
                               ('other', ?1, ?2, 'ATTENDS', 'A', '2000-01-01', 'accepted', 'owner')
                        """, arguments: [NoteGraph.noteKey(source), NoteGraph.noteKey(target)])
                try db.execute(
                    sql: """
                        INSERT INTO edge_evidence (id, edge_id, episode_kind, episode_id, observed_at, taint)
                        SELECT 'proof', 'attendance', 'note_version', current_version_id, created_at, 'first-party'
                        FROM note WHERE id = ?
                        """, arguments: [source])
            }
            #expect(try await store.outgoingLinks(noteID: source).map(\.type) == ["LINKS_TO"])
            #expect(try await store.backlinks(noteID: target).isEmpty)
            try await store.reindexNote(id: source)
            try await store.commitNote(id: target, title: "Later", body: "", author: .owner, at: Date())
            #expect(try await store.backlinks(noteID: target).map(\.type) == ["LINKS_TO"])
            #expect(try await store.outgoingLinks(noteID: source).map(\.targetNoteID) == [target])
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge_evidence WHERE id = 'proof'") == 1)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE key = 'ghost:later'") == 1)
            let foreign = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM edge WHERE expired_at IS NULL AND (
                            (id IN ('attendance', 'external') AND dst_key = 'ghost:later') OR
                            (id IN ('parallel', 'other') AND dst_key = ?))
                        ORDER BY id
                        """, arguments: [NoteGraph.noteKey(target)])
            }
            #expect(foreign == ["attendance", "external", "other", "parallel"])
        }
    }

    @Test func attachmentAdoptionPreservesForeignEmbedsAndGhostSources() async throws {
        try await withIndexedStore { store, _ in
            let source = try await store.createNote(title: "A", body: "![[photo.png]] [[Later]]", at: Date())
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO edge (id, src_key, dst_key, type, layer, recorded_at, status, author)
                        VALUES ('foreign', ?1, 'ghost:photo.png', 'EMBEDS', 'B', '2000-01-01', 'accepted', 'owner'),
                               ('fromGhost', 'ghost:later', ?1, 'LINKS_TO', 'A', '2000-01-01', 'accepted', 'owner')
                        """, arguments: [NoteGraph.noteKey(source)])
            }
            _ = try await store.addAttachment(
                noteID: source, name: "photo.png", contentType: "image/png",
                data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), taint: .thirdParty, at: Date())
            _ = try await store.createNote(title: "Later", at: Date())
            let links = try await store.outgoingLinks(noteID: source)
            #expect(links.first { $0.type == "EMBEDS" }?.targetIsAttachment == true)
            let stillGhost = "SELECT COUNT(*) FROM edge WHERE id = 'foreign' AND dst_key = 'ghost:photo.png'"
            #expect(try await rowCount(store, stillGhost) == 1)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'ghost'") == 2)
        }
    }

    @Test func linkAddedAndRemoved() async throws {
        try await withIndexedStore { store, _ in
            let b = try await store.createNote(title: "B", at: try storeInstant("2026-12-01T09:00:00Z"))
            let a = try await store.createNote(title: "A", body: "plain", at: try storeInstant("2026-12-01T09:00:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "plain [[B]]", author: .owner, at: try storeInstant("2026-12-01T10:00:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "plain", author: .owner, at: try storeInstant("2026-12-01T11:00:00Z"))
            let edges = try await edgeRows(store, source: a)
            #expect(edges.count == 1)
            #expect(edges.first?.destination == "note:\(b)")
            #expect(edges.first?.type == "LINKS_TO")
            #expect(edges.first?.recordedAt == "2026-12-01T10:00:00Z")
            #expect(edges.first?.expiredAt == "2026-12-01T11:00:00Z")
            #expect(try await store.outgoingLinks(noteID: a).isEmpty)
            #expect(try await store.backlinks(noteID: b).isEmpty)
        }
    }

    @Test func ghostBecomesANote() async throws {
        try await withIndexedStore { store, _ in
            let a = try await store.createNote(title: "A", body: "See [[Hiring loop]]", at: Date())
            let ghosts = try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE key = 'ghost:hiring loop'")
            #expect(ghosts == 1)
            let outgoing = try await store.outgoingLinks(noteID: a)
            #expect(outgoing.count == 1)
            #expect(outgoing.first?.targetNoteID == nil)
            #expect(outgoing.first?.targetText == "Hiring loop")

            let hiring = try await store.createNote(title: "Hiring loop", at: Date().addingTimeInterval(1))
            let after = try await store.outgoingLinks(noteID: a)
            #expect(after.map(\.targetNoteID) == [hiring])
            #expect(after.first?.title == "Hiring loop")
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'ghost'") == 0)
            #expect(try await store.backlinks(noteID: hiring).map(\.sourceNoteID) == [a])
        }
    }

    @Test func renamingANoteToAGhostTitleAdoptsTheGhost() async throws {
        try await withIndexedStore { store, _ in
            let a = try await store.createNote(title: "A", body: "[[Later]]", at: Date())
            let other = try await store.createNote(title: "Draft", at: Date())
            try await store.commitNote(id: other, title: "Later", body: "", author: .owner, at: Date())
            #expect(try await store.outgoingLinks(noteID: a).map(\.targetNoteID) == [other])
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'ghost'") == 0)
        }
    }

    @Test func undoKeepsLinksTrue() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "B", at: try storeInstant("2026-12-01T09:00:00Z"))
            let a = try await store.createNote(title: "A", body: "x", at: try storeInstant("2026-12-01T09:00:00Z"))
            let added = try await store.commitNote(
                id: a, title: "A", body: "x [[B]]", author: .owner, at: try storeInstant("2026-12-01T10:00:00Z"))
            _ = try await store.undoChangeSet(id: added, at: try storeInstant("2026-12-01T10:30:00Z"))
            let edges = try await edgeRows(store, source: a)
            #expect(edges.count == 1)
            #expect(edges.first?.expiredAt == "2026-12-01T10:30:00Z")
            #expect(try await store.outgoingLinks(noteID: a).isEmpty)
        }
    }

    @Test func asOfLinks() async throws {
        try await withIndexedStore { store, _ in
            let plan = try await store.createNote(title: "Q1 plan", at: try storeInstant("2026-12-01T08:00:00Z"))
            let c = try await store.createNote(title: "C", body: "Ask", at: try storeInstant("2026-12-01T08:00:00Z"))
            try await store.commitNote(
                id: c, title: "C", body: "Ask [[Q1 plan]] owners", author: .owner,
                at: try storeInstant("2026-12-01T12:00:00Z"))
            #expect(try await store.backlinks(noteID: plan, asOf: try storeInstant("2026-12-01T11:00:00Z")).isEmpty)
            let now = try await store.backlinks(noteID: plan, asOf: try storeInstant("2026-12-01T12:00:00Z"))
            #expect(now.map(\.sourceNoteID) == [c])
            #expect(now.first?.title == "C")
            #expect(now.first?.spanStart == 4)
            #expect(now.first?.spanEnd == 15)
            let before = try await store.outgoingLinks(noteID: c, asOf: try storeInstant("2026-12-01T09:00:00Z"))
            #expect(before.isEmpty)
        }
    }

    @Test func propertyAndEmbedEdges() async throws {
        try await withIndexedStore { store, _ in
            let robert = try await store.createNote(title: "Robert", at: Date())
            let chart = try await store.createNote(title: "Chart", at: Date())
            let note = try await store.createNote(
                title: "Plan", body: "---\nowner: [[Robert]]\n---\n![[Chart]]", at: Date())
            let rows = try await store.outgoingLinks(noteID: note)
            #expect(Set(rows.map(\.type)) == ["PROPERTY:owner", "EMBEDS"])
            #expect(rows.first { $0.type == "PROPERTY:owner" }?.targetNoteID == robert)
            #expect(rows.first { $0.type == "EMBEDS" }?.targetNoteID == chart)
        }
    }

    @Test func twoOccurrencesShareOneEdgeWithTwoEvidenceRows() async throws {
        try await withIndexedStore { store, _ in
            let b = try await store.createNote(title: "B", at: Date())
            let a = try await store.createNote(title: "A", body: "[[B]] and [[b#Top]]", at: Date())
            #expect(try await edgeRows(store, source: a).count == 1)
            let evidence = try await rowCount(
                store, "SELECT COUNT(*) FROM edge_evidence WHERE edge_id IN (SELECT id FROM edge WHERE src_key = ?)",
                ["note:\(a)"])
            #expect(evidence == 2)
            let backlinks = try await store.backlinks(noteID: b)
            #expect(backlinks.map(\.spanStart) == [0, 10])
            #expect(backlinks.map(\.anchor) == [nil, "Top"])
        }
    }

    @Test func thirdPartySpanTaintsItsEvidence() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "B", at: Date())
            _ = try await store.createNote(title: "C", at: Date())
            let body = "mine [[B]] pasted [[C]]"
            let pasted = (body as NSString).range(of: "pasted [[C]]")
            let a = try await store.createNote(
                title: "A", body: body,
                runs: [TaintRun(start: pasted.location, end: NSMaxRange(pasted), label: .thirdParty)], at: Date())
            let labels = try await store.withDatabase { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT edge.dst_text AS target, edge_evidence.taint AS taint FROM edge_evidence
                        JOIN edge ON edge.id = edge_evidence.edge_id WHERE edge.src_key = ? ORDER BY span_start
                        """,
                    arguments: ["note:\(a)"]
                ).map { row -> String in
                    let target: String = row["target"]
                    let taint: String = row["taint"]
                    return "\(target)=\(taint)"
                }
            }
            #expect(labels == ["B=first-party", "C=third-party"])
        }
    }

    @Test func spanTaintLabels() {
        let runs = [TaintRun(start: 5, end: 10, label: .thirdParty)]
        #expect(NoteGraph.taint(start: 0, end: 5, runs: runs) == .firstParty)
        #expect(NoteGraph.taint(start: 5, end: 10, runs: runs) == .thirdParty)
        #expect(NoteGraph.taint(start: 3, end: 8, runs: runs) == .mixed)
        #expect(NoteGraph.taint(start: 2, end: 2, runs: runs) == .firstParty)
    }

    @Test func resolutionPrefersTitleThenAliasThenOldest() async throws {
        try await withIndexedStore { store, _ in
            let aliasHolder = try await store.createNote(
                title: "Robert Chen", body: "---\naliases: Bob\n---\n", at: try storeInstant("2026-12-01T08:00:00Z"))
            let a = try await store.createNote(
                title: "A", body: "[[Bob]]", at: try storeInstant("2026-12-01T08:01:00Z"))
            #expect(try await store.outgoingLinks(noteID: a).map(\.targetNoteID) == [aliasHolder])
            let titled = try await store.createNote(title: "Bob", at: try storeInstant("2026-12-01T08:02:00Z"))
            // A live title beats another note's alias at the next body write.
            try await store.commitNote(
                id: a, title: "A", body: "[[Bob]] ", author: .owner, at: try storeInstant("2026-12-01T08:03:00Z"))
            #expect(try await store.outgoingLinks(noteID: a).map(\.targetNoteID) == [titled])
        }
    }
}

struct EdgeRow: Equatable {
    var destination: String?
    var type: String
    var recordedAt: String
    var expiredAt: String?
}

func edgeRows(_ store: LocalStore, source: String) async throws -> [EdgeRow] {
    try await store.withDatabase { db in
        try Row.fetchAll(
            db,
            sql: "SELECT dst_key, type, recorded_at, expired_at FROM edge WHERE src_key = ? ORDER BY recorded_at, id",
            arguments: ["note:\(source)"]
        ).map { row in
            EdgeRow(
                destination: row["dst_key"], type: row["type"], recordedAt: row["recorded_at"],
                expiredAt: row["expired_at"])
        }
    }
}
