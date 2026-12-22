import Foundation
import HaloCore
import HaloData
import HaloModels
import Testing

@testable import Halo

/// The model loads while the question is typed (speed-up-answers D2).
@Suite @MainActor struct AskEarlyLoadTests {
    private struct NoService: AskStreamingService {
        func streamAsk(
            _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult { throw LLMServiceError.cancelled }
        func cancel(requestID: UUID) async {}
    }

    @Test func startingADraftLoadsTheModelOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        var model: AskRunner.Model? = .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        var loaded: [String] = []
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: NoService(), tier: .essentials),
            resolveModel: { model }, loadModelEarly: { loaded.append($0.id) })
        #expect(loaded.isEmpty)
        session.draft = "a"
        session.draft = "ab"
        #expect(loaded == [HardwareModelTiers.qwen4B])
        session.draft = ""
        #expect(loaded.count == 1)
        session.draft = "c"
        #expect(loaded.count == 2)
        model = nil
        session.draft = ""
        session.draft = "d"
        #expect(loaded.count == 2)
    }
}
