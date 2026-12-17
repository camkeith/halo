import CryptoKit
import Foundation
import GRDB

public enum VaultExportKind: String, Sendable {
    case markdown
    case jsonl
}

/// The destination owner supplies a directory identity and complete canonical relative manifest.
/// Neither field grants filesystem access or proves that a generation is still eligible.
public struct VaultExportReceipt: Equatable, Sendable {
    public let exportID: UUID
    public let kind: VaultExportKind
    public let managedIdentity: Data
    public let relativeManifest: Data

    public init(exportID: UUID, kind: VaultExportKind, managedIdentity: Data, relativeManifest: Data) {
        self.exportID = exportID
        self.kind = kind
        self.managedIdentity = managedIdentity
        self.relativeManifest = relativeManifest
    }

    fileprivate func message(_ phase: ReceiptPhase) -> Data {
        var bytes = Data("Halo vault export receipt v1".utf8)
        for field in [
            Data(phase.rawValue.utf8), Data(kind.rawValue.utf8), Data(exportID.uuidString.utf8),
            managedIdentity, relativeManifest,
        ] {
            withUnsafeBytes(of: UInt64(field.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(field)
        }
        return bytes
    }

    fileprivate func save(_ db: Database, phase: ReceiptPhase, key: SymmetricKey) throws {
        let proof = Data(HMAC<SHA256>.authenticationCode(for: message(phase), using: key))
        try db.execute(
            sql: """
                INSERT INTO export_receipt (export_id, phase, kind, managed_identity, relative_manifest, proof)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(export_id, phase) DO UPDATE SET
                    managed_identity = excluded.managed_identity, relative_manifest = excluded.relative_manifest,
                    proof = excluded.proof
                """,
            arguments: [exportID.uuidString, phase.rawValue, kind.rawValue, managedIdentity, relativeManifest, proof])
    }
}

private enum ReceiptPhase: String {
    case current
    case pending
}

public struct VaultExportReceipts: Equatable, Sendable {
    public let current: VaultExportReceipt?
    public let pending: VaultExportReceipt?

    fileprivate init(_ db: Database, exportID: UUID, kind: VaultExportKind, key: SymmetricKey) throws {
        var records: [ReceiptPhase: VaultExportReceipt] = [:]
        for row in try Row.fetchAll(
            db, sql: "SELECT * FROM export_receipt WHERE export_id = ?", arguments: [exportID.uuidString])
        {
            guard case .string(let name) = (row["phase"] as DatabaseValue).storage,
                let phase = ReceiptPhase(rawValue: name),
                case .string(kind.rawValue) = (row["kind"] as DatabaseValue).storage,
                case .blob(let identity) = (row["managed_identity"] as DatabaseValue).storage,
                case .blob(let manifest) = (row["relative_manifest"] as DatabaseValue).storage,
                case .blob(let proof) = (row["proof"] as DatabaseValue).storage
            else { throw VaultExportError.receiptConflict }
            let receipt = VaultExportReceipt(
                exportID: exportID, kind: kind, managedIdentity: identity, relativeManifest: manifest)
            guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: receipt.message(phase), using: key)
            else { throw VaultExportError.receiptConflict }
            records[phase] = receipt
        }
        current = records[.current]
        pending = records[.pending]
    }
}

extension LocalStore {
    private func vaultReceiptKey() throws -> SymmetricKey {
        guard let audioKey else { throw StoreError.notOpen }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: audioKey), info: Data("Halo vault export signing v1".utf8),
            outputByteCount: 32)
    }

    public func vaultExportReceipts(exportID: UUID, kind: VaultExportKind) async throws -> VaultExportReceipts {
        try await exclusive {
            let key = try vaultReceiptKey()
            return try await read { db in
                try VaultExportReceipts(db, exportID: exportID, kind: kind, key: key)
            }
        }
    }

    /// Save both sides before visibility changes. Only this receipt write can advance the caller's token.
    public func prepareVaultExport(
        _ pending: VaultExportReceipt, replacing current: VaultExportReceipt?, generation: VaultExportGeneration
    ) async throws -> VaultExportGeneration {
        guard !pending.managedIdentity.isEmpty, !pending.relativeManifest.isEmpty,
            pending.managedIdentity != current?.managedIdentity
        else { throw VaultExportError.receiptConflict }
        return try await exclusive {
            let key = try vaultReceiptKey()
            let session = vaultExportSession
            return try await durableWrite { db in
                guard try VaultExportGeneration(db, session: session) == generation else {
                    throw VaultExportError.invalidated
                }
                let pair = try VaultExportReceipts(db, exportID: pending.exportID, kind: pending.kind, key: key)
                guard pair.current == current, pair.pending == nil else { throw VaultExportError.receiptConflict }
                try pending.save(db, phase: .pending, key: key)
                return try VaultExportGeneration(db, session: session)
            }
        }
    }

    /// Call only after verifying the published generation and completing retirement of its predecessor.
    public func promoteVaultExport(_ pending: VaultExportReceipt) async throws {
        try await finishVaultExport(pending, promote: true)
    }

    /// Call only after verifying rollback or cleanup of the unpublished generation.
    public func discardVaultExport(_ pending: VaultExportReceipt) async throws {
        try await finishVaultExport(pending, promote: false)
    }

    private func finishVaultExport(_ pending: VaultExportReceipt, promote: Bool) async throws {
        try await exclusive {
            let key = try vaultReceiptKey()
            try await durableWrite { db in
                let pair = try VaultExportReceipts(db, exportID: pending.exportID, kind: pending.kind, key: key)
                guard pair.pending == pending else { throw VaultExportError.receiptConflict }
                if promote { try pending.save(db, phase: .current, key: key) }
                try db.execute(
                    sql: "DELETE FROM export_receipt WHERE export_id = ? AND phase = 'pending'",
                    arguments: [pending.exportID.uuidString])
            }
        }
    }
}
