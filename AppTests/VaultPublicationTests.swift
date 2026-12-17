import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite nonisolated struct VaultPublicationTests {
    private enum Stop: Error { case interrupted }

    private struct Fixture {
        let base: URL
        let store: LocalStore
        let root: VaultRoot
        var output: URL { base.appending(path: "Vault") }

        init() async throws {
            let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
            defer { free(path) }
            base = URL(filePath: String(cString: path)).appending(path: "publication-\(UUID().uuidString)")
            let library = base.appending(path: "Library")
            store = LocalStore(root: library, keys: MemoryKeyStore())
            try await store.open()
            root = try VaultRoot(picked: base, protecting: [library])
        }

        func target(stop: VaultPublication.Step? = nil) throws -> VaultPublication {
            try VaultPublication(store: store, root: root, visible: "Vault", kind: .markdown) { step in
                if step == stop { throw Stop.interrupted }
            }
        }

        func stage(_ name: String) throws -> VaultRoot.Staging {
            let stage = try root.makeStaging()
            try VaultSnapshotWriter.write([("Work/\(name).md", Data(name.utf8))], into: stage.root)
            return stage
        }

        func publish(_ name: String) async throws {
            try await target().publish(stage: stage(name), generation: store.vaultExportGeneration())
        }

        func verify(_ name: String) throws {
            let path = output.appending(path: "Work/\(name).md")
            #expect(try Data(contentsOf: path) == Data(name.utf8))
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: output.appending(path: "Work").path) == [
                    "\(name).md"
                ])
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    @Test func exchangeRetiresObsoleteFilesAndMissingOutputCanBeCreatedAgain() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        let other = f.base.appending(path: "unrelated")
        try Data([1]).write(to: other)
        try await f.publish("Old")
        try await f.publish("New")
        try f.verify("New")
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: f.base.path).sorted() == [
                "Library", "Vault", "unrelated",
            ])
        try FileManager.default.removeItem(at: f.output)
        try await f.publish("Again")
        try f.verify("Again")
        #expect(try Data(contentsOf: other) == Data([1]))
        await f.store.close()
    }

    @Test(arguments: [VaultPublication.Step.prepared, .installed, .retired])
    func repickAfterInterruptionNeverRestoresOldBytes(_ stop: VaultPublication.Step) async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("Before")
        let stage = try f.stage("After")
        if stop == .prepared {
            await #expect(throws: Stop.interrupted) {
                try await f.target(stop: stop).publish(stage: stage, generation: f.store.vaultExportGeneration())
            }
        } else {
            await #expect(throws: VaultPublication.InstalledNeedsRecovery.self) {
                try await f.target(stop: stop).publish(stage: stage, generation: f.store.vaultExportGeneration())
            }
        }
        await f.store.close()
        try await f.store.open()
        _ = try await f.store.createNote(title: "Changed", body: "new generation", at: Date())
        let picked = try VaultRoot(picked: f.base, protecting: [f.base.appending(path: "Library")])
        let again = try VaultPublication(store: f.store, root: picked, visible: "Vault", kind: .markdown)
        try await again.recover()
        try await again.recover()
        try f.verify(stop == .prepared ? "Before" : "After")
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        await f.store.close()
    }

    @Test func rejectedAtomicSwapPreservesTheVisibleGeneration() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("Before")
        let unrelated = f.base.appending(path: "Unrelated")
        try Data([42]).write(to: unrelated)
        let stage = try f.stage("After")
        let visiblePath = f.output.path
        defer { _ = chflags(visiblePath, 0) }
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .markdown) { step in
            // Make the outgoing tree readable while denying the real RENAME_SWAP after receipt preparation.
            if step == .prepared { try #require(chflags(visiblePath, UInt32(UF_IMMUTABLE)) == 0) }
        }
        await #expect(throws: VaultPathError.io) {
            try await target.publish(stage: stage, generation: f.store.vaultExportGeneration())
        }
        try f.verify("Before")
        #expect(try Data(contentsOf: unrelated) == Data([42]))
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        try #require(chflags(visiblePath, 0) == 0)
        try await f.target().recover()
        try await f.publish("Fresh")
        try f.verify("Fresh")
        await f.store.close()
    }

    @Test(arguments: ["edit", "copy", "extra", "empty", "link"])
    func refusesModifiedOrReplacedManagedTrees(_ change: String) async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("Old")
        let file = f.output.appending(path: "Work/Old.md")
        let marker = f.output.appending(path: "Other")
        switch change {
        case "edit": try Data("changed".utf8).write(to: file)
        case "copy":
            let moved = f.base.appending(path: "Moved")
            try FileManager.default.moveItem(at: f.output, to: moved)
            try FileManager.default.copyItem(at: moved, to: f.output)
        case "extra": try Data([1]).write(to: marker)
        case "empty": try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        default: try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: file)
        }
        await #expect(throws: (any Error).self) { try await f.publish("New") }
        #expect(try Data(contentsOf: file) == Data((change == "edit" ? "changed" : "Old").utf8))
        if ["extra", "empty", "link"].contains(change) {
            #expect(FileManager.default.fileExists(atPath: marker.path))
        }
        await f.store.close()
    }

    @Test func staleGenerationAndInjectedStageEntriesNeverBecomeVisible() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        let id = try await f.store.createNote(title: "Old", body: "private", at: Date())
        let stale = try await f.store.vaultExportGeneration()
        let stage = try f.stage("Old")
        try await f.store.deleteNoteNow(id: id)
        await #expect(throws: VaultExportError.invalidated) {
            try await f.target().publish(stage: stage, generation: stale)
        }
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        let other = try f.stage("New")
        let foreign = f.base.appending(path: other.name).appending(path: "Foreign")
        try Data([99]).write(to: foreign)
        await #expect(throws: VaultExportError.receiptConflict) {
            try await f.target().publish(stage: other, generation: f.store.vaultExportGeneration())
        }
        #expect(try Data(contentsOf: foreign) == Data([99]))
        #expect(!FileManager.default.fileExists(atPath: f.output.path))
        await f.store.close()
    }

    @Test func streamedSidecarIsCoveredEvenWithoutSnapshotManifest() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .jsonl)
        let stage = try f.root.makeStaging()
        try stage.root.makeDirectory("Assets")
        for name in ["export.json", "notes.jsonl", "Assets/a.canvas"] {
            try stage.root.withNewFile(name) { fd in
                try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data([1]))
            }
        }
        try await target.publish(stage: stage, generation: f.store.vaultExportGeneration())
        let asset = f.output.appending(path: "Assets/a.canvas")
        try Data([2]).write(to: asset)
        await #expect(throws: VaultExportError.receiptConflict) { try await target.recover() }
        #expect(try Data(contentsOf: asset) == Data([2]))
        await f.store.close()
    }
    @Test func purgeAfterReceiptStopsExchangeAndClearsTheProvenStage() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("First")
        let note = try await f.store.createNote(title: "Delete", body: "stale", at: Date())
        let stage = try f.stage("Stale")
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .markdown) { step in
            if step == .prepared { try await f.store.deleteNoteNow(id: note) }
        }
        await #expect(throws: VaultExportError.invalidated) {
            try await target.publish(stage: stage, generation: f.store.vaultExportGeneration())
        }
        try f.verify("First")
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        try await f.publish("Fresh")
        try f.verify("Fresh")
        await f.store.close()
    }

    @Test func repickRetiresOnlyRemainingVerifiedFiles() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("Before")
        let stage = try f.stage("After")
        await #expect(throws: VaultPublication.InstalledNeedsRecovery.self) {
            try await f.target(stop: .installed).publish(stage: stage, generation: f.store.vaultExportGeneration())
        }
        let hidden = f.base.appending(path: stage.name)
        try FileManager.default.removeItem(at: hidden.appending(path: VaultGenerationManifest.fileName))
        let unrelated = hidden.appending(path: "Unrelated")
        try Data([1]).write(to: unrelated)
        await #expect(throws: VaultExportError.receiptConflict) { try await f.target().recover() }
        #expect(try Data(contentsOf: unrelated) == Data([1]))
        #expect(try Data(contentsOf: hidden.appending(path: "Work/Before.md")) == Data("Before".utf8))
        try FileManager.default.removeItem(at: unrelated)
        try await f.target().recover()
        try f.verify("After")
        #expect(!FileManager.default.fileExists(atPath: hidden.path))
        await f.store.close()
    }

    @Test func changedStagedPayloadAfterReceiptIsNotPublishedOrDeleted() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        let stage = try f.stage("Change")
        let file = f.base.appending(path: stage.name).appending(path: "Work/Change.md")
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .markdown) { step in
            if step == .prepared { try Data("edited".utf8).write(to: file) }
        }
        await #expect(throws: VaultExportError.receiptConflict) {
            try await target.publish(stage: stage, generation: f.store.vaultExportGeneration())
        }
        await #expect(throws: VaultExportError.receiptConflict) { try await f.target().recover() }
        #expect(try Data(contentsOf: file) == Data("edited".utf8))
        #expect(!FileManager.default.fileExists(atPath: f.output.path))
        await f.store.close()
    }

    @Test(arguments: [false, true])
    func cancellationAfterInstallFinishesAndPromotes(_ replacing: Bool) async throws {
        let f = try await Fixture()
        defer { f.remove() }
        if replacing { try await f.publish("Before") }
        let stage = try f.stage("After")
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .markdown) { step in
            if step == .installed { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let token = try await f.store.vaultExportGeneration()
        let job = Task {
            try await target.publish(stage: stage, generation: token, waitForWork: { try Task.checkCancellation() })
        }
        try await job.value
        #expect(job.isCancelled)
        try f.verify("After")
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        // No recovery call. The next publish requires the previous receipt to be promoted already.
        try await f.publish("Next")
        try f.verify("Next")
        await f.store.close()
    }

    @Test(arguments: [false, true])
    func cancelledBeforeExchangeRemovesOnlyTheNewStage(_ afterPrepare: Bool) async throws {
        let f = try await Fixture()
        defer { f.remove() }
        try await f.publish("Before")
        let stage = try f.stage("Cancelled")
        let token = try await f.store.vaultExportGeneration()
        let target = try VaultPublication(store: f.store, root: f.root, visible: "Vault", kind: .markdown) { step in
            if step == .prepared && afterPrepare { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let job = Task {
            if !afterPrepare { withUnsafeCurrentTask { $0?.cancel() } }
            try await target.publish(stage: stage, generation: token)
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: stage.name).path))
        try f.verify("Before")
        try await f.publish("Next")
        await f.store.close()
    }
}
