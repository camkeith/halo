import Foundation
import HaloCore
import HaloData
import Observation

/// Owns one reviewed folder capability. Source rows keep committed status, never folder access.
@MainActor @Observable final class VaultImportCoordinator {
    enum Phase: Equatable {
        case idle, scanning, review, importing, completed, interrupted, changed, failed
    }

    struct Preview: Equatable {
        let notes: Int
        let attachments: Int
        let opaqueAssets: Int
        let renamedNotes: Int
        let skipped: Int
        let mayDuplicate: Bool
        var oversizedFiles = 0
        var unreadableFiles = 0
        var unavailableAttachments = 0
        var unresolvedLinks = 0
    }

    struct Progress: Equatable {
        var notes = 0
        var opaqueAssets = 0
    }

    private(set) var phase = Phase.idle
    private(set) var preview: Preview?
    private(set) var progress = Progress()
    private(set) var sources: [VaultImportStatus] = []
    private(set) var sourcesUnavailable = false

    private let store: LocalStore
    private let gate: NotesWorkGate
    private let byteBudget: Int
    private let now: @MainActor () -> Date
    @ObservationIgnored private var review: VaultSourceReview?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var activeSource = false
    @ObservationIgnored private var trustChoice: Bool?
    @ObservationIgnored private var sourceLabel = ""
    var libraryChanged: @MainActor () async -> Void = {}

    init(
        store: LocalStore, gate: NotesWorkGate, byteBudget: Int = 100_000_000,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.store = store
        self.gate = gate
        self.byteBudget = byteBudget
        self.now = now
    }

    #if DEBUG
        @ObservationIgnored private var snapshotOnly = false
    #endif

    func refreshSources() async {
        #if DEBUG
            if snapshotOnly { return }
        #endif
        do {
            sources = try await store.vaultImportStatuses()
            sourcesUnavailable = false
        } catch {
            sourcesUnavailable = true
        }
    }

    @discardableResult
    func prepare(picked: URL, protecting: [URL]) -> Task<Void, Never>? {
        guard operation == nil else { return nil }
        reset()
        phase = .scanning
        sourceLabel = picked.lastPathComponent
        let work = Task(priority: .utility) {
            defer { operation = nil }
            do {
                try await waitForWork()
                let taken = try await store.vaultImportTitleKeys()
                let bound = byteBudget
                let gate = self.gate
                let result = try await Self.performFileWork {
                    let root = try VaultRoot(picked: picked, protecting: protecting)
                    return try await VaultSourceReview.prepare(in: root, taken: taken, byteBudget: bound) {
                        try await gate.waitForVaultWork()
                    }
                }
                try Task.checkCancellation()
                let plan = result.preparation
                let oversized = Set(plan.oversized)
                let unreadable = Set(plan.unreadable).subtracting(oversized)
                let unavailable = Set(plan.rejectedAttachments).subtracting(oversized).subtracting(unreadable)
                let skipped = Set(plan.skipped).subtracting(oversized).subtracting(unreadable).subtracting(unavailable)
                let unresolved = result.occurrences.values.reduce(0) { count, links in
                    count + links.filter { $0.targetNoteID == nil }.count
                }
                await refreshSources()
                try Task.checkCancellation()
                review = result
                preview = Preview(
                    notes: plan.notes.count, attachments: Set(plan.attachments.map(\.path)).count,
                    opaqueAssets: plan.opaque.count, renamedNotes: plan.conflicts.count, skipped: skipped.count,
                    mayDuplicate: sources.contains { !$0.complete && ($0.noteCount > 0 || $0.assetCount > 0) },
                    oversizedFiles: oversized.count, unreadableFiles: unreadable.count,
                    unavailableAttachments: unavailable.count, unresolvedLinks: unresolved)
                phase = .review
            } catch is CancellationError {
                reset()
            } catch {
                phase = .failed
            }
        }
        operation = work
        return work
    }

