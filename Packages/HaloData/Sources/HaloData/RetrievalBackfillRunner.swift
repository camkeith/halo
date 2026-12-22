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
    private let mayRunForOwner: @MainActor () -> Bool
    private let advanceGraph: @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep
    private var ownerSteps = 0
    private var nap: Task<Void, any Error>?
    /// Steps apart, so the page the owner is looking at can read between two writes.
    private static let ownerPace = Duration.milliseconds(100)

    public convenience init(
        store: LocalStore, mayRun: @escaping @MainActor () -> Bool,
        mayRunForOwner: @escaping @MainActor () -> Bool = { false },
        shouldPause: @escaping @Sendable () -> Bool, graphNoteIndexer: (any GraphNoteMentionIndexing)? = nil,
        graphMeetingIndexer: (any GraphMeetingMentionIndexing)? = nil, onError: @escaping @MainActor (any Error) -> Void
    ) {
        let meetingFirst = Mutex(false)
        self.init(
            mayRun: mayRun, shouldPause: shouldPause, mayRunForOwner: mayRunForOwner,
            advanceGraph: { admission in
                // Notes and meetings take turns, so a long list of one never hides the other.
                let first = meetingFirst.withLock { value in
                    value.toggle()
                    return value
                }
                for meeting in [first, !first] {
                    let step: RetrievalBackfillStep
                    if meeting, let graphMeetingIndexer {
                        step = try await store.advanceGraphMeetingWork(
                            indexer: graphMeetingIndexer, mayProceed: admission)
                    } else if !meeting, let graphNoteIndexer {
                        step = try await store.advanceGraphNoteWork(indexer: graphNoteIndexer, mayProceed: admission)
                    } else {
                        continue
                    }
                    if step != .idle { return step }
                }
                return .idle
            },
            advance: { admission in
                let retrieval = try await Self.notInBackground {
                    try await store.advanceRetrievalBackfill(mayProceed: admission)
                }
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
        mayRunForOwner: @escaping @MainActor () -> Bool = { false },
        advanceGraph: @escaping @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep = {
            _ in .idle
        },
        advance: @escaping @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep,
        sleep: @escaping @MainActor (Duration) async throws -> Void,
        onError: @escaping @MainActor (any Error) -> Void
    ) {
        self.mayRun = mayRun
        self.shouldPause = shouldPause
        self.mayRunForOwner = mayRunForOwner
        self.advanceGraph = advanceGraph
        self.advance = advance
        self.sleep = sleep
        self.onError = onError
    }

    /// The word index holds the library while it writes. At background priority macOS can hold that write back, and a
    /// save then waits behind it, so it runs at utility priority at least. Reading names stays in the background.
    static func notInBackground<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let task = Task(priority: max(.utility, Task.basePriority ?? .utility)) { try await work() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Call before a meeting starts or resumes capture. The app's next admission check reads the meeting state.
    public func captureWillStart() {
        cancelStep?()
    }

    /// The owner is looking at People, the Inbox or an empty Graph, or just named someone. Reads up to `steps` blocks
    /// for names now, on battery and while the Mac is in use, but never during a recording or a dictation.
    public func ownerIsWaiting(steps: Int) {
        ownerSteps = max(ownerSteps, steps)
        nap?.cancel()
    }

    public func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        while !Task.isCancelled {
            let delay: Duration
            let background = mayRun()
            let owner = ownerSteps > 0 && mayRunForOwner()
            if background || owner, !shouldPause() {
                let cancelled = Mutex(false)
                let task = Task(priority: owner ? .utility : Task.basePriority) {
                    [advance = owner ? advanceGraph : advance, shouldPause] in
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
                if owner { ownerSteps -= 1 }
                switch result {
                case .success(.seeded), .success(.projected), .success(.stale):
                    if owner {
                        delay = Self.ownerPace
                        break
                    }
                    await Task.yield()
                    continue
                case .success(.parked), .failure(is CancellationError):
                    delay = .seconds(2)
                case .success(.idle):
                    if owner {
                        ownerSteps = 0
                        delay = .seconds(2)
                    } else {
                        delay = .seconds(30)
                    }
                case .failure(let error):
                    if (error as? StoreError) == .notOpen { return }
                    onError(error)
                    delay = .seconds(60)
                }
            } else {
                delay = .seconds(10)
            }
            let steps = ownerSteps
            // Asked while a background step ran: do not sleep first.
            if !owner, steps > 0, mayRunForOwner(), !shouldPause() { continue }
            do {
                try await rest(delay)
            } catch {
                // Only a new request from the owner wakes the runner early.
                guard !Task.isCancelled, ownerSteps > steps else { return }
            }
        }
    }

    private func rest(_ delay: Duration) async throws {
        let task = Task { [sleep] in try await sleep(delay) }
        nap = task
        defer { nap = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
