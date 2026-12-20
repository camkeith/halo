import CryptoKit
import Foundation
import GRDB
import HaloCore

/// A decrypted attachment, held in memory only (add-notes-editor D12).
public struct AttachmentContent: Sendable, Equatable {
    public var name: String
    public var contentType: String
    public var data: Data
}

/// Images and PDFs in notes (add-notes-editor D12). Each file is one AES-256-GCM sealed box under
/// `Attachments/<id>` with a random key held in its `attachment` row, written to `Staging/` and renamed in place,
/// mode 0600, Class A when the Mac allows it, and backed up (not excluded). A row goes with its note's purge, or
/// once no live embed and no remaining version references it; its file is unlinked after the commit and the
/// TRUNCATE checkpoint.
extension LocalStore {
    /// 100 MB, as Finder counts.
    public static let attachmentByteLimit = 100_000_000

    /// PNG, JPEG, HEIC, GIF, WebP, TIFF and PDF.
    public static let attachmentContentTypes: Set<String> = [
        "image/png", "image/jpeg", "image/heic", "image/gif", "image/webp", "image/tiff", "application/pdf",
    ]

    /// Encrypts and stores `data` for the note and returns the name to embed (`![[name]]`): `name` with the
    /// characters a wikilink cannot hold replaced, made unique library-wide under `TitleKey` with " 2", " 3" before
    /// the extension. Throws `attachmentType` for another content type and `attachmentTooLarge` over 100 MB, before
    /// anything is written.
    @discardableResult
    public func addAttachment(
        noteID: String, name: String, contentType: String, data: Data, taint: TaintLabel, at time: Date
    ) async throws -> String {
        let type = contentType.lowercased()
        guard Self.attachmentContentTypes.contains(type) else { throw StoreError.attachmentType }
        guard data.count <= Self.attachmentByteLimit else { throw StoreError.attachmentTooLarge }
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            try await self.requireNotesWriteAccess()
            let id = Self.newID()
            var keyData = try randomBytes(32)
            defer { keyData.resetBytes(in: 0..<keyData.count) }
            let sealed = try Self.sealAttachment(data, id: id, key: keyData)
            let lease = try await self.attachmentPublicationLease()
            defer { AskAttachmentCleanup.release(lease) }
            let staging = try self.fileURL("Staging/\(id).haloattach")
            try self.ensureAttachmentsDirectory()
            try self.writePrivate(sealed, to: staging)
            let relative = "Attachments/\(id)"
            let destination = try self.fileURL(relative)
            do {
                try self.fileManager.moveItem(at: staging, to: destination)
            } catch {
                try? self.fileManager.removeItem(at: staging)
                throw StoreError.fileSystem
            }
            try self.protect(destination, complete: Self.canApplyClassA, excludeBackup: false)
            try self.setMode(0o600, at: destination)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let wanted = Self.attachmentName(name)
            let key = keyData
            let count = data.count
            do {
                let stored = try await self.writeNote { db -> String in
                    guard
                        try Bool.fetchOne(
                            db, sql: "SELECT EXISTS (SELECT 1 FROM note WHERE id = ?)", arguments: [noteID]) == true
                    else { throw StoreError.invalidJournal }
                    let stored = try Self.uniqueAttachmentName(db, wanted)
                    let nameKey = TitleKey.make(stored)
                    try db.execute(
                        sql: """
                            INSERT INTO attachment (
                              id, note_id, name, name_key, content_type, byte_count, sha256, file_key, relative_path,
                              taint, created_at
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """,
                        arguments: [
                            id, noteID, stored, nameKey, type, count, digest, key, relative, taint.rawValue, stamp,
                        ])
                    try NoteGraph.adoptAttachment(db, id: id, nameKey: nameKey, at: stamp)
                    return stored
                }
                let kind = type == "application/pdf" ? "pdf" : "image"
                HaloLog.store.notice(
                    "attachment added kind=\(kind, privacy: .public) bytes=\(Self.byteBucket(count), privacy: .public)")
                return stored
            } catch {
                try? self.removeRelative(relative)
                throw error
            }
        }
    }

    /// The attachment with this name (under `TitleKey`), decrypted into memory, or nil when there is none.
    public func attachmentData(name: String) async throws -> AttachmentContent? {
        try await exclusive {
            let row = try await self.read { db -> (id: String, name: String, type: String, key: Data, path: String)? in
                guard
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT id, name, content_type, file_key, relative_path FROM attachment WHERE name_key = ?
                            """,
                        arguments: [TitleKey.make(name)])
                else { return nil }
                return (row["id"], row["name"], row["content_type"], row["file_key"], row["relative_path"])
            }
            guard var row else { return nil }
            defer { row.key.resetBytes(in: 0..<row.key.count) }
            let sealed: Data
            do {
                sealed = try Data(contentsOf: try self.fileURL(row.path))
            } catch {
                throw StoreError.fileSystem
            }
            do {
                let data = try Self.openAttachment(sealed, id: row.id, key: row.key)
                return AttachmentContent(name: row.name, contentType: row.type, data: data)
            } catch {
                throw StoreError.fileSystem
            }
        }
    }

    /// Discards a failed paste's attachment only if no current or historical embed uses it.
    public func discardUnreferencedAttachment(noteID: String, name: String) async throws {
        let key = TitleKey.make(name)
        try await exclusive {
            try await self.write { db in
                if let id = try String.fetchOne(
                    db, sql: "SELECT id FROM attachment WHERE note_id = ? AND name_key = ?", arguments: [noteID, key]),
                    try NoteGraph.hasSidecar(db, id: id)
                {
                    return
                }
                try db.execute(
                    sql: """
                        DELETE FROM attachment WHERE note_id = ? AND name_key = ?
                          AND NOT EXISTS (SELECT 1 FROM edge WHERE dst_key = 'attachment:' || attachment.id)
                        """,
                    arguments: [noteID, key])
            }
            try await self.sweepAttachmentFiles()
        }
    }

    /// Unlinks every note or source asset file under `Attachments/` that no row names, after a full TRUNCATE checkpoint so
    /// a deleted row's key is not left in a freed page or the WAL. Does nothing, and checkpoints nothing, when none is
    /// left. Only a lowercase UUID with no extension is a candidate. Ask's chat files
    /// (`<id>.haloatt`) share the folder and are swept only by `sweepAttachments()`, so this never deletes them.
    func sweepAttachmentFiles(requireLease: Bool = false) async throws {
        guard attachmentsDirectoryExists() else { return }
        guard let lease = try attachmentSweepLease() else {
            if requireLease { throw StoreError.conflict }
            return
        }
        defer { AskAttachmentCleanup.release(lease) }
        let paths = try await read { db in
            guard try db.tableExists("source_asset") else {
                return try String.fetchSet(db, sql: "SELECT relative_path FROM attachment")
            }
            return try String.fetchSet(
                db, sql: "SELECT relative_path FROM attachment UNION SELECT 'Attachments/' || id FROM source_asset")
        }
        let children = try fileManager.contentsOfDirectory(at: attachmentsURL, includingPropertiesForKeys: nil)
        let orphans = children.filter { child in
            let name = child.lastPathComponent
            return Self.isNoteAttachmentName(name) && !paths.contains("Attachments/\(name)")
        }
        guard !orphans.isEmpty else { return }
        try await requireFullTruncate()
        // One stuck file does not keep the rest.
        var failure: (any Error)?
        for orphan in orphans {
            do { try fileManager.removeItem(at: orphan) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    var attachmentsURL: URL { root.appending(path: "Attachments", directoryHint: .isDirectory) }

    /// Whether `Attachments/` is a real directory. A link or a file in its place counts as absent here, and the
    /// writes refuse it (`ensureAttachmentsDirectory()`).
    func attachmentsDirectoryExists() -> Bool {
        let type = try? fileManager.attributesOfItem(atPath: attachmentsURL.path)[.type] as? FileAttributeType
        return type == .typeDirectory
    }

    /// Creates `Attachments/` on the first note attachment, private and Class A like the library's other folders, and
    /// backed up (D12). Nothing creates it at open: `add-ask` makes it lazily too, and the shipping relocation's
    /// inventory sees it only when an attachment exists. A link or a file in its place is refused.
    func ensureAttachmentsDirectory() throws {
        if let type = try? fileManager.attributesOfItem(atPath: attachmentsURL.path)[.type] as? FileAttributeType {
            guard type == .typeDirectory else { throw StoreError.invalidPath }
            return
        }
        let previous = umask(0o077)
        defer { _ = umask(previous) }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        if Self.canApplyClassAOnDirectory { attributes[.protectionKey] = FileProtectionType.complete }
        do {
            try fileManager.createDirectory(
                at: attachmentsURL, withIntermediateDirectories: false, attributes: attributes)
        } catch {
            throw StoreError.fileSystem
        }
        try setMode(0o700, at: attachmentsURL)
        try protect(attachmentsURL, complete: Self.canApplyClassAOnDirectory, excludeBackup: false)
    }

    /// A note attachment file's name: the row id, a lowercase UUID, with no extension (`newID()`).
    static func isNoteAttachmentName(_ name: String) -> Bool {
        guard let uuid = UUID(uuidString: name) else { return false }
        return uuid.uuidString.lowercased() == name
    }

    static func sealAttachment(_ data: Data, id: String, key: Data) throws -> Data {
        do {
            let box = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: attachmentAAD(id))
            guard let combined = box.combined else { throw StoreError.fileSystem }
            return combined
        } catch {
            throw StoreError.fileSystem
        }
    }

    static func openAttachment(_ sealed: Data, id: String, key: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: sealed)
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: attachmentAAD(id))
    }

    /// Binds a sealed file to its row, so swapping two files fails to open.
    private static func attachmentAAD(_ id: String) -> Data { Data("halo-attachment:\(id)".utf8) }

    /// Characters that would end or split `![[name]]`, and control characters, become "-".
    static func attachmentName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "[]|#^/\\:").union(.newlines).union(.controlCharacters)
        let scalars = name.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Attachment" : cleaned
    }

    /// `photo.png`, then `photo 2.png`, `photo 3.png`, until no attachment holds the key.
    static func uniqueAttachmentName(_ db: Database, _ name: String) throws -> String {
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : String((name as NSString).deletingPathExtension)
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " \(number)"
            let candidate = ext.isEmpty ? base + suffix : "\(base)\(suffix).\(ext)"
            let taken = try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM attachment WHERE name_key = ?)",
                arguments: [TitleKey.make(candidate)])
            if taken != true { return candidate }
            number += 1
        }
    }

    private static func byteBucket(_ count: Int) -> String {
        switch count {
        case ..<1_000_000: "under1MB"
        case ..<10_000_000: "1to10MB"
        default: "10to100MB"
        }
    }
}
