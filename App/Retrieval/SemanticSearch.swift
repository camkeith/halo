import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Observation

/// Search by meaning with the optional Qwen3-Embedding model (add-context-retrieval D8).
nonisolated enum SemanticSearch {
    static let model = ModelRegistry.qwen3Embedding
    /// Half of the model's 1,024 dimensions lost no answers on the question set and halves the index. The floor drops
    /// most of what comes back for a question the library cannot answer, and few real answers.
    static let space = EmbeddingSpace(
        modelID: model.id, revision: model.revision, dimensions: 512, scheme: 1, floor: 0.45)
    /// Ask leaves out passages this much less similar than the closest one, so the prompt stays short and the first
    /// word comes sooner. The smallest margin that lost no answer on the development set.
    static let askMargin: Float = 0.15
    /// Two notes score higher than a question and its answer do. Picked by reading the development set's closest
    /// pairs, where no list of right answers exists.
    static let relatedFloor: Float = 0.55

    /// A passage's first line of prose, without headings, list marks or task boxes.
    static func firstLine(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { !$0.isEmpty && !$0.hasPrefix("#") } ?? lines.first ?? ""
        return String(line.replacing(/^(?:[-*+>]\s+|\d+[.)]\s+|\[[ xX]\]\s+)+/, with: "").prefix(200))
    }
}

/// Embeds in `HaloLLM.xpc`, where dictation holds every step back.
nonisolated struct ServiceEmbedder: PassageEmbedder {
    let client: LLMServiceClient
    let isAvailable: @MainActor @Sendable () -> Bool
    var space: EmbeddingSpace { SemanticSearch.space }

    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
        guard await isAvailable() else { throw CancellationError() }
        do {
            return try await client.embed(
                EmbeddingRequest(
                    spec: SemanticSearch.model, texts: texts, purpose: purpose, dimensions: space.dimensions))
        } catch {
            throw Self.isPause(error, cancelled: Task.isCancelled) ? CancellationError() : error
        }
    }

    /// Indexing tries again soon after a pause and waits a minute after a failure. A service that ends, as it does
    /// under critical memory pressure, reports `cancelled` too, and starting it again at once would not help.
    static func isPause(_ error: any Error, cancelled: Bool) -> Bool {
        if case LLMServiceError.notEnoughMemory = error { return true }
        return cancelled
    }
}

/// Keeps the library's vectors current while the model is installed, and says how far it is.
@MainActor @Observable final class SemanticLibrary {
    /// Nil until the model is ready and the library is open.
    private(set) var status: SearchIndexStatus?
    @ObservationIgnored private(set) var embedder: (any PassageEmbedder)!
    @ObservationIgnored private let resources: ResourceCoordinator
    @ObservationIgnored private let modelID: String
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    @ObservationIgnored private var store: LocalStore?
    @ObservationIgnored private var runner: RetrievalBackfillRunner?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var loggedPause: SearchIndexStatus.Pause??
    @ObservationIgnored private var loggedAt = ContinuousClock.now
    /// Clears the index after the model was removed. A new start waits for it.
    @ObservationIgnored private var removal: Task<Void, Never>?
    /// Whether the owner removed the model in Settings, also before the last launch. A model that only reads as
    /// missing, as each one does until its launch check, keeps its vectors.
    @ObservationIgnored private let wasRemoved: @MainActor () -> Bool

    init(
        client: LLMServiceClient, resources: ResourceCoordinator, isRecording: @escaping @MainActor () -> Bool,
        wasRemoved: @escaping @MainActor () -> Bool,
        memoryBytes: UInt64 = HardwareMemory.bytes ?? 0, modelID: String = SemanticSearch.model.id
    ) {
        self.modelID = modelID
        self.resources = resources
        self.isRecording = isRecording
        self.wasRemoved = wasRemoved
        // An 8 GB Mac runs no other model during a meeting (synthesis D9).
        let small = memoryBytes <= 8 * HardwareModelTiers.gibibyte
        embedder = ServiceEmbedder(
            client: client,
            isAvailable: { [weak self] in
                guard let self else { return false }
                return isReady && !(small && self.isRecording())
            })
        follow()
    }

