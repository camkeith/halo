import Foundation
import GRDB
import os

/// In-memory eligibility only. A durable ownership receipt cannot authorize publishing old bytes.
public struct VaultExportGeneration: Equatable, Sendable {
    private let session: UUID
    private let localChanges: Int64
    private let externalChanges: Int64

    /// Always sample the same pool writer. total_changes() includes durable and direct writes,
    /// even rolled-back updates. data_version detects commits on other connections.
    init(_ db: Database, session: UUID) throws {
        guard let local = try Int64.fetchOne(db, sql: "SELECT total_changes()"),
            let external = try Int64.fetchOne(db, sql: "PRAGMA main.data_version")
        else { throw StoreError.notOpen }
        self.session = session
        localChanges = local
        externalChanges = external
    }
}

public enum VaultExportError: Error, Equatable {
    case invalidated
    case receiptConflict
}

extension LocalStore {
    /// Capture before the first page. Compare again between batches to discard stale work early.
    public func vaultExportGeneration() async throws -> VaultExportGeneration {
        try await exclusive {
            guard let pool else { throw StoreError.notOpen }
            let session = vaultExportSession
            return try await pool.writeWithoutTransaction { db in
                try VaultExportGeneration(db, session: session)
            }
        }
    }

    /// Only the single synchronous no-replace rename or exchange belongs in publish.
    /// GRDB starts BEGIN IMMEDIATE on the writer, excluding even another store's commits
    /// between the check and rename. No file traversal, hashing or receipt writes here.
    /// A failure after rename requires identity-based recovery, never a blind retry.
    public func publishVaultExport(
        generation: VaultExportGeneration, publish: @Sendable () throws -> Void
    ) async throws {
        try await exclusive {
            guard let pool else { throw StoreError.notOpen }
            let session = vaultExportSession
            // GRDB executes the closure on its queue, outside the originating Swift task.
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await pool.write { db in
                    guard try VaultExportGeneration(db, session: session) == generation else {
                        throw VaultExportError.invalidated
                    }
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    try publish()
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }
}
