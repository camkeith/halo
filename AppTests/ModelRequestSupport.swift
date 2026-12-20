import Foundation
import HaloCore
import Synchronization

@testable import Halo

/// The language model service as a test scripts it: each request runs the next step, which may send events first.
final class FakeModelService: ModelRequestService {
    typealias Send = @Sendable (LLMStreamEvent.Kind) -> Void
    typealias Step = @Sendable (LLMRequest, Send) async throws -> LLMResult

    private struct State {
        var steps: [Step]
        var outcomes: [SwitchOutcome]
        var requests: [LLMRequest] = []
        var activations: [ActivateRequest] = []
    }
    private let state: Mutex<State>

    init(_ steps: [Step], outcomes: [SwitchOutcome] = []) {
        state = Mutex(State(steps: steps, outcomes: outcomes))
    }

    var requests: [LLMRequest] { state.withLock { $0.requests } }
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
        return try await step(generation) {
            onEvent(LLMStreamEvent(requestID: generation.id, sequence: 0, kind: $0))
        }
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

    /// Sends `events`, then stays until the request is cancelled.
    static func hang(_ events: LLMStreamEvent.Kind...) -> Step {
        { _, send in
            events.forEach(send)
            try? await Task.sleep(for: .seconds(600))
            return .cancelled()
        }
    }

    /// Sends `events`, then answers only when `gate` opens: a service that never hears the cancel.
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
