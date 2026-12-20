import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultExportReceiptTests {
    private func receipt(_ id: UUID, _ name: String) -> VaultExportReceipt {
        VaultExportReceipt(
            exportID: id, kind: .markdown, managedIdentity: Data(name.utf8),
            relativeManifest: Data("Notes/\(name).md\nAssets/\(name).png".utf8))
    }

    @Test func bothManifestsSurviveReopenWithoutRevivingEligibility() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.recordSynchronousLevels()
        let id = UUID()
        let old = receipt(id, "first")
        let new = receipt(id, "second")
        let original = try await store.vaultExportGeneration()
        let ready = try await store.prepareVaultExport(old, replacing: nil, generation: original)
        #expect(original != ready)
        try await store.publishVaultExport(generation: ready) {}
        try await store.promoteVaultExport(old)
        let prepared = try await store.prepareVaultExport(
            new, replacing: old, generation: store.vaultExportGeneration())
        #expect(await store.synchronousLevels == [2, 1, 2, 1, 2, 1])
        await store.close()
        try await store.open()
        let recovered = try await store.vaultExportReceipts(exportID: id, kind: .markdown)
        #expect(recovered.current == old)
        #expect(recovered.pending == new)
        await #expect(throws: VaultExportError.invalidated) {
            try await store.publishVaultExport(generation: prepared) { Issue.record("Published after reopen") }
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.promoteVaultExport(old)
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.discardVaultExport(old)
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.prepareVaultExport(new, replacing: old, generation: store.vaultExportGeneration())
        }
        try await store.discardVaultExport(new)
        let discarded = try await store.vaultExportReceipts(exportID: id, kind: .markdown)
        #expect(discarded.current == old)
        #expect(discarded.pending == nil)
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.prepareVaultExport(new, replacing: nil, generation: store.vaultExportGeneration())
        }
        _ = try await store.prepareVaultExport(new, replacing: old, generation: store.vaultExportGeneration())
        try await store.promoteVaultExport(new)
        let promoted = try await store.vaultExportReceipts(exportID: id, kind: .markdown)
        #expect(promoted.current == new)
        #expect(promoted.pending == nil)
        await store.close()
    }

    @Test func stalePreparationCannotAdvanceTheFence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Remove", body: "private", at: Date())
        let stale = try await store.vaultExportGeneration()
        try await store.deleteNoteNow(id: note)
        let pending = receipt(UUID(), "stale")
        await #expect(throws: VaultExportError.invalidated) {
            try await store.prepareVaultExport(pending, replacing: nil, generation: stale)
        }
        let pair = try await store.vaultExportReceipts(exportID: pending.exportID, kind: .markdown)
        #expect(pair.current == nil && pair.pending == nil)
        await store.close()
    }

    @Test(arguments: [
        "phase = 'current'", "managed_identity = x'01'", "relative_manifest = x'02'", "proof = zeroblob(32)",
        "managed_identity = 42",
    ])
    func alteredReceiptCannotAuthorizeCleanup(_ assignment: String) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        let pending = receipt(id, "proof")
        _ = try await store.prepareVaultExport(pending, replacing: nil, generation: store.vaultExportGeneration())
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.vaultExportReceipts(exportID: id, kind: .jsonl)
        }
        try await store.write { db in try db.execute(sql: "UPDATE export_receipt SET \(assignment)") }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.vaultExportReceipts(exportID: id, kind: .markdown)
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.promoteVaultExport(pending)
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await store.discardVaultExport(pending)
        }
        await store.close()
    }
}
