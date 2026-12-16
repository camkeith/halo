import Foundation
import GRDB

public struct VaultExportTaintRun: Encodable, Equatable, Sendable {
    public let start: Int
    public let end: Int
    public let label: String

    init(_ run: TaintRun) {
        start = run.start
        end = run.end
        label = run.label.rawValue
    }
}

public struct VaultNoteExportRow: Encodable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let body: String
    public let createdAt: String
    public let currentVersionID: String?
    public let folderID: String?
    public let dailyDate: String?
    public let template: Bool
    public let sourceID: String?
    public let sourceEntryID: String?
    public let origin: String
    public let taint: [VaultExportTaintRun]
}

public struct VaultNoteVersionExportRow: Encodable, Equatable, Sendable {
    public let id: String
    public let noteID: String
    public let createdAt: String
    public let name: String?
    public let body: String
    public let sourceID: String?
    public let provenance: String?
    public let taint: [VaultExportTaintRun]
}

extension LocalStore {
    public func vaultNoteExportPage(after id: String? = nil, limit: Int = 32) async throws -> [VaultNoteExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT n.id, n.title, n.body, n.created_at, n.current_version_id, n.folder_id, n.daily_date,
                      n.is_template, i.source_id, i.entry_id, i.clipping
                    FROM note n LEFT JOIN source_item i ON i.note_id = n.id
                    WHERE n.id > ? AND n.trashed_at IS NULL ORDER BY n.id LIMIT ?
                    """, arguments: [id ?? "", limit])
            return try rows.map { row in
                let version: String? = row["current_version_id"]
                let source: String? = row["source_id"]
                let clipping: Bool? = row["clipping"]
                let origin = clipping == true ? "clipping" : (source == nil ? "note" : "import")
                return VaultNoteExportRow(
                    id: row["id"], title: row["title"], body: row["body"], createdAt: row["created_at"],
                    currentVersionID: version, folderID: row["folder_id"], dailyDate: row["daily_date"],
                    template: row["is_template"], sourceID: source, sourceEntryID: row["entry_id"], origin: origin,
                    taint: try TaintRuns.load(db, versionID: version).map(VaultExportTaintRun.init))
            }
        }
    }

    public func vaultNoteVersionExportPage(
        after id: String? = nil, limit: Int = 32
    ) async throws -> [VaultNoteVersionExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT note_version.id, note_version.note_id, note_version.created_at,
                      i.source_id, sv.provenance
                    FROM note_version JOIN note n ON n.id = note_version.note_id
                    LEFT JOIN source_item i ON i.note_id = n.id
                    LEFT JOIN source_version sv ON sv.version_id = note_version.id
                    WHERE note_version.id > ? AND n.trashed_at IS NULL
                      AND (n.current_version_id = note_version.id OR \(NoteHistory.visibleVersionSQL))
                    ORDER BY note_version.id LIMIT ?
                    """, arguments: [id ?? "", limit])
            return try rows.map { row in
                let version: String = row["id"]
                let provenance: Data? = row["provenance"]
                return VaultNoteVersionExportRow(
                    id: version, noteID: row["note_id"], createdAt: row["created_at"],
                    name: try NoteHistory.name(db, versionID: version),
                    body: try SectionManifest.body(db, versionID: version), sourceID: row["source_id"],
                    provenance: provenance.flatMap { String(data: $0, encoding: .utf8) }
                        .flatMap { TaintLabel(rawValue: $0)?.rawValue },
                    taint: try TaintRuns.load(db, versionID: version).map(VaultExportTaintRun.init))
            }
        }
    }
}
