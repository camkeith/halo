import CryptoKit
import Darwin
import Foundation
import HaloCore
import HaloData
import os

/// One picked parent and one portable destination name. Only the descriptor grants access.
/// Recovery never invokes install, even if the staged generation still looks complete.
nonisolated struct VaultPublication: Sendable {
    typealias Wait = @Sendable () async throws -> Void

    private let store: LocalStore
    private let root: VaultRoot
    private let visible: String
    private let kind: VaultExportKind
    private let exportID: UUID
    private let parent: String
    private let destination: String
    private static let active = OSAllocatedUnfairLock(initialState: Set<String>())

    /// The rename succeeded, so a failure now requires receipt-based recovery on repick.
    struct InstalledNeedsRecovery: Error {}

    private struct AdmissionDeferred: Error {}

    enum Step: Sendable, Equatable { case prepared, installed, retired }
    private let checkpoint: @Sendable (Step) async throws -> Void

    init(
        store: LocalStore, root: VaultRoot, visible: String, kind: VaultExportKind,
        checkpoint: @escaping @Sendable (Step) async throws -> Void = { _ in }
    ) throws {
        guard VaultNameAllocator.isPortable(visible), visible != VaultSnapshotWriter.historyDirectory,
            visible != VaultGenerationManifest.fileName
        else { throw VaultPathError.invalidPath }
        self.store = store
        self.root = root
        self.visible = visible
        self.kind = kind
        self.checkpoint = checkpoint
        parent = try root.directoryStamp()
        destination = "\(parent)\n\(VaultPathPolicy.key(visible))"
        let identity = "Halo export v1\n\(kind.rawValue)\n\(destination)"
        exportID = SHA256.hash(data: Data(identity.utf8)).withUnsafeBytes {
            UUID(uuid: $0.loadUnaligned(as: uuid_t.self))
        }
    }

    private struct Binding: Codable {
        let parent: String
        let tree: String
        let stage: String
        let exchanged: Bool
        let objects: [String: String]
        let directories: [String]
    }

    private struct Inventory {
        let binding: Binding
        let manifest: VaultGenerationManifest

        init(binding: Binding, manifest: VaultGenerationManifest) {
            self.binding = binding
            self.manifest = manifest
        }

        init(_ receipt: VaultExportReceipt, parent: String) throws {
            binding = try JSONDecoder().decode(Binding.self, from: receipt.managedIdentity)
            manifest = try VaultGenerationManifest.decode(receipt.relativeManifest)
            guard binding.parent == parent, binding.stage.hasPrefix(".halo-vault-stage-"),
                manifest.encode() == receipt.relativeManifest
            else { throw VaultExportError.receiptConflict }
        }
    }

    private func claim() throws {
        guard Self.active.withLock({ $0.insert(destination).inserted }) else { throw VaultExportError.receiptConflict }
    }

    private func release() {
        _ = Self.active.withLock { $0.remove(destination) }
    }

    func recover(waitForWork: Wait = {}) async throws {
        try claim()
        defer { release() }
        try await recoverReceiptedOutput(waitForWork: waitForWork)
        try root.checkForStageRemnants()
    }

    private func recoverReceiptedOutput(waitForWork: Wait) async throws {
        let pair = try await store.vaultExportReceipts(exportID: exportID, kind: kind)
        let current = try pair.current.map { try Inventory($0, parent: parent) }
        let output = try root.managedChild(visible)
        guard let receipt = pair.pending else {
            if let output { try await verify(output, against: current, waitForWork: waitForWork) }
            return
        }

        let pending = try Inventory(receipt, parent: parent)
        let stageName = pending.binding.stage
        let hidden = try root.managedChild(stageName)
        if try output?.directoryStamp() == pending.binding.tree, let output {
            try await verify(output, against: pending, waitForWork: waitForWork)
            if let hidden {
                guard pending.binding.exchanged, let current else { throw VaultExportError.receiptConflict }
                try await retire(hidden, name: stageName, expected: current, waitForWork: waitForWork)
            }
            try root.syncDirectory()
            try await store.promoteVaultExport(receipt)
        } else {
            if let output {
                guard pending.binding.exchanged else { throw VaultExportError.receiptConflict }
                try await verify(output, against: current, waitForWork: waitForWork)
            } else if pending.binding.exchanged {
                throw VaultExportError.receiptConflict
            }
            if let hidden {
                try await retire(hidden, name: stageName, expected: pending, waitForWork: waitForWork)
            }
            try root.syncDirectory()
            try await store.discardVaultExport(receipt)
        }
    }

    func publish(
        stage: VaultRoot.Staging, generation: VaultExportGeneration,
        expiresAt: Date? = nil, now: @escaping @Sendable () -> Date = { Date() },
        admitExchange: @escaping @Sendable () -> ContinuousClock.Instant? = { .now },
        waitForWork: @escaping Wait = {}
    ) async throws {
        try claim()
        defer { release() }
        let installed = OSAllocatedUnfairLock(initialState: false)
        var prepared = false
        do {
            let pair = try await store.vaultExportReceipts(exportID: exportID, kind: kind)
            guard pair.pending == nil else { throw VaultExportError.receiptConflict }
            let previous = try pair.current.map { try Inventory($0, parent: parent) }
            let old = try root.managedChild(visible)
            guard try root.managedChild(stage.name)?.directoryStamp() == stage.root.directoryStamp() else {
                throw VaultExportError.receiptConflict
            }
            let sealed = try await inventory(
                stage.root, name: stage.name, exchanged: old != nil, expected: nil, waitForWork: waitForWork)
            // SnapshotWriter records its own payload inventory. Streamed outputs use only the receipt.
            if let marker = sealed.manifest.entries.first(where: { $0.path == VaultGenerationManifest.fileName }) {
                let payload = VaultGenerationManifest(
                    entries: sealed.manifest.entries.filter { $0.path != marker.path })
                guard marker == VaultManifestEntry.make(path: marker.path, bytes: payload.encode()) else {
                    throw VaultExportError.receiptConflict
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let pending = VaultExportReceipt(
                exportID: exportID, kind: kind, managedIdentity: try encoder.encode(sealed.binding),
                relativeManifest: sealed.manifest.encode())
            if old != nil, previous == nil { throw VaultExportError.receiptConflict }
            try stage.root.syncDirectory()
            try root.syncDirectory()
            try await waitForWork()
            try Task.checkCancellation()
            let token = try await store.prepareVaultExport(pending, replacing: pair.current, generation: generation)
            prepared = true
            try await checkpoint(.prepared)
            do {
                while true {
                    try await verify(stage.root, against: sealed, waitForWork: waitForWork)
                    if let old { try await verify(old, against: previous, waitForWork: waitForWork) }
                    try await waitForWork()
                    #if DEBUG
                        let observer = VaultWorkTrace.observer
                    #endif
                    do {
                        try await store.publishVaultExport(generation: token) {
                            func install() throws -> ContinuousClock.Instant {
                                try root.install(stage, as: visible, replacing: old) {
                                    if let expiresAt, now() >= expiresAt { throw VaultExportError.invalidated }
                                    guard let time = admitExchange() else { throw AdmissionDeferred() }
                                    return time
                                }
                            }
                            #if DEBUG
                                // GRDB runs outside the exporting task. Restore its trace for the rename.
                                let time = try VaultWorkTrace.$observer.withValue(observer) { try install() }
                            #else
                                _ = try install()
                            #endif
                            installed.withLock { $0 = true }
                            #if DEBUG
                                observer?(.exchange(at: time))
                                observer?(.count(.published, 1, at: time))
                            #endif
                        }
                        break
                    } catch is AdmissionDeferred {
                        // The writer has rolled back. Wait outside it and verify both trees again.
                        try Task.checkCancellation()
                        try await waitForWork()
                    }
                }
            } catch {
                // A failed commit can follow a successful rename. Never remove the outgoing tree here.
                if installed.withLock({ $0 }) { throw error }
                try await cleanup { [self] in
                    if let hidden = try root.managedChild(stage.name),
                        try hidden.directoryStamp() == sealed.binding.tree
                    {
                        try await retire(hidden, name: stage.name, expected: sealed, waitForWork: waitForWork)
                        try await store.discardVaultExport(pending)
                    }
                }
                throw error
            }
            try root.syncDirectory()
            try await checkpoint(.installed)
            // Cancellation can no longer undo the rename. Keep the claim, guard and task-local
            // measurements while finishing independently of the exporting task's cancellation.
            try await Task {
                guard let published = try root.managedChild(visible) else { throw VaultExportError.receiptConflict }
                try await verify(published, against: sealed, waitForWork: waitForWork)
                VaultWorkTrace.count(.verified)
                if let previous, old != nil {
                    guard let hidden = try root.managedChild(stage.name) else { throw VaultExportError.receiptConflict }
                    try await retire(hidden, name: stage.name, expected: previous, waitForWork: waitForWork)
                    VaultWorkTrace.count(.retired)
                }
                try await checkpoint(.retired)
                try await store.promoteVaultExport(pending)
            }.value
        } catch {
            if installed.withLock({ $0 }) { throw InstalledNeedsRecovery() }
            if !prepared { try await cleanup { [self] in try await discardLive(stage, waitForWork: waitForWork) } }
            throw error
        }
    }

    func discard(stage: VaultRoot.Staging, waitForWork: @escaping Wait = {}) async throws {
        try claim()
        defer { release() }
        try await cleanup { [self] in try await discardLive(stage, waitForWork: waitForWork) }
    }

    // Await cleanup under the same destination claim, without inheriting cancellation from the export.
    private func cleanup(_ work: @escaping @Sendable () async throws -> Void) async throws {
        try await Task(priority: .utility, operation: work).value
    }

    private func discardLive(_ stage: VaultRoot.Staging, waitForWork: Wait) async throws {
        guard let hidden = try root.managedChild(stage.name) else { return }
        guard try hidden.directoryStamp() == stage.root.directoryStamp() else { throw VaultExportError.receiptConflict }
        let live = try await inventory(
            stage.root, name: stage.name, exchanged: false, expected: nil, waitForWork: waitForWork)
        try await retire(hidden, name: stage.name, expected: live, waitForWork: waitForWork)
    }

    private func verify(_ tree: VaultRoot, against expected: Inventory?, waitForWork: Wait) async throws {
        guard let expected else { throw VaultExportError.receiptConflict }
        let actual = try await inventory(
            tree, name: expected.binding.stage, exchanged: expected.binding.exchanged, expected: expected,
            waitForWork: waitForWork)
        guard actual.manifest == expected.manifest, actual.binding.directories == expected.binding.directories else {
            throw VaultExportError.receiptConflict
        }
    }

    /// Interrupted retirement may leave any subset of the proven objects, never additions or replacements.
    private func retire(_ tree: VaultRoot, name: String, expected: Inventory, waitForWork: Wait) async throws {
        let remaining = try await inventory(
            tree, name: name, exchanged: false, expected: expected, waitForWork: waitForWork)
        for entry in remaining.manifest.entries {
            try await waitForWork()
            try Task.checkCancellation()
            guard let stamp = remaining.binding.objects[entry.path] else { throw VaultExportError.receiptConflict }
            try tree.unlinkOwned(entry.path, stamp: stamp, directory: false)
        }
        for path in remaining.binding.directories.reversed() {
            try await waitForWork()
            try Task.checkCancellation()
            guard let stamp = remaining.binding.objects[path] else { throw VaultExportError.receiptConflict }
            try tree.unlinkOwned(path, stamp: stamp, directory: true)
        }
        try root.unlinkOwned(name, stamp: remaining.binding.tree, directory: true)
        try root.syncDirectory()
    }

    private func inventory(
        _ tree: VaultRoot, name: String, exchanged: Bool, expected: Inventory?, waitForWork: Wait
    ) async throws -> Inventory {
        try await waitForWork()
        let stamp = try tree.directoryStamp()
        if let expected, expected.binding.tree != stamp { throw VaultExportError.receiptConflict }
        let scan = try await tree.scan(waitForWork: waitForWork)
        let objects = expected?.binding.objects ?? tree.creationEvidence
        let entries = Dictionary(uniqueKeysWithValues: (expected?.manifest.entries ?? []).map { ($0.path, $0) })
        guard scan.skipped.isEmpty, expected != nil || scan.files.count + scan.directories.count == objects.count else {
            throw VaultExportError.receiptConflict
        }
        let directories = Set(expected?.binding.directories ?? scan.directories)
        for path in scan.directories {
            try await waitForWork()
            try Task.checkCancellation()
            guard directories.contains(path), try VaultRoot.ownedStamp(tree.inspect(path)) == objects[path] else {
                throw VaultExportError.receiptConflict
            }
        }
        var files: [VaultManifestEntry] = []
        for path in scan.files {
            try await waitForWork()
            try Task.checkCancellation()
            guard let stamp = objects[path],
                try VaultPathPolicy.components(path).allSatisfy(VaultNameAllocator.isPortable),
                try VaultRoot.ownedStamp(tree.inspect(path)) == stamp
            else { throw VaultExportError.receiptConflict }
            let file = try await hash(path, in: tree, waitForWork: waitForWork)
            guard expected == nil || entries[path] == file else { throw VaultExportError.receiptConflict }
            files.append(file)
        }
        let binding = Binding(
            parent: parent, tree: stamp, stage: name, exchanged: exchanged, objects: objects,
            directories: scan.directories)
        return Inventory(binding: binding, manifest: VaultGenerationManifest(entries: files))
    }

    private func hash(_ path: String, in tree: VaultRoot, waitForWork: Wait) async throws -> VaultManifestEntry {
        let file = try tree.payloadHandle(path)
        defer { try? file.close() }
        var digest = SHA256()
        var size = 0
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let bytes = try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                guard let chunk = try VaultRoot.readChunk(file), !chunk.isEmpty else { return 0 }
                digest.update(data: chunk)
                return chunk.count
            }
            guard bytes > 0 else { break }
            size += bytes
        }
        return .make(path: path, byteCount: size, digest: digest.finalize())
    }
}
