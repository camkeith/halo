import Foundation
import HaloCore
import Observation

/// The language model service as a writing feature uses it: the public contract only. `LLMServiceClient` conforms.
nonisolated protocol ModelRequestService: Sendable {
    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome
    func generateStreaming(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult
    /// Stops a generation in the service. Cancelling the caller's task does not reach the service by itself.
    func cancel(requestID: UUID) async
}

extension LLMServiceClient: ModelRequestService {}

/// One feature's requests to the main model: waits until it may ask, selects the model, sends the request, and sends it
/// again when the service lost it (add-voice-commands 1.13a, taken out of add-meeting-notes).
@MainActor final class ModelRequest {
    struct Dependencies {
        var service: any ModelRequestService
        var model: @MainActor () -> MeetingSummaryModel
        /// A meeting is recording or paused. Nil for work that a person looks at: it never waits for a meeting.
        var isRecording: (@MainActor () -> Bool)?
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    enum Phase: Equatable {
        case waitingForRecording
        case waitingForModel
        case waitingForMemory
        /// The request goes out now, the first time or again: text from an earlier try no longer counts.
        case sending
        case service(LLMPhase)
    }

    enum Failure: Error {
        case noModel, unsuitableModel
        /// The ready main model is not one the caller's `approve` accepts.
        case notApproved
    }

    private static let memoryPoll = Duration.seconds(5)
    /// After a load that ran out of memory: the service may have read gigabytes for it, and Ask gets its turn.
    private static let loadPause = Duration.seconds(30)
    private let dependencies: Dependencies
    private let initiator: LoadInitiator
    /// A generation the service lost (it quit, or memory ran critically low) is asked for again this often.
    private let restarts: Int
    /// The last load found too little memory. A request that has to load holds up Ask while the service waits 30 s for
    /// memory, so until one succeeds the service is asked to load first: it says "queued" at once.
    private var isShortOfMemory = false

    /// `initiator` is `.background` for work nobody waits for: only that waits until there is memory. For the owner,
    /// too little memory is an error that names it.
    init(_ dependencies: Dependencies, initiator: LoadInitiator) {
        self.dependencies = dependencies
        self.initiator = initiator
        restarts = initiator == .background ? 2 : 1
    }

    /// Sends `request` when no meeting records and the main model is selected in the service. `onPhase` and `onEvent`
    /// run in order, and neither runs after this returns; the result is authoritative. `approve` sees the model the
    /// request will run on, once it is ready, and a false answer throws `Failure.notApproved` before anything is sent.
    func generate(
        _ request: LLMRequest, approve: (@MainActor (ModelSpec) -> Bool)? = nil,
        onPhase: @escaping @MainActor (Phase) -> Void,
        onText: (@MainActor (LLMStreamEvent.Kind) -> Void)? = nil
    ) async throws -> LLMResult {
        var attempt = 0
        func lost() async throws {
            attempt += 1
            guard attempt <= restarts else { throw LLMServiceError.cancelled }
            onPhase(.waitingForMemory)
            try await dependencies.sleep(Self.memoryPoll)
        }
        while true {
            try await waitForRecording(onPhase)
            let spec = try await readyModel(onPhase)
            if let approve, !approve(spec) { throw Failure.notApproved }
            let pause: Duration?
            do { pause = try await select(spec) } catch LLMServiceError.cancelled {
                // Critical memory pressure ends a load and the service with it.
                try Task.checkCancellation()
                try await lost()
                continue
            }
            if let pause {
                onPhase(.waitingForMemory)
                try await dependencies.sleep(pause)
                continue
            }
            onPhase(.sending)
            var request = request
            request.id = UUID()
            request.expectedModelID = spec.id
            let (events, continuation) = AsyncStream.makeStream(of: LLMStreamEvent.Kind.self)
            let streaming = Task {
                for await event in events where !Task.isCancelled {
                    if case .phase(let phase) = event { onPhase(.service(phase)) } else { onText?(event) }
                }
            }
            defer {
                continuation.finish()
                streaming.cancel()
            }
            let result: LLMResult
            let service = dependencies.service
            let sent = request
            try Task.checkCancellation()
            do {
                // The service writes on until it hears the cancel, holding the text and the GPU (add-voice-commands
                // build note 46).
                result = try await withTaskCancellationHandler {
                    try await service.generateStreaming(sent) { continuation.yield($0.kind) }
                } onCancel: {
                    Task { await service.cancel(requestID: sent.id) }
                }
            } catch let error as LLMServiceError where initiator == .background && Self.isMemory(error) {
                // Waiting is no failure, so it never uses up the restarts.
                isShortOfMemory = true
                streaming.cancel()
                onPhase(.waitingForMemory)
                try await dependencies.sleep(Self.loadPause)
                continue
            }
            try Task.checkCancellation()
            guard result.finish == .cancelled else {
                isShortOfMemory = false
                return result
            }
            streaming.cancel()
            try await lost()
        }
    }

    private func waitForRecording(_ onPhase: @MainActor (Phase) -> Void) async throws {
        guard let isRecording = dependencies.isRecording, isRecording() else { return }
        onPhase(.waitingForRecording)
        for await waits in Observations({ [model = dependencies.model] in
            isRecording() && !model().isUnsuitable
        }) where !waits { break }
        try Task.checkCancellation()
    }

    private func readyModel(_ onPhase: @MainActor (Phase) -> Void) async throws -> ModelSpec {
        if case .ready(let spec) = dependencies.model() { return spec }
        onPhase(.waitingForModel)
        for await model in Observations({ [model = dependencies.model] in model() }) {
            switch model {
            case .ready(let spec): return spec
            case .missing: throw Failure.noModel
            case .unsuitable: throw Failure.unsuitableModel
            case .preparing: continue
            }
        }
        throw CancellationError()
    }

    /// The service forgets its selection when it exits, so every request names the main model first. An idle service
    /// only records it; the generation loads it. Returns how long to wait when there is too little memory.
    private func select(_ spec: ModelSpec) async throws -> Duration? {
        try Task.checkCancellation()
        let outcome = try await dependencies.service.activate(
            ActivateRequest(spec: spec, initiator: initiator, loadNow: isShortOfMemory))
        try Task.checkCancellation()
        switch outcome {
        case .ready, .selected: return nil
        case .queued(let needed, let free):
            guard initiator == .background else {
                throw LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: free)
            }
            return Self.memoryPoll
        case .refused(let error) where initiator == .background && Self.isMemory(error): return Self.loadPause
        case .refused(let error): throw error
        }
    }

    static func isMemory(_ error: LLMServiceError) -> Bool {
        switch error {
        case .notEnoughMemory, .loadFailed("memory"): true
        default: false
        }
    }
}
