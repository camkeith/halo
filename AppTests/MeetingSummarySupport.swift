import Foundation
import HaloCore
import HaloData
import Synchronization

@testable import Halo

extension LocalStore {
    /// A finished meeting with one segment per turn, written the way the final pass writes one.
    func finishedMeeting(
        title: String? = "Planning", at date: Date, turns: [(track: MeetingTrack, text: String)]
    ) async throws -> String {
        var clock = 0
        var tracks: [MeetingTrack: [LiveTranscriptSegment]] = [:]
        for turn in turns {
            let length = max(1, turn.text.split(separator: " ").count) * 400
            tracks[turn.track, default: []].append(
                LiveTranscriptSegment(startMilliseconds: clock, endMilliseconds: clock + length, text: turn.text))
            clock += length + 200
        }
        let id = try await createMeeting(
            createdAt: date, title: title, sourceApp: nil, inPerson: false, language: "en", calendarSeriesKey: nil,
            occurrenceDate: nil, calendarProof: nil)
        try await setMeetingState(
            id: id, .processing, endedAt: date.addingTimeInterval(Double(clock) / 1_000), durationMs: clock,
            autoStopReason: nil)
        try await commitFinalTranscript(
            id: id,
            tracks: tracks.mapValues {
                MeetingTranscript(segments: $0, engine: .ultra, audioMilliseconds: clock, decodeMilliseconds: 1)
            })
        return id
    }
}

/// The language model service as a test drives it: each request gets the next scripted step.
final class FakeSummaryService: ModelRequestService {
    enum Step: Sendable {
        case reply(String)
        case phases([LLMPhase], then: String)
        case cancelled
        case error(LLMServiceError)
        /// Stays in this phase until the service is told to cancel the request.
        case hang(LLMPhase)
    }

    private struct State {
        var steps: [Step]
        var requests: [LLMRequest] = []
        var activations: [ActivateRequest] = []
        var outcomes: [SwitchOutcome] = []
        var cancels: [UUID] = []
    }
    private let state: Mutex<State>

    init(_ steps: [Step], outcomes: [SwitchOutcome] = []) {
        state = Mutex(State(steps: steps, outcomes: outcomes))
    }

    var requests: [LLMRequest] { state.withLock { $0.requests } }
    /// The requests the summarizer told the service to stop.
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
        var done = LLMResult.cancelled(modelID: generation.expectedModelID ?? "")
        // The review of the written lines finds nothing wrong.
        if generation.messages.first?.content.hasPrefix("You check notes") == true {
            done.text = (1...40).map { "{\"note\":\($0),\"ok\":true}" }.joined(separator: "\n")
            done.finish = .stop
            return done
        }
        let step = state.withLock { state in
            state.requests.append(generation)
            return state.steps.isEmpty ? .cancelled : state.steps.removeFirst()
        }
        func send(_ phase: LLMPhase) {
            onEvent(LLMStreamEvent(requestID: generation.id, sequence: 0, kind: .phase(phase)))
        }
        switch step {
        case .reply(let text):
            done.text = text
            done.finish = .stop
        case .phases(let phases, let text):
            phases.forEach(send)
            done.text = text
            done.finish = .stop
        case .cancelled: break
        case .error(let error): throw error
        case .hang(let phase):
            send(phase)
            await CancelBoard.shared.wait(for: generation.id)
        }
        return done
    }
}
