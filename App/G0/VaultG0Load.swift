#if DEBUG
    import Darwin
    import Foundation
    import HaloCore
    import HaloData
    import HaloPlatform
    import Synchronization

    nonisolated final class VaultG0Meter: Sendable {
        struct WriterWait: Sendable {
            let stage: StaticString
            let cause: LocalStore.VaultJournalWait
            let timeMs: Double
        }

        private struct State {
            var steps: [(step: G0Line.VaultStep, file: String, line: Int)] = []
            var counters: [(VaultWorkCounter, Int, Double)] = []
            var exportCycle: Set<VaultWorkCounter>?
            var exportPublished = false
            var exchanges: [Double] = []
            var releasedMs: Double?
            var cleanupMs: [UUID: Int] = [:]
            var writerChecks = 0
            var writerWaits: [WriterWait] = []
        }

        private let start: ContinuousClock.Instant
        private let state = Mutex(State())

        init(start: ContinuousClock.Instant) { self.start = start }

        func milliseconds(at time: ContinuousClock.Instant) -> Double {
            SpinShared.milliseconds(start.duration(to: time))
        }

        func record(_ event: VaultWorkEvent) {
            state.withLock { state in
                switch event {
                case .step(let start, let end, let cpu, let file, let line):
                    let step = G0Line.VaultStep(
                        startMs: milliseconds(at: start), endMs: milliseconds(at: end), cpuMs: cpu)
                    state.steps.append((step, file, line))
                case .count(let counter, let amount, let time):
                    if amount > 0 { state.exportCycle?.insert(counter) }
                    state.counters.append((counter, amount, milliseconds(at: time)))
                case .exchange(let time):
                    state.exchanges.append(milliseconds(at: time))
                }
            }
        }

        func beginExportCycle() {
            state.withLock { state in
                if state.exportCycle?.contains(.published) == true { state.exportPublished = true }
                state.exportCycle = []
            }
        }

        func exportReady(requiring required: Set<VaultWorkCounter>) -> Bool {
            state.withLock {
                guard let cycle = $0.exportCycle else { return false }
                return $0.exportPublished && !cycle.contains(.published) && cycle.isSuperset(of: required)
            }
        }

        func exportProgress(_ counter: VaultWorkCounter) -> Bool {
            state.withLock { $0.exportCycle?.contains(counter) == true }
        }

        func writer(stage: StaticString, wait: LocalStore.VaultJournalWait?) {
            let event = wait.map { cause in
                let time: ContinuousClock.Instant
                switch cause {
                case .storeGate(_, _, _, let queuedAt, _): time = queuedAt
                case .databaseBusy: time = .now
                }
                return WriterWait(stage: stage, cause: cause, timeMs: milliseconds(at: time))
            }
            state.withLock { state in
                state.writerChecks += 1
                if let event { state.writerWaits.append(event) }
            }
        }

        func writerWaits() -> [WriterWait] {
            state.withLock { $0.writerWaits }
        }

        func cleanup(session: UUID, milliseconds: Int?) {
            state.withLock { $0.cleanupMs[session] = milliseconds }
        }

        func workReleased(at time: ContinuousClock.Instant) {
            state.withLock { state in
                if state.releasedMs == nil { state.releasedMs = milliseconds(at: time) }
            }
        }

        func resumedSteps() -> Int {
            state.withLock { state in
                guard let released = state.releasedMs else { return 0 }
                return state.steps.count { $0.step.startMs >= released }
            }
        }

        func stepDiagnostics(pair: Int, keyDown: Double) -> [String] {
            state.withLock { state in
                let released = state.releasedMs ?? .infinity
                return state.steps.compactMap { step, file, line in
                    guard step.startMs < released, step.startMs >= keyDown || step.cpuMs > 10 else { return nil }
                    return "g0 vault step pair=\(pair) source=\(file):\(line) startMs=\(step.startMs) "
                        + "keyDownMs=\(keyDown) cpuMs=\(step.cpuMs)\n"
                }
            }
        }

        func trial(
            plan: G0Plan, mode: G0VaultMode, trial: G0Trial, session: UUID, keyDown: Double, settled: Double,
            outcome: String, insertionMs: Int?
        ) -> G0Line.VaultTrial {
            state.withLock { state in
                var work: [String: Int] =
                    trial.underLoad
                    ? Dictionary(uniqueKeysWithValues: mode.counters.map { ($0.rawValue, 0) }) : [:]
                for (counter, amount, at) in state.counters where at < keyDown {
                    if let prior = work[counter.rawValue] { work[counter.rawValue] = prior + amount }
                }
                // An installed export can finish verification when the guard reopens.
                // Keep every earlier start and its full duration in the measured trial.
                let released = state.releasedMs ?? .infinity
                return G0Line.VaultTrial(
                    runID: plan.runID ?? "", pair: trial.pair,
                    condition: trial.underLoad ? plan.load : "idle",
                    mode: mode.rawValue, fixture: plan.fixtureIDs?[trial.fixture] ?? "",
                    fixtureSHA256: plan.fixtureSHA256?[trial.fixture] ?? "", outcome: outcome,
                    endToInsertMs: insertionMs, cleanupMs: state.cleanupMs[session],
                    writerChecks: state.writerChecks, writerWaits: state.writerWaits.count,
                    keyDownMs: keyDown, settledMs: settled,
                    steps: state.steps.filter { $0.step.startMs < released }.map(\.step).sorted {
                        $0.startMs < $1.startMs
                    },
                    work: work,
                    exchangeMs: state.exchanges.filter { $0 < released })
            }
        }
    }

    extension G0VaultMode {
        nonisolated var exportLeadIn: Set<VaultWorkCounter>? {
            switch self {
            case .history: [.markdownBytes, .acIdleChecks, .packBytes]
            case .jsonl: [.records, .jsonlBytes, .maxSizeAssets]
            case .import, .fresh, .managed: nil
            }
        }

        nonisolated var counters: [VaultWorkCounter] {
            switch self {
            case .import: [.scanned, .parsed, .indexed, .committed, .maxSizeAssets]
            case .fresh: [.markdownBytes, .published, .verified]
            case .managed: [.markdownBytes, .published, .verified, .retired]
            case .history: [.markdownBytes, .packBytes, .published, .verified, .acIdleChecks]
            case .jsonl: [.records, .jsonlBytes, .published, .verified, .maxSizeAssets]
            }
        }
    }

    /// The benchmark calls the normal import and export entry points over a single synthetic encrypted library.
    @MainActor final class VaultG0Load {
        private enum Failure: Error {
            case reviewDidNotStart
            case reviewDidNotPrepare(VaultImportCoordinator.Phase)
            case importDidNotStart(notes: Int, opaqueAssets: Int)
            case importDidNotComplete(VaultImportCoordinator.Phase)
            case exportDidNotStart
            case forgetConflict
        }

        let store: LocalStore
        let gate: NotesWorkGate
        private let mode: G0VaultMode
        private let root: URL
        private let library: URL
        private let source: URL
        private var job: Task<Void, Error>?
        private var producerEnded = false
        private var awaitingExport = false
        private var destinations: [URL] = []

        init(mode: G0VaultMode, gate: NotesWorkGate = NotesWorkGate()) throws {
            self.mode = mode
            self.gate = gate
            guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else {
                throw StoreError.fileSystem
            }
            defer { free(canonical) }
            root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
                .appending(path: "halo-vault-g0-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
            library = root.appending(path: "Library", directoryHint: .isDirectory)
            source = root.appending(path: "Input", directoryHint: .isDirectory)
            store = LocalStore(
                root: library, keys: MemoryKeyStore(), requiresNotesRecovery: true, independentDictationJournal: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        }

        func prepare() async throws {
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            guard let key = try await store.pendingVaultRecoveryKey() else { throw StoreError.recoveryRequired }
            try await store.confirmVaultRecovery(key: key)
            let now = Date()
            for index in 0..<8 {
                let body = "Synthetic fixture \(index). The team will review the notes on Thursday."
                try Data(body.utf8).write(to: source.appending(path: "Imported-\(index).md"))
                let id = try await store.createNote(title: "Fixture \(index)", body: body, at: now)
                _ = try await store.commitNote(
                    id: id, title: "Fixture \(index)", body: body + "\nA later update.", author: .owner,
                    at: now.addingTimeInterval(1))
            }
            _ = try await store.insertDictation(
                rawText: "Synthetic dictation for export.", cleanedText: nil, bundleID: nil, createdAt: now)
            if mode == .import || mode == .jsonl {
                let bytes = Data(repeating: 0xa3, count: LocalStore.vaultImportAssetByteLimit)
                if mode == .import {
                    try bytes.write(to: source.appending(path: "Board.canvas"))
                } else {
                    let asset = VaultSourceAsset(
                        id: UUID(), sourceID: "g0-fixture", entryID: "board", originalRelativeName: "Board.canvas",
                        kind: .canvas)
                    try await store.beginVaultImport(sourceID: asset.sourceID, at: now)
                    try await store.importVaultSourceAsset(asset, bytes: bytes)
                    try await store.finishVaultImport(sourceID: asset.sourceID)
                }
            }
        }

        func start(meter: VaultG0Meter) async throws {
            try await gate.waitForVaultWork()
            let managed = mode == .managed ? try await prepareManaged() : nil
            producerEnded = false
            awaitingExport = mode.exportLeadIn != nil
            job = Task(priority: mode == .history ? .background : .utility) {
                defer { producerEnded = true }
                // Keep the real workload making progress up to the key-down, even when one small cycle finishes.
                try await VaultWorkTrace.$observer.withValue({ meter.record($0) }) {
                    if mode == .import {
                        try await runImport()
                    } else {
                        try await runExports(managed: managed, meter: meter)
                    }
                }
            }
        }

        // Wait for a publication and eligible work in the next cycle so a slow
        // producer cannot turn a loaded leg into an idle one.
        func waitForExportLoad(
            meter: VaultG0Meter, deadline: ContinuousClock.Instant, refusal: () -> G0TargetRefusal?
        ) async throws {
            defer { awaitingExport = false }
            guard let required = mode.exportLeadIn else { throw Failure.exportDidNotStart }
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if let refusal = refusal() { throw refusal }
                if producerEnded {
                    try await job?.value
                    throw Failure.exportDidNotStart
                }
                if meter.exportReady(requiring: required) { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw Failure.exportDidNotStart
        }

        func stop() async throws {
            if let job {
                job.cancel()
                do {
                    try await job.value
                } catch is CancellationError {
                    // The fixture ended this leg.
                } catch VaultExportError.invalidated {
                    // The real dictation journal can invalidate a projection. Existing publication stays intact.
                }
                self.job = nil
            }
            try await gate.waitForVaultWork()
            let sources = try await store.vaultImportStatuses()
            for source in sources where mode == .import {
                if let preview = try await store.vaultForgetPreview(sourceID: source.sourceID) {
                    guard case .forgotten = try await store.forgetVaultSource(confirming: preview) else {
                        throw Failure.forgetConflict
                    }
                }
            }
            for directory in destinations { try FileManager.default.removeItem(at: directory) }
            destinations.removeAll()
        }

        func close() async {
            job?.cancel()
            gate.endFixture()
            _ = await job?.result
            await store.close()
            try? FileManager.default.removeItem(at: root)
        }

        private func runImport() async throws {
            let coordinator = VaultImportCoordinator(store: store, gate: gate)
            while !Task.isCancelled {
                try await gate.waitForVaultWork()
                guard let prepare = coordinator.prepare(picked: source, protecting: [library]) else {
                    throw Failure.reviewDidNotStart
                }
                await wait(for: prepare)
                try Task.checkCancellation()
                guard coordinator.phase == .review, let preview = coordinator.preview else {
                    throw Failure.reviewDidNotPrepare(coordinator.phase)
                }
                guard let apply = coordinator.start(trustingText: false, verifyRecovery: { true }) else {
                    throw Failure.importDidNotStart(notes: preview.notes, opaqueAssets: preview.opaqueAssets)
                }
                await wait(for: apply)
                try Task.checkCancellation()
                guard coordinator.phase == .completed else {
                    throw Failure.importDidNotComplete(coordinator.phase)
                }
            }
        }

        private func wait(for task: Task<Void, Never>) async {
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }

        private func prepareManaged() async throws -> URL {
            let destination = try nextDestination()
            let stale = try await store.createNote(
                title: "Managed Stale Fixture", body: "Retire this copy.", at: Date())
            _ = try await export(.obsidian(includeHistory: false), into: destination)
            try await store.deleteNoteNow(id: stale)
            return destination
        }

        private func runExports(managed: URL?, meter: VaultG0Meter) async throws {
            if mode == .history { try await waitForHistory() }
            var retried = false
            let selection: VaultExportSelection =
                mode == .jsonl ? .everything : .obsidian(includeHistory: mode == .history)
            while !Task.isCancelled {
                try await gate.waitForVaultWork()
                let destination = try managed ?? nextDestination()
                if mode.exportLeadIn != nil { meter.beginExportCycle() }
                do {
                    _ = try await export(selection, into: destination)
                } catch VaultExportError.invalidated
                    where awaitingExport && !retried && meter.exportProgress(mode.counters[0])
                {
                    // A late journal write can invalidate the generation before publication.
                    // Retry once through the normal export path, retaining all measured work.
                    retried = true
                }
            }
        }

        private func export(_ selection: VaultExportSelection, into destination: URL) async throws -> URL {
            let gate = self.gate
            return try await VaultExchange.export(
                selection, from: store, into: destination, protecting: [library], at: Date(),
                admitExchange: { gate.workAdmission.admitExchange() },
                waitForWork: { try await gate.waitForVaultWork() },
                waitForHistory: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try await self.waitForHistory()
                })
        }

        /// The shipping wait, so the measured AC and idle admission is the one the export panel uses. The
        /// benchmark runs no meeting.
        private func waitForHistory() async throws {
            let gate = self.gate
            try await VaultExchange.waitForHistoryReady(
                waitForWork: { try await gate.waitForVaultWork() }, meetingIsRecording: { false })
        }

        private func nextDestination() throws -> URL {
            let url = root.appending(path: "Output-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            destinations.append(url)
            return url
        }
    }
#endif
