import Foundation
import GRDB
import HaloCore

/// One reviewed entry. IDs come from the live review, never from imported front matter.
public struct VaultImportNote: Sendable {
    public struct Occurrence: Sendable {
        let targetRange: NSRange
        let targetNoteID: String?

        let targetAttachmentID: UUID?

        public init(targetRange: NSRange, targetNoteID: String?, targetAttachmentID: UUID? = nil) {
            self.targetRange = targetRange
            self.targetNoteID = targetNoteID
            self.targetAttachmentID = targetAttachmentID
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

    /// The review reports target subranges. Graph evidence spans the entire link. Both lists are in source order, and
    /// a target belongs to the innermost link around it, so a linked image binds its picture and its destination.
    fileprivate func bind(_ links: [IndexedLink]) throws -> [(IndexedLink, Occurrence?)] {
        var targets = [Occurrence?](repeating: nil, count: links.count)
        var open: [Int] = []
        var next = 0
        for occurrence in occurrences {
            let range = occurrence.targetRange
            while next < links.count, links[next].start <= range.location {
                open.append(next)
                next += 1
            }
            while let last = open.last, links[last].end < NSMaxRange(range) { open.removeLast() }
            guard range.length > 0, let host = open.popLast(), links[host].start <= range.location,
                occurrence.targetAttachmentID == nil
                    || (occurrence.targetNoteID == nil && !links[host].targetKey.isEmpty)
            else { throw StoreError.conflict }
            targets[host] = occurrence
        }
        return Array(zip(links, targets))
    }

    fileprivate func insert(
        _ db: Database, input: NoteIndexInput, decisions: [(IndexedLink, Occurrence?)], files: [VaultImportFile],
        missing: Set<String>, stamp: String
    )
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
        for file in files {
            try file.insert(db, noteID: noteID, isNew: missing.contains(file.id), stamp: stamp)
        }
        for (ordinal, decision) in decisions.enumerated() {
            let (link, occurrence) = decision
            let target = occurrence?.targetNoteID
            let committed = try String.fetchOne(
                db, sql: "SELECT note_id FROM source_item WHERE source_id = ? AND note_id = ?",
                arguments: [sourceID, target])
            try db.execute(
                sql: """
                    INSERT INTO source_occurrence (
                        version_id, ordinal, utf16_start, utf16_length, syntax, pending_note_id, target_note_id, target_attachment_id
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    version, ordinal, link.start, link.end - link.start, link.edgeType,
                    committed == nil ? target : nil, committed, occurrence?.targetAttachmentID?.uuidString.lowercased(),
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
    public private(set) var displayLabel: String = "Markdown"
}

extension LocalStore {
    public func vaultImportTitleKeys() async throws -> Set<String> {
        try await exclusive {
            try await self.read { db in
                try String.fetchSet(
                    db, sql: "SELECT title_key FROM note WHERE trashed_at IS NULL AND title_key IS NOT NULL")
            }
        }
    }

    /// Begin once for a newly reviewed batch. Live retries only submit entries.
    public func beginVaultImport(sourceID: String, displayLabel: String = "Markdown", at time: Date) async throws {
        try await exclusive {
            try Task.checkCancellation()
            try await self.writeNote { db in
                try db.execute(
                    sql: """
                        INSERT INTO source (id, kind, display_label, created_at, status)
                        VALUES (?, 'markdown', ?, ?, 'importing')
                        """, arguments: [sourceID, displayLabel, StoreTime.string(from: time)])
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
                        SELECT id, status, display_label,
                          (SELECT count(*) FROM source_item WHERE source_id = source.id) AS notes,
                          (SELECT count(*) FROM source_asset WHERE source_id = source.id) AS assets
                        FROM source ORDER BY created_at, id
                        """
                ).map { row in
                    VaultImportStatus(
                        sourceID: row["id"], complete: row["status"] as String == "complete",
                        noteCount: row["notes"], assetCount: row["assets"], displayLabel: row["display_label"])
                }
            }
        }
    }

    #if DEBUG
        @TaskLocal static var vaultNoteTransactionProbe: (@Sendable (Database) throws -> Void)?
    #endif

