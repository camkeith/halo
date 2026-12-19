import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore

/// An opaque import payload. The original name is metadata and never identifies a library file.
public struct VaultSourceAsset: Sendable {
    public enum Kind: String, Sendable, Codable {
        case canvas, base
    }

    public let id: UUID
    public let sourceID: String
    public let entryID: String
    public let originalRelativeName: String
    public let kind: Kind

    public init(id: UUID, sourceID: String, entryID: String, originalRelativeName: String, kind: Kind) {
        self.id = id
        self.sourceID = sourceID
        self.entryID = entryID
        self.originalRelativeName = originalRelativeName
        self.kind = kind
    }

    fileprivate var fileID: String { id.uuidString.lowercased() }

    fileprivate var isValidName: Bool {
        let components = originalRelativeName.split(separator: "/", omittingEmptySubsequences: false)
        guard let last = components.last,
            (String(last) as NSString).pathExtension.lowercased() == kind.rawValue
        else { return false }
        return components.allSatisfy { component in
            let folded = component.precomposedStringWithCompatibilityMapping
                .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            return !folded.isEmpty && component.utf8.count <= 255 && !folded.hasPrefix(".")
                && folded.split(separator: ".", maxSplits: 1).first != "git~1"
                && !folded.contains(where: { "/\\:".contains($0) })
                && !component.unicodeScalars.contains {
                    $0.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains($0)
                }
        }
    }
}

extension LocalStore {
    /// Keep one-shot attachment encryption below the Vault's dictation CPU budget on the qualification Mac.
    public static let vaultImportAssetByteLimit = 8_000_000
    static let vaultAssetStageSuffix = ".halovaultasset"

    /// Stages checked review bytes without occupying the store or its SQL writer.
    public func importVaultSourceAsset(
        _ asset: VaultSourceAsset, bytes: Data, canPublish: @Sendable () -> Bool = { true },
        waitForWork: @Sendable () async throws -> Void = {}
    ) async throws {
        try await importVaultSourceAsset(
            asset, bytes: bytes, canPublish: canPublish, waitForWork: waitForWork, didStage: {})
    }

    func importVaultSourceAsset(
        _ asset: VaultSourceAsset, bytes: Data, canPublish: @Sendable () -> Bool = { true },
        waitForWork: @Sendable () async throws -> Void = {}, didStage: @Sendable () async throws -> Void,
        beforeSync: @Sendable (Int32) throws -> Void = { _ in }
    ) async throws {
        guard asset.isValidName else { throw StoreError.invalidPath }
        guard bytes.count <= Self.vaultImportAssetByteLimit else { throw StoreError.attachmentTooLarge }
        let prepared = try await prepareVaultFile(bytes, id: asset.fileID, waitForWork: waitForWork)
        defer { discardVaultStage(prepared.stage, directory: prepared.directory) }
        try await didStage()
        try await waitForWork()
        try await vaultPublication {
            try Task.checkCancellation()
            guard self.vaultAssetStages.contains(prepared.stage) else { throw StoreError.notOpen }
            #if DEBUG
                self.vaultPublicationPhase = "preflight"
                defer { self.vaultPublicationPhase = nil }
            #endif
            let alreadyCommitted = try await self.readForNotesWrite { db in
                try Self.checkVaultAssetOwner(db, asset: asset, count: bytes.count, digest: prepared.digest)
            }
            if alreadyCommitted { return }

            do {
                #if DEBUG
                    self.vaultPublicationPhase = "fileLease"
                #endif
                let lease = try await self.attachmentPublicationLease()
                defer { AskAttachmentCleanup.release(lease) }
                try self.ensureAttachmentsDirectory()
                #if DEBUG
                    self.vaultPublicationPhase = "fileSync"
                #endif
                try await Self.syncVaultPublication {
                    try AskAttachmentCleanup.writeBatch(
                        parent: lease, completeProtection: Self.canApplyClassAOnDirectory, beforeSync: beforeSync
                    ) { destination in
                        try prepared.publish(id: asset.fileID, to: destination)
                    }
                }
                #if DEBUG
                    self.vaultPublicationPhase = "publicationAdmission"
                #endif
                try await self.admitVaultDatabaseWrite(waiting: waitForWork, allowed: canPublish)
                #if DEBUG
                    self.vaultPublicationPhase = "databaseWrite"
                #endif
                try await self.writeNote { db in
                    guard
                        try !Self.checkVaultAssetOwner(
                            db, asset: asset, count: bytes.count, digest: prepared.digest
                        )
                    else { throw StoreError.conflict }
                    try db.execute(
                        sql: """
                            INSERT INTO source_asset (
                                id, source_id, entry_id, original_relative_name, kind, byte_count, sha256, file_key
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                            """,
                        arguments: [
                            asset.fileID, asset.sourceID, asset.entryID, asset.originalRelativeName,
                            asset.kind.rawValue,
                            bytes.count, prepared.digest, prepared.key,
                        ])
                }
            } catch {
                #if DEBUG
                    self.vaultPublicationPhase = "cleanup"
                #endif
                // A retry can reuse the reviewed ID once the unreferenced publication has been collected.
                await self.sweepFailedVaultPublication()
                throw error
            }
        }
    }