    @discardableResult
    func start(
        trustingText: Bool, verifyRecovery: @escaping @MainActor () async -> Bool
    ) -> Task<Void, Never>? {
        guard phase == .review else { return nil }
        trustChoice = trustingText
        return apply(verifyRecovery: verifyRecovery)
    }

    @discardableResult
    func retry(verifyRecovery: @escaping @MainActor () async -> Bool) -> Task<Void, Never>? {
        guard phase == .interrupted else { return nil }
        return apply(verifyRecovery: verifyRecovery)
    }

    func cancel() {
        if let operation {
            operation.cancel()
        } else {
            reset()
        }
    }

    private func apply(verifyRecovery: @escaping @MainActor () async -> Bool) -> Task<Void, Never>? {
        guard operation == nil, let review, let trustChoice,
            !review.preparation.notes.isEmpty || !review.preparation.opaque.isEmpty
        else { return nil }
        let previous = phase
        phase = .importing
        let work = Task(priority: .utility) {
            defer { operation = nil }
            guard await verifyRecovery() else {
                phase = previous
                return
            }
            do {
                try await waitForWork()
                let gate = self.gate
                let batch = try await Self.performFileWork {
                    try await review.verify(trustingText: trustChoice) { try await gate.waitForVaultWork() }
                }
                if !activeSource {
                    try await waitForWork()
                    try await store.beginVaultImport(sourceID: review.sourceID, displayLabel: sourceLabel, at: now())
                    activeSource = true
                }
                for entry in batch.notes.dropFirst(progress.notes) {
                    try await waitForWork()
                    try await store.importVaultNote(
                        entry.note, attachments: entry.attachments, at: now(),
                        waitForWork: { try await gate.waitForVaultWork() })
                    progress.notes += 1
                    VaultWorkTrace.count(.committed)
                }
                for entry in batch.assets.dropFirst(progress.opaqueAssets) {
                    try await waitForWork()
                    try await store.importVaultSourceAsset(
                        entry.asset, bytes: entry.bytes, waitForWork: { try await gate.waitForVaultWork() })
                    progress.opaqueAssets += 1
                }
                try await waitForWork()
                try await store.finishVaultImport(sourceID: review.sourceID)
                self.review = nil
                self.trustChoice = nil
                phase = .completed
            } catch VaultSourceReview.RevalidationError.sourceChanged {
                self.review = nil
                self.trustChoice = nil
                phase = .changed
            } catch {
                phase = .interrupted
            }
            await refreshSources()
            if activeSource { await libraryChanged() }
        }
        operation = work
        return work
    }

    private func reset() {
        phase = .idle
        preview = nil
        progress = Progress()
        activeSource = false
        review = nil
        trustChoice = nil
        sourceLabel = ""
    }

    private func waitForWork() async throws {
        try await gate.waitForVaultWork()
    }

    private nonisolated static func performFileWork<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        #if DEBUG
            let observer = VaultWorkTrace.observer
            let task = Task.detached(priority: .utility) {
                try await VaultWorkTrace.$observer.withValue(observer, operation: work)
            }
        #else
            let task = Task.detached(priority: .utility, operation: work)
        #endif
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

#if DEBUG
    extension VaultImportCoordinator {
        /// Fixed display state only. There is no selected folder, active job or source-store read.
        static func snapshot(_ phase: Phase, store: LocalStore) -> VaultImportCoordinator {
            let fixture = VaultImportCoordinator(store: store, gate: NotesWorkGate())
            fixture.snapshotOnly = true
            fixture.phase = phase
            if phase == .review {
                fixture.preview = Preview(
                    notes: 24, attachments: 6, opaqueAssets: 2, renamedNotes: 1, skipped: 2,
                    mayDuplicate: false, unresolvedLinks: 3)
            }
            if phase == .importing || phase == .interrupted {
                fixture.progress = Progress(notes: 12, opaqueAssets: 1)
            }
            return fixture
        }
    }
#endif