    /// One cancellation boundary per entry. A retry with the same review skips committed members.
    public func importVaultNote(
        _ note: VaultImportNote, attachments: [VaultImportAttachment] = [], at time: Date,
        canPublish: @Sendable () -> Bool = { true }, waitForWork: @Sendable () async throws -> Void = {}
    ) async throws {
        let linked = Set(note.occurrences.compactMap { $0.targetAttachmentID })
        let ids = Set(attachments.map { $0.id })
        guard ids.count == attachments.count, linked.isSubset(of: ids) else { throw StoreError.conflict }
        var staged: [VaultImportFile] = []
        defer {
            for file in staged { discardVaultStage(file.prepared.stage, directory: file.prepared.directory) }
        }
        for attachment in attachments {
            guard Self.attachmentContentTypes.contains(attachment.contentType) else { throw StoreError.attachmentType }
            guard attachment.bytes.count <= Self.vaultImportAssetByteLimit else { throw StoreError.attachmentTooLarge }
            guard Self.attachmentName(attachment.name) == attachment.name, !TitleKey.make(attachment.name).isEmpty
            else { throw StoreError.invalidPath }
            let prepared = try await prepareVaultFile(
                attachment.bytes, id: attachment.id.uuidString.lowercased(), waitForWork: waitForWork)
            staged.append(
                VaultImportFile(input: attachment, prepared: prepared, sidecar: !linked.contains(attachment.id)))
        }
        let files = staged
        try await waitForWork()
        guard let indexer = noteIndexer else { throw StoreError.invalidJournal }
        let session = vaultExportSession
        let (versions, singlePredecessor): ([String: String], (title: String, body: String)?) =
            try await readForNotesWrite { db in
                let versions = try note.pendingLinkVersions(db)
                // Keep large sets of predecessor bodies out of the snapshot.
                guard versions.count == 1, let (id, version) = versions.first else { return (versions, nil) }
                return (versions, try Self.pendingLinkText(db, id: id, version: version))
            }
        let input = try await Self.indexVaultNote(title: note.title, body: note.body, using: indexer)
        let decisions = try note.bind(input.links)
        var preparedLinks: [(id: String, version: String, links: [IndexedLink])] = []
        for (id, version) in versions.sorted(by: { $0.key < $1.key }) {
            try await waitForWork()
            let reference: (title: String, body: String)?
            if let singlePredecessor {
                reference = singlePredecessor
            } else {
                reference = try await read { db in try Self.pendingLinkText(db, id: id, version: version) }
            }
            guard let reference else { throw StoreError.conflict }
            let parsed = try await Self.indexVaultNote(title: reference.title, body: reference.body, using: indexer)
            preparedLinks.append((id, version, parsed.links))
        }
        let stamp = StoreTime.string(from: time)
        try await waitForWork()
        try await vaultPublication {
            guard self.vaultExportSession == session else { throw StoreError.notOpen }
            try Task.checkCancellation()
            guard files.allSatisfy({ self.vaultAssetStages.contains($0.prepared.stage) }) else {
                throw StoreError.notOpen
            }
            #if DEBUG
                self.vaultPublicationPhase = "preflight"
                defer { self.vaultPublicationPhase = nil }
            #endif
            let needed = try await self.readForNotesWrite { db in try note.missingFiles(db, files: files) }
            guard let missing = needed else { return }
            do {
                #if DEBUG
                    self.vaultPublicationPhase = "fileLease"
                #endif
                let lease = missing.isEmpty ? nil : try await self.attachmentPublicationLease()
                defer { lease.map(AskAttachmentCleanup.release) }
                if let lease {
                    try self.ensureAttachmentsDirectory()
                    #if DEBUG
                        self.vaultPublicationPhase = "fileSync"
                    #endif
                    try await Self.syncVaultPublication {
                        try AskAttachmentCleanup.writeBatch(
                            parent: lease, completeProtection: Self.canApplyClassAOnDirectory, beforeSync: { _ in }
                        ) { directory in
                            for file in files where missing.contains(file.id) {
                                try file.prepared.publish(id: file.id, to: directory)
                            }
                        }
                    }
                }
                #if DEBUG
                    self.vaultPublicationPhase = "publicationAdmission"
                #endif
                try await self.admitVaultDatabaseWrite(waiting: waitForWork, allowed: canPublish)
                #if DEBUG
                    self.vaultPublicationPhase = "databaseWrite"
                #endif
                #if DEBUG
                    let transactionProbe = Self.vaultNoteTransactionProbe
                #endif
                try await self.writeNote { [preparedLinks] db in
                    #if DEBUG
                        try transactionProbe?(db)
                    #endif
                    guard try note.missingFiles(db, files: files) == missing,
                        try note.pendingLinkVersions(db) == versions
                    else { throw StoreError.conflict }
                    try note.insert(
                        db, input: input, decisions: decisions, files: files, missing: missing, stamp: stamp)
                    try db.execute(
                        sql: """
                            UPDATE source_occurrence SET target_note_id = ?, pending_note_id = NULL
                            WHERE pending_note_id = ? AND EXISTS (
                                SELECT 1 FROM source_version v JOIN source_item i ON i.note_id = v.note_id
                                WHERE v.version_id = source_occurrence.version_id AND i.source_id = ?
                            )
                            """, arguments: [note.noteID, note.noteID, note.sourceID])
                    for prepared in preparedLinks {
                        try NoteGraph.writeEdges(
                            db, noteID: prepared.id, links: prepared.links, versionID: prepared.version,
                            instant: stamp, author: "system")
                    }
                }
            } catch {
                #if DEBUG
                    self.vaultPublicationPhase = "cleanup"
                #endif
                if !missing.isEmpty { await self.sweepFailedVaultPublication() }
                throw error
            }
        }
    }

