import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphPurgeTests {
    @Test func purgeOfATargetLeavesTheReferrerOnAGhost() async throws {
        try await withIndexedStore { store, _ in
            let target = try await store.createNote(title: "Hiring Loop", at: Date())
            let referrer = try await store.createNote(title: "A", body: "see [[hiring loop]]", at: Date())
            try await store.deleteNoteNow(id: target)
            let outgoing = try await store.outgoingLinks(noteID: referrer)
            #expect(outgoing.count == 1)
            #expect(outgoing.first?.targetNoteID == nil)
            #expect(outgoing.first?.targetText == "hiring loop")
            let label = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT label FROM graph_node WHERE key = 'ghost:hiring loop'")
            }
            #expect(label == "hiring loop")
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE key = ?", ["note:\(target)"]) == 0)
        }
    }

    @Test func purgeOfASourceRemovesItsEdges() async throws {
        try await withIndexedStore { store, _ in
            let b = try await store.createNote(title: "B", at: Date())
            let a = try await store.createNote(
                title: "A", body: "---\naliases: Alpha\nmood: calm\n---\n[[B]] [[Nowhere]]", at: Date())
            #expect(try await store.backlinks(noteID: b).count == 1)
            try await store.deleteNoteNow(id: a)
            #expect(try await store.backlinks(noteID: b).isEmpty)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge") == 0)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge_evidence") == 0)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'ghost'") == 0)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM note_alias") == 0)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM note_property") == 0)
            #expect(try await store.propertyTypes().isEmpty)
        }
    }

    @Test func removeFromHistoryDropsOldEvidenceAndKeepsLiveEdges() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "B", at: try storeInstant("2026-12-01T09:00:00Z"))
            _ = try await store.createNote(title: "C", at: try storeInstant("2026-12-01T09:00:00Z"))
            let a = try await store.createNote(title: "A", body: "x", at: try storeInstant("2026-12-01T09:00:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "x [[B]]", author: .owner, at: try storeInstant("2026-12-01T10:00:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "x [[C]]", author: .owner, at: try storeInstant("2026-12-01T11:00:00Z"))
            #expect(try await edgeRows(store, source: a).count == 2)
            try await store.removeNoteHistory(id: a)
            let edges = try await edgeRows(store, source: a)
            #expect(edges.count == 1)
            #expect(edges.first?.type == "LINKS_TO")
            #expect(edges.first?.expiredAt == nil)
            #expect(try await evidenceVersions(store, source: a) == [try currentVersion(store, a)])
            #expect(try await store.outgoingLinks(noteID: a).map(\.targetText) == ["C"])
        }
    }

    @Test func thinningDropsEvidenceOfThinnedVersions() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "B", at: try storeInstant("2026-08-01T09:00:00Z"))
            _ = try await store.createNote(title: "C", at: try storeInstant("2026-08-01T09:00:00Z"))
            let a = try await store.createNote(title: "A", body: "x", at: try storeInstant("2026-08-01T10:00:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "x [[B]]", author: .owner, at: try storeInstant("2026-08-01T10:10:00Z"))
            try await store.commitNote(
                id: a, title: "A", body: "x [[C]]", author: .owner, at: try storeInstant("2026-08-01T10:20:00Z"))
            #expect(try await evidenceVersions(store, source: a).count == 2)
            try await store.thinHistory(at: try storeInstant("2026-10-30T10:20:00Z"))
            #expect(try await evidenceVersions(store, source: a) == [try currentVersion(store, a)])
            let edges = try await edgeRows(store, source: a)
            #expect(edges.count == 1)
            #expect(edges.first?.expiredAt == nil)
            let orphans = try await rowCount(
                store,
                """
                SELECT COUNT(*) FROM edge_evidence
                WHERE NOT EXISTS (SELECT 1 FROM note_version WHERE note_version.id = edge_evidence.episode_id)
                """)
            #expect(orphans == 0)
        }
    }

    @Test func graphHandlerIsRegisteredAfterTheJournalHandler() async throws {
        try await withIndexedStore { store, _ in
            let kinds = await store.derivedHandlerKinds
            // Meeting capture and Ask register theirs after these two.
            #expect(Array(kinds.prefix(2)) == ["journal", "graph"])
        }
    }
}

private func evidenceVersions(_ store: LocalStore, source: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT episode_id FROM edge_evidence
                WHERE edge_id IN (SELECT id FROM edge WHERE src_key = ?)
                ORDER BY episode_id
                """,
            arguments: ["note:\(source)"])
    }
}

private func currentVersion(_ store: LocalStore, _ note: String) async throws -> String {
    let id = try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [note])
    }
    return try #require(id)
}