    private var isReady: Bool {
        if case .ready = resources.readiness[modelID] { true } else { false }
    }

    func open(_ store: LocalStore) {
        self.store = store
        update()
    }

    /// The library closed: nothing may read it until `open` again.
    func close() {
        stop()
        store = nil
    }

    /// A meeting is about to record.
    func captureWillStart() { runner?.captureWillStart() }

    func refresh() async {
        // Counting takes a moment, and the index may have stopped meanwhile.
        guard let store, let task, let progress = try? await store.semanticProgress(), task == self.task else { return }
        status = SearchIndexStatus(indexed: progress.indexed, total: progress.total, pause: pause)
    }

    private var pause: SearchIndexStatus.Pause? {
        Self.pause(
            recording: isRecording(), onPower: VaultExchange.isOnACPower(),
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, idle: IdleCheck.isIdle())
    }

    /// Also logs each start and pause, and the counts about twice a minute until they stop changing.
    private func mayRun() -> Bool {
        let pause = pause
        if loggedPause != .some(pause) || ContinuousClock.now - loggedAt >= .seconds(30) {
            let changed = loggedPause != .some(pause)
            loggedPause = pause
            loggedAt = .now
            let before = status
            Task {
                await refresh()
                guard let status, changed || status.indexed != before?.indexed || status.total != before?.total
                else { return }
                let line = Self.logLine(status, pause: pause, displayAssertions: IdleCheck.displayAssertions())
                HaloLog.store.notice("\(line, privacy: .public)")
            }
        }
        return pause == nil
    }

    /// Counts and a reason, never what is indexed or which app keeps the display on.
    static func logLine(
        _ status: SearchIndexStatus, pause: SearchIndexStatus.Pause?, displayAssertions: Int
    ) -> String {
        "semantic index indexed=\(status.indexed) total=\(status.total) pause=\(pause?.rawValue ?? "none") "
            + "display=\(displayAssertions)"
    }

    static func pause(recording: Bool, onPower: Bool, lowPower: Bool, idle: Bool) -> SearchIndexStatus.Pause? {
        if recording { return .meeting }
        if !onPower { return .battery }
        if lowPower { return .lowPower }
        return idle ? nil : .inUse
    }

    private func follow() {
        withObservationTracking {
            _ = resources.readiness[modelID]
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.follow()
                self?.update()
            }
        }
    }

    private func update() {
        guard let store else { return }
        guard !isReady else { return start(store) }
        stop()
        if resources.readiness[modelID] == .missing, wasRemoved() {
            removal = Task { try? await store.useSemanticSpace(nil) }
        }
    }

    private func start(_ store: LocalStore) {
        guard task == nil else { return }
        let runner = RetrievalBackfillRunner(
            store: store, embedder: embedder, mayRun: { [weak self] in self?.mayRun() ?? false },
            shouldPause: resources.shouldPause,
            onError: { error in
                let reason = DictationHistory.reason(error)
                HaloLog.store.notice("semantic index failed reason=\(reason, privacy: .public)")
            })
        self.runner = runner
        // Not `.background`: XPC carries it into the service, where macOS held each batch back for seconds. Between
        // steps the dictation guard, the idle rules and the language model's turn still hold indexing back.
        task = Task(priority: .utility) { [weak self, removal] in
            await removal?.value
            // Without its row in the library nothing could be stored, so no text is embedded until it is there.
            var delay = Duration.seconds(5)
            while true {
                do {
                    try await store.useSemanticSpace(SemanticSearch.space)
                    break
                } catch is CancellationError {
                    return
                } catch {
                    let reason = DictationHistory.reason(error)
                    HaloLog.store.notice("semantic index failed reason=\(reason, privacy: .public)")
                }
                do { try await Task.sleep(for: delay) } catch { return }
                delay = min(delay * 2, .seconds(600))
            }
            await self?.refresh()
            await runner.run()
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        runner = nil
        status = nil
        loggedPause = nil
    }
}