    @concurrent private nonisolated static func indexVaultNote(
        title: String, body: String, using indexer: any NoteIndexing
    ) async throws -> NoteIndexInput {
        try Task.checkCancellation()
        return indexer.index(title: title, body: body)
    }

    private nonisolated static func pendingLinkText(
        _ db: Database, id: String, version: String
    ) throws -> (title: String, body: String)? {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT title, body FROM note WHERE id = ? AND current_version_id = ?",
                arguments: [id, version])
        else { return nil }
        let title: String? = row["title"]
        return (title ?? "", row["body"])
    }
}

public struct VaultImportAttachment: Sendable {
    public let id: UUID
    public let name: String
    public let contentType: String
    public let bytes: Data

    public init(id: UUID, name: String, contentType: String, bytes: Data) {
        self.id = id
        self.name = name
        self.contentType = contentType.lowercased()
        self.bytes = bytes
    }
}

private struct VaultImportFile: Sendable {
    let input: VaultImportAttachment
    let prepared: LocalStore.PreparedVaultFile
    let sidecar: Bool
    var id: String { input.id.uuidString.lowercased() }

    func insert(_ db: Database, noteID: String, isNew: Bool, stamp: String) throws {
        if isNew {
            try db.execute(
                sql: """
                    INSERT INTO attachment (
                      id, note_id, name, name_key, content_type, byte_count, sha256, file_key, relative_path,
                      taint, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    id, noteID, input.name, TitleKey.make(input.name), input.contentType, input.bytes.count,
                    prepared.digest, prepared.key, "Attachments/\(id)", TaintLabel.thirdParty.rawValue, stamp,
                ])
        }
        try db.execute(
            sql: "INSERT INTO source_attachment (note_id, attachment_id, sidecar) VALUES (?, ?, ?)",
            arguments: [noteID, id, sidecar])
    }
}

extension VaultImportNote {
    fileprivate func pendingLinkVersions(_ db: Database) throws -> [String: String] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT DISTINCT n.id, o.version_id
                FROM source_occurrence o
                JOIN source_version v ON v.version_id = o.version_id
                JOIN note n ON n.id = v.note_id AND n.current_version_id = o.version_id
                JOIN source_item i ON i.note_id = n.id
                WHERE o.pending_note_id = ? AND i.source_id = ?
                """,
            arguments: [noteID, sourceID])
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"], $0["version_id"]) })
    }

    /// nil is an exact retry. Check once before publication and again under the SQL writer.
    fileprivate func missingFiles(_ db: Database, files: [VaultImportFile]) throws -> Set<String>? {
        guard
            try String.fetchOne(db, sql: "SELECT status FROM source WHERE id = ?", arguments: [sourceID]) == "importing"
        else { throw StoreError.conflict }
        let existing = try String.fetchOne(
            db, sql: "SELECT note_id FROM source_item WHERE source_id = ? AND entry_id = ?",
            arguments: [sourceID, entryID])
        if let existing {
            guard existing == noteID,
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM source_attachment WHERE note_id = ?", arguments: [noteID])
                    == files.count
            else { throw StoreError.conflict }
        }
        var missing = Set<String>()
        for file in files {
            if let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT a.name, a.content_type, a.byte_count, a.sha256, a.taint,
                      EXISTS (SELECT 1 FROM source_attachment s JOIN source_item i ON i.note_id = s.note_id
                        WHERE s.attachment_id = a.id AND i.source_id = ? AND (? IS NULL OR (s.note_id = ? AND s.sidecar = ?))) AS matches
                    FROM attachment a WHERE a.id = ?
                    """, arguments: [sourceID, existing, noteID, file.sidecar, file.id])
            {
                guard row["matches"] as Bool,
                    (row["name"] as String).utf8.elementsEqual(file.input.name.utf8),
                    row["content_type"] as String == file.input.contentType,
                    row["byte_count"] as Int == file.input.bytes.count,
                    row["sha256"] as String == file.prepared.digest,
                    row["taint"] as String == TaintLabel.thirdParty.rawValue
                else { throw StoreError.conflict }
            } else {
                guard existing == nil,
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS (SELECT 1 FROM source_asset WHERE id = ?) OR EXISTS (SELECT 1 FROM attachment WHERE name_key = ?)
                            """, arguments: [file.id, TitleKey.make(file.input.name)]) == false
                else { throw StoreError.conflict }
                missing.insert(file.id)
            }
        }
        return existing == nil ? missing : nil
    }
}
