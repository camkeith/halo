import Foundation
import Testing

@testable import HaloData

@Suite struct VaultExportGenerationTests {
    @Test func mutationNeverMakesStagedBytesVisible() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = try storeInstant("2026-03-01T10:00:00Z")
        let id = try await store.createNote(title: "Note", body: "first", at: now)
        let staged = fixture.support.appending(path: "staging")
        let visible = fixture.support.appending(path: "visible")
        try Data("first".utf8).write(to: staged)

        func expectRejected(_ token: VaultExportGeneration) async throws {
            await #expect(throws: VaultExportError.invalidated) {
                try await store.publishVaultExport(generation: token) {
                    try FileManager.default.moveItem(at: staged, to: visible)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: visible.path))
            #expect(FileManager.default.fileExists(atPath: staged.path))
        }

        let edit = try await store.vaultExportGeneration()
        _ = try await store.commitNote(
            id: id, title: "Note", body: "second", author: .owner, at: now.addingTimeInterval(60))
        try await expectRejected(edit)
        let thin = try await store.vaultExportGeneration()
        _ = try await store.thinHistory(at: now.addingTimeInterval(90000))
        try await expectRejected(thin)
        _ = try await store.commitNote(
            id: id, title: "Note", body: "third", author: .owner, at: now.addingTimeInterval(91000))
        let history = try await store.vaultExportGeneration()
        try await store.removeNoteHistory(id: id)
        try await expectRejected(history)
        let trash = try await store.vaultExportGeneration()
        _ = try await store.trashNote(id: id, at: now.addingTimeInterval(92000))
        try await expectRejected(trash)
        let retention = try await store.vaultExportGeneration()
        try await store.runRetention(at: now.addingTimeInterval(40 * 86400))
        try await expectRejected(retention)
        let other = try await store.createNote(title: "Other", body: "delete", at: now)
        let purge = try await store.vaultExportGeneration()
        try await store.deleteNoteNow(id: other)
        try await expectRejected(purge)
        let session = try await store.vaultExportGeneration()
        await store.close()
        try await store.open()
        try await expectRejected(session)
        await store.close()
    }

    @Test func readsPreserveEligibilityAndCancellationStopsPublication() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        _ = try await store.createNote(title: "Note", body: "text", at: Date())
        let token = try await store.vaultExportGeneration()
        let page = try await store.vaultNoteExportPage()
        #expect(page.count == 1)
        #expect(try await store.vaultExportGeneration() == token)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.publishVaultExport(generation: token) {
                Issue.record("Cancelled export reached publication")
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let staged = fixture.support.appending(path: "staged")
        let visible = fixture.support.appending(path: "published")
        try Data("text".utf8).write(to: staged)
        try await store.publishVaultExport(generation: token) {
            try FileManager.default.moveItem(at: staged, to: visible)
        }
        #expect(try Data(contentsOf: visible) == Data("text".utf8))
        await store.close()
    }

    @Test func secondPoolCommitInvalidatesFirstWriter() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        let second = fixture.store()
        try await first.open()
        try await second.open()
        let token = try await first.vaultExportGeneration()
        _ = try await second.createNote(title: "Other", body: "changed", at: Date())
        await #expect(throws: VaultExportError.invalidated) {
            try await first.publishVaultExport(generation: token) {
                Issue.record("Published across another connection's commit")
            }
        }
        await second.close()
        await first.close()
    }

    @Test func forgettingASourceKeepsItsStagedAssetFromPublishing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let asset = VaultSourceAsset(
            id: UUID(), sourceID: "source", entryID: "canvas", originalRelativeName: "Board.canvas", kind: .canvas)
        let payload = Data("{\"nodes\":[],\"edges\":[]}".utf8)
        try await store.beginVaultImport(sourceID: asset.sourceID, at: Date())
        try await store.importVaultSourceAsset(asset, bytes: payload)
        try await store.finishVaultImport(sourceID: asset.sourceID)
        let token = try await store.vaultExportGeneration()
        let staged = fixture.support.appending(path: "staged-canvas")
        let visible = fixture.support.appending(path: "published-canvas")
        let bytes = try #require(try await store.vaultSourceAssetBytes(id: asset.id))
        try bytes.write(to: staged)

        let preview = try #require(try await store.vaultForgetPreview(sourceID: asset.sourceID))
        try #require(
            try await store.forgetVaultSource(confirming: preview) == .forgotten(noteIDs: [], cleanupPending: false))
        await #expect(throws: VaultExportError.invalidated) {
            try await store.publishVaultExport(generation: token) {
                try FileManager.default.moveItem(at: staged, to: visible)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: visible.path))
        #expect(try Data(contentsOf: staged) == payload)
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == nil)
        await store.close()
    }
}
