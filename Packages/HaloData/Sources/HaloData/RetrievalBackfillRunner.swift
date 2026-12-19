import Foundation
import Synchronization

/// Runs the durable lexical projection queue only after the app admits background work.
@MainActor public final class RetrievalBackfillRunner {
    private let mayRun: @MainActor () -> Bool
    private let shouldPause: @Sendable () -> Bool
    private let advance: @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep
    private let sleep: @MainActor (Duration) async throws -> Void
    private let onError: @MainActor (any Error) -> Void
    private var cancelStep: (@Sendable () -> Void)?
    private var isRunning = false

    public convenience init(
        store: LocalStore, mayRun: @escaping @MainActor () -> Bool,
        shouldPause: @escaping @Sendable () -> Bool, graphNoteIndexer: (any GraphNoteMentionIndexing)? = nil,
        graphMeetingIndexer: (any GraphMeetingMentionIndexing)? = nil, onError: @escaping @MainActor (any Error) -> Void
    ) {
        self.init(
            mayRun: mayRun, shouldPause: shouldPause,
            advance: { admission in
                let retrieval = try await store.advanceRetrievalBackfill(mayProceed: admission)
                guard retrieval == .idle else { return retrieval }
                if let graphNoteIndexer {
                    let note = try await store.advanceGraphNoteWork(indexer: graphNoteIndexer, mayProceed: admission)
                    guard note == .idle else { return note }
                }
                if let graphMeetingIndexer {
                    return try await store.advanceGraphMeetingWork(indexer: graphMeetingIndexer, mayProceed: admission)
                }
                return .idle
            },
            sleep: { try await Task.sleep(for: $0) }, onError: onError)
    }

    init(
        mayRun: @escaping @MainActor () -> Bool, shouldPause: @escaping @Sendable () -> Bool,
        advance: @escaping @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep,
        sleep: @escaping @MainActor (Duration) async throws -> Void,
        onError: @escaping @MainActor (any Error) -> Void
    ) {
        self.mayRun = mayRun
        self.shouldPause = shouldPause
        self.advance = advance
        self.sleep = sleep
        self.onError = onError
    }

    /// Call before a meeting starts or resumes capture. The app's next admission check reads the meeting state.
    public func captureWillStart() {
        cancelStep?()
    }

    public func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        while !Task.isCancelled {
            let delay: Duration
            if mayRun(), !shouldPause() {
                let cancelled = Mutex(false)
                let task = Task(priority: Task.basePriority) { [advance, shouldPause] in
                    // SQLite calls admission on its own queue, outside this task's cancellation context.
                    try await advance { !cancelled.withLock { $0 } && !shouldPause() }
                }
                let cancel: @Sendable () -> Void = {
                    cancelled.withLock { $0 = true }
                    task.cancel()
                }
                cancelStep = cancel
                let result = await withTaskCancellationHandler {
                    await task.result
                } onCancel: {
                    cancel()
                }
                cancelStep = nil
                guard !Task.isCancelled else { return }
                switch result {
                case .success(.seeded), .success(.projected), .success(.stale):
                    await Task.yield()
                    continue
                case .success(.parked), .failure(is CancellationError):
                    delay = .seconds(2)
                case .success(.idle):
                    delay = .seconds(30)
                case .failure(let error):
                    if (error as? StoreError) == .notOpen { return }
                    onError(error)
                    delay = .seconds(60)
                }
            } else {
                delay = .seconds(10)
            }
            do {
                try await sleep(delay)
            } catch {
                return
            }
        }
    }
}
