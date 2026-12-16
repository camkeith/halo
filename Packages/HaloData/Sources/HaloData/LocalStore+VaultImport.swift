import Foundation
import GRDB
import HaloCore

/// One reviewed entry. IDs come from the live review, never from imported front matter.
public struct VaultImportNote: Sendable {
    public struct Occurrence: Sendable {
        let targetRange: NSRange
        let targetNoteID: String?

        public init(targetRange: NSRange, targetNoteID: String?) {
            self.targetRange = targetRange
            self.targetNoteID = targetNoteID
        }
    }

    let sourceID: String
    let entryID: String
    let noteID: String
    let title: String
    let body: String
    let folders: [String]
    let clipping: Bool
    let trustedText: Bool
    let occurrences: [Occurrence]

    public init(
        sourceID: String, entryID: String, noteID: String, title: String, body: String, folders: [String],
        clipping: Bool, trustedText: Bool = false, occurrences: [Occurrence]
    ) {
        self.sourceID = sourceID
        self.entryID = entryID
        self.noteID = noteID
        self.title = title
        self.body = body
        self.folders = folders
        self.clipping = clipping
        self.trustedText = trustedText
        self.occurrences = occurrences
    }

    static func isClipping(_ db: Database, noteID: String) throws -> Bool {
        guard try db.tableExists("source_item") else { return false }
        return try Bool.fetchOne(db, sql: "SELECT clipping FROM source_item WHERE note_id = ?", arguments: [noteID])
            == true
    }

    /// A nil map is a native version. An empty map is an imported version without live targets.
    static func targets(_ db: Database, versionID: String?) throws -> [NSRange: String]? {
        guard let versionID, try db.tableExists("source_version"),
            try String.fetchOne(
                db, sql: "SELECT note_id FROM source_version WHERE version_id = ?", arguments: [versionID]) != nil
        else { return nil }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT utf16_start, utf16_length, target_note_id FROM source_occurrence
                WHERE version_id = ? AND target_note_id IS NOT NULL
                """, arguments: [versionID])
        var targets: [NSRange: String] = [:]
        for row in rows {
            let range = NSRange(location: row["utf16_start"], length: row["utf16_length"])
            targets[range] = row["target_note_id"]
        }
        return targets
    }

    /// The review reports target subranges. Graph evidence spans the entire link.
    fileprivate func bind(_ links: [IndexedLink]) throws -> [(IndexedLink, String?)] {
        var remaining = occurrences[...]
        var result: [(IndexedLink, String?)] = []
        for link in links {
            var target: String?
            if let next = remaining.first, next.targetRange.location < link.end {
                guard next.targetRange.location >= link.start, next.targetRange.length > 0,
                    NSMaxRange(next.targetRange) <= link.end
                else { throw StoreError.conflict }
                target = next.targetNoteID
                remaining.removeFirst()
            }
            result.append((link, target))
        }
        guard remaining.isEmpty else { throw StoreError.conflict }
        return result
    }

    fileprivate func insert(_ db: Database, input: NoteIndexInput, decisions: [(IndexedLink, String?)], stamp: String)
        throws
    {
        let folderID = try Folders.resolveImportPath(db, components: folders, createdAt: stamp)
        let provenance: TaintLabel = trustedText && !clipping ? .firstParty : .thirdParty
        let runs =
            body.isEmpty || provenance == .firstParty
            ? [] : [TaintRun(start: 0, end: body.utf16.count, label: provenance)]
        _ = try ChangeJournal.createNote(
            db, title: title, body: body, createdAt: stamp, runs: runs, folderID: folderID, indexedAt: stamp,
            noteID: noteID)
        try db.execute(
            sql: "INSERT INTO source_item (source_id, note_id, entry_id, clipping) VALUES (?, ?, ?, ?)",
            arguments: [sourceID, noteID, entryID, clipping])
        guard
            let version = try String.fetchOne(
                db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        try db.execute(
            sql: "INSERT INTO source_version (version_id, note_id, provenance) VALUES (?, ?, ?)",
            arguments: [version, noteID, Data(provenance.rawValue.utf8)])
        for (ordinal, decision) in decisions.enumerated() {
            let (link, target) = decision
            let committed = try String.fetchOne(
                db, sql: "SELECT note_id FROM source_item WHERE source_id = ? AND note_id = ?",
                arguments: [sourceID, target])
            try db.execute(
                sql: """
                    INSERT INTO source_occurrence (
                        version_id, ordinal, utf16_start, utf16_length, syntax, pending_note_id, target_note_id
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    version, ordinal, link.start, link.end - link.start, link.edgeType,
                    committed == nil ? target : nil, committed,
                ])
        }
        try NoteGraph.write(db, noteID: noteID, input: input, author: ChangeAuthor.owner.rawValue)
    }
}