    struct PreparedVaultFile: Sendable {
        let stage: String
        let directory: FileHandle
        let lock: FileHandle
        let key: Data
        let digest: String

        func publish(id: String, to destination: Int32) throws {
            guard renameatx_np(directory.fileDescriptor, stage, destination, id, UInt32(RENAME_EXCL)) == 0
            else { throw StoreError.fileSystem }
        }
    }

    func discardVaultStage(_ stage: String, directory: FileHandle) {
        if vaultAssetStages.remove(stage) != nil { _ = unlinkat(directory.fileDescriptor, stage, 0) }
    }

    func prepareVaultFile(
        _ bytes: Data, id: String, waitForWork: @Sendable () async throws -> Void
    ) async throws -> PreparedVaultFile {
        try await waitForWork()
        let stage = Self.newID() + Self.vaultAssetStageSuffix
        let directory = try await exclusive {
            try Task.checkCancellation()
            guard self.pool != nil else { throw StoreError.notOpen }
            try await self.requireNotesWriteAccess()
            let fd = Darwin.open(self.stagingURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw StoreError.fileSystem }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let staged = openat(
                fd, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
            guard staged >= 0 else { throw StoreError.fileSystem }
            self.vaultAssetStages.insert(stage)
            return (handle, FileHandle(fileDescriptor: staged, closeOnDealloc: true))
        }
        do {
            let prepared = try await Self.stageVaultAsset(
                bytes, id: id, output: directory.1, completeProtection: Self.canApplyClassA, waitForWork: waitForWork)
            return PreparedVaultFile(
                stage: stage, directory: directory.0, lock: directory.1, key: prepared.key, digest: prepared.digest)
        } catch {
            discardVaultStage(stage, directory: directory.0)
            throw error
        }
    }

    @concurrent private nonisolated static func stageVaultAsset(
        _ bytes: Data, id: String, output: FileHandle, completeProtection: Bool,
        waitForWork: @Sendable () async throws -> Void
    ) async throws -> (key: Data, digest: String) {
        try await waitForWork()
        try Task.checkCancellation()
        let key = try randomBytes(32)
        let sealed = try VaultWorkTrace.measure { try sealAttachment(bytes, id: id, key: key) }
        if bytes.count == Self.vaultImportAssetByteLimit { VaultWorkTrace.count(.maxSizeAssets) }
        var hash = SHA256()
        for offset in stride(from: bytes.startIndex, to: bytes.endIndex, by: 65_536) {
            try await waitForWork()
            try Task.checkCancellation()
            VaultWorkTrace.measure { hash.update(data: bytes[offset..<min(bytes.endIndex, offset + 65_536)]) }
        }
        if completeProtection { try AttachmentFile.setCompleteProtection(output.fileDescriptor) }
        for offset in stride(from: sealed.startIndex, to: sealed.endIndex, by: 65_536) {
            try await waitForWork()
            try Task.checkCancellation()
            try output.write(contentsOf: sealed[offset..<min(sealed.endIndex, offset + 65_536)])
        }
        try await waitForWork()
        try Task.checkCancellation()
        try output.synchronize()
        guard fcntl(output.fileDescriptor, F_FULLFSYNC) == 0 else { throw StoreError.fileSystem }
        return (key, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// True means this exact reviewed entry has already committed.
    private static func checkVaultAssetOwner(
        _ db: Database, asset: VaultSourceAsset, count: Int, digest: String
    ) throws -> Bool {
        guard
            try String.fetchOne(
                db, sql: "SELECT status FROM source WHERE id = ?", arguments: [asset.sourceID]) == "importing"
        else { throw StoreError.conflict }
        guard
            let existing = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, original_relative_name, kind, byte_count, sha256 FROM source_asset
                    WHERE source_id = ? AND entry_id = ?
                    """, arguments: [asset.sourceID, asset.entryID])
        else {
            guard
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM attachment WHERE id = ?)", arguments: [asset.fileID]
                ) == false
            else { throw StoreError.conflict }
            return false
        }
        guard existing["id"] as String == asset.fileID,
            Data((existing["original_relative_name"] as String).utf8) == Data(asset.originalRelativeName.utf8),
            existing["kind"] as String == asset.kind.rawValue,
            existing["byte_count"] as Int == count, existing["sha256"] as String == digest
        else { throw StoreError.conflict }
        return true
    }

    /// Opens the file under the store lock, then reads and decrypts outside it. The descriptor survives a sweep.
    public func vaultSourceAssetBytes(
        id: UUID, waitForWork: @Sendable () async throws -> Void = {}
    ) async throws -> Data? {
        try await waitForWork()
        let fileID = id.uuidString.lowercased()
        let input = try await exclusive {
            let row = try await self.read { db -> (Data, Int, String)? in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT file_key, byte_count, sha256 FROM source_asset WHERE id = ?",
                        arguments: [fileID]
                    )
                else { return nil }
                return (row["file_key"], row["byte_count"], row["sha256"])
            }
            guard let row else { return nil as (FileHandle, Data, Int, String)? }
            let handle = try AskAttachmentCleanup.withDirectory(at: self.root) { directory in
                let fd = openat(directory, fileID, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { throw StoreError.fileSystem }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                    info.st_size == row.1 + 28
                else { throw StoreError.fileSystem }
                return file
            }
            guard let handle else { throw StoreError.fileSystem }
            return (handle, row.0, row.1, row.2)
        }
        guard let (file, key, count, expectedDigest) = input else { return nil }
        return try await Self.readVaultFile(
            file, id: fileID, key: key, count: count, expectedDigest: expectedDigest, waitForWork: waitForWork)
    }

    @concurrent nonisolated static func readVaultFile(
        _ file: FileHandle, id: String, key: Data, count: Int, expectedDigest: String? = nil,
        waitForWork: @Sendable () async throws -> Void
    ) async throws -> Data {
        let sealedSize = count + 28
        var sealed = Data()
        sealed.reserveCapacity(sealedSize)
        while sealed.count < sealedSize {
            try await waitForWork()
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: min(65_536, sealedSize - sealed.count)), !chunk.isEmpty else {
                throw StoreError.fileSystem
            }
            sealed.append(chunk)
        }
        try await waitForWork()
        try Task.checkCancellation()
        guard try file.read(upToCount: 1)?.isEmpty ?? true else { throw StoreError.fileSystem }
        let bytes = try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
            try openAttachment(sealed, id: id, key: key)
        }
        if let expectedDigest {
            var hash = SHA256()
            for offset in stride(from: bytes.startIndex, to: bytes.endIndex, by: 65_536) {
                try await waitForWork()
                try Task.checkCancellation()
                try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                    hash.update(data: bytes[offset..<min(bytes.endIndex, offset + 65_536)])
                }
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expectedDigest else {
                throw StoreError.fileSystem
            }
        }
        if bytes.count == Self.vaultImportAssetByteLimit { VaultWorkTrace.count(.maxSizeAssets) }
        return bytes
    }
}
