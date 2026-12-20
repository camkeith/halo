import Foundation
import HaloCore
import Synchronization

@testable import Halo

/// The language model service as a test scripts it: each request runs the next step, which may send events first. Like
/// the real client, a step never sees the caller's task cancelled: only `cancel(requestID:)` reaches it.
final class FakeModelService: ModelRequestService {
    typealias Send = @Sendable (LLMStreamEvent.Kind) -> Void
    typealias Step = @Sendable (LLMRequest, Send) async throws -> LLMResult

    private struct State {
        var steps: [Step]
        var outcomes: [SwitchOutcome]
        var requests: [LLMRequest] = []
        var activations: [ActivateRequest] = []
        var cancels: [UUID] = []
    }
    private let state: Mutex<State>

    init(_ steps: [Step], outcomes: [SwitchOutcome] = []) {
        state = Mutex(State(steps: steps, outcomes: outcomes))
    }

    var requests: [LLMRequest] { state.withLock { $0.requests } }
    /// The requests the caller told the service to stop, in order.
    var cancels: [UUID] { state.withLock { $0.cancels } }

    func cancel(requestID: UUID) async {
        state.withLock { $0.cancels.append(requestID) }
        CancelBoard.shared.cancel(requestID)
    }

    /// Ends every hanging step without recording a cancel, so a test whose cancel never arrived fails, not hangs.
    func endUnheard() {
        for request in requests { CancelBoard.shared.cancel(request.id) }
    }
    var activations: [ActivateRequest] { state.withLock { $0.activations } }

    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome {
        state.withLock { state in
            state.activations.append(activation)
            return state.outcomes.isEmpty ? .selected : state.outcomes.removeFirst()
        }
    }

    func generateStreaming(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult {
        let step: Step? = state.withLock { state in
            state.requests.append(generation)
            return state.steps.isEmpty ? nil : state.steps.removeFirst()
        }
        guard let step else { return .cancelled() }
        return try await Task.detached {
            try await step(generation) { onEvent(LLMStreamEvent(requestID: generation.id, sequence: 0, kind: $0)) }
        }.value
    }

    /// Streams `parts` and ends with all of them.
    static func reply(_ parts: String..., finish: LLMFinish = .stop) -> Step {
        { request, send in
            send(.phase(.prefill))
            send(.phase(.writing))
            for part in parts { send(.text(part)) }
            return result(parts.joined(), request, finish: finish)
        }
    }

    /// Sends `events`, then stays until the service is told to cancel this request.
    static func hang(_ events: LLMStreamEvent.Kind...) -> Step {
        { request, send in
            events.forEach(send)
            await CancelBoard.shared.wait(for: request.id)
            return .cancelled()
        }
    }

    static func deaf(_ gate: Gate, _ events: LLMStreamEvent.Kind...) -> Step {
        { request, send in
            events.forEach(send)
            await gate.wait()
            return result("<rewrite>Late</rewrite>", request)
        }
    }

    /// Until it opens, every `wait()` stays, cancelled or not.
    nonisolated final class Gate: Sendable {
        private let state = Mutex<(isOpen: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

        func wait() async {
            await withCheckedContinuation { continuation in
                let isOpen = state.withLock { state in
                    if !state.isOpen { state.waiting.append(continuation) }
                    return state.isOpen
                }
                if isOpen { continuation.resume() }
            }
        }

        func open() {
            let waiting = state.withLock { state in
                state.isOpen = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }
    }

    static func error(_ error: LLMServiceError) -> Step { { _, _ in throw error } }
    static var lost: Step { { _, _ in .cancelled() } }

    static func result(_ text: String, _ request: LLMRequest, finish: LLMFinish = .stop) -> LLMResult {
        var result = LLMResult.cancelled(modelID: request.expectedModelID ?? "")
        result.text = text
        result.finish = finish
        return result
    }
}

/// The service's side of a cancel: a request waits here until `cancel(requestID:)` names it, even one named first.
nonisolated final class CancelBoard: Sendable {
    static let shared = CancelBoard()

    private let state = Mutex<(cancelled: Set<UUID>, waiting: [UUID: CheckedContinuation<Void, Never>])>(([], [:]))

    func wait(for id: UUID) async {
        await withCheckedContinuation { continuation in
            let cancelled = state.withLock { state in
                if !state.cancelled.contains(id) { state.waiting[id] = continuation }
                return state.cancelled.contains(id)
            }
            if cancelled { continuation.resume() }
        }
    }

    func cancel(_ id: UUID) {
        let waiting = state.withLock { state in
            state.cancelled.insert(id)
            return state.waiting.removeValue(forKey: id)
        }
        waiting?.resume()
    }
}