public struct VaultImportStatus: Sendable, Equatable {
    public let sourceID: String
    public let complete: Bool
    public let noteCount: Int
    public let assetCount: Int
}

extension LocalStore {
    /// Begin once for a newly reviewed batch. Live retries only submit entries.
    public func beginVaultImport(sourceID: String, at time: Date) async throws {
        try await exclusive {
            try Task.checkCancellation()
            try await self.writeNote { db in
                try db.execute(
                    sql: """
                        INSERT INTO source (id, kind, display_label, created_at, status)
                        VALUES (?, 'markdown', 'Markdown', ?, 'importing')
                        """, arguments: [sourceID, StoreTime.string(from: time)])
            }
        }
    }

    public func finishVaultImport(sourceID: String) async throws {
        try await exclusive {
            try Task.checkCancellation()
            try await self.writeNote { db in
                try db.execute(
                    sql: "UPDATE source SET status = 'complete' WHERE id = ? AND status = 'importing'",
                    arguments: [sourceID])
                guard db.changesCount == 1 else { throw StoreError.conflict }
            }
        }
    }

    /// At launch, before any new review, incomplete rows are interrupted imports.
    /// Show committed counts only. No live review or directory access survives relaunch.
    public func vaultImportStatuses() async throws -> [VaultImportStatus] {
        try await exclusive {
            try await self.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, status,
                          (SELECT count(*) FROM source_item WHERE source_id = source.id) AS notes,
                          (SELECT count(*) FROM source_asset WHERE source_id = source.id) AS assets
                        FROM source ORDER BY created_at, id
                        """
                ).map { row in
                    VaultImportStatus(
                        sourceID: row["id"], complete: row["status"] as String == "complete",
                        noteCount: row["notes"], assetCount: row["assets"])
                }
            }
        }
    }

    /// One cancellation boundary per entry. A retry with the same review skips committed members.
    public func importVaultNote(_ note: VaultImportNote, at time: Date) async throws {
        try await exclusive {
            guard let indexer = self.noteIndexer else { throw StoreError.invalidJournal }
            try await self.requireNotesWriteAccess()
            try Task.checkCancellation()
            let waiting = try await self.read { db -> [(String, String)] in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT n.id, o.version_id FROM source_occurrence o
                        JOIN note n ON n.current_version_id = o.version_id
                        JOIN source_item i ON i.note_id = n.id
                        WHERE i.source_id = ? AND o.pending_note_id = ?
                        """, arguments: [note.sourceID, note.noteID]
                ).map { ($0["id"], $0["version_id"]) }
            }
            let input = indexer.index(title: note.title, body: note.body)
            let decisions = try note.bind(input.links)
            var inputs: [(String, String, [IndexedLink])] = []
            for (id, version) in waiting {
                try Task.checkCancellation()
                guard let current = try await self.currentIndexInput(noteID: id) else { throw StoreError.conflict }
                inputs.append((id, version, current.links))
            }
            let stamp = StoreTime.string(from: time)
            try Task.checkCancellation()
            try await self.writeNote { [inputs] db in
                guard
                    try String.fetchOne(
                        db, sql: "SELECT status FROM source WHERE id = ?", arguments: [note.sourceID]) == "importing"
                else { throw StoreError.conflict }
                if let existing = try String.fetchOne(
                    db, sql: "SELECT note_id FROM source_item WHERE source_id = ? AND entry_id = ?",
                    arguments: [note.sourceID, note.entryID])
                {
                    guard existing == note.noteID else { throw StoreError.conflict }
                    return
                }
                try note.insert(db, input: input, decisions: decisions, stamp: stamp)
                try db.execute(
                    sql: """
                        UPDATE source_occurrence SET target_note_id = ?, pending_note_id = NULL
                        WHERE pending_note_id = ? AND version_id IN (
                            SELECT v.version_id FROM source_version v JOIN source_item i ON i.note_id = v.note_id
                            WHERE i.source_id = ?
                        )
                        """, arguments: [note.noteID, note.noteID, note.sourceID])
                for (id, version, links) in inputs {
                    guard
                        try String.fetchOne(
                            db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id]) == version
                    else { throw StoreError.conflict }
                    try NoteGraph.writeEdges(
                        db, noteID: id, links: links, versionID: version, instant: stamp, author: "system")
                }
            }
        }
    }
}
