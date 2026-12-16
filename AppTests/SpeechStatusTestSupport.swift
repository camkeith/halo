import HaloCore
import HaloPlatform

@testable import Halo

extension LatestSpeechStatus {
    /// `ask`, whose answer is noted here as `SpeechServiceClient` notes its own.
    nonisolated func noting(
        _ ask: @escaping @Sendable () async throws -> SpeechServiceStatus
    ) -> @Sendable () async throws -> SpeechServiceStatus {
        {
            let status = try await ask()
            await self.note(status)
            return status
        }
    }
}

extension DictationRetry {
    /// A retry whose fake `status` answers reach its own latest status, as the client's do. `checks` and `choice` are
    /// what `SpeechRoute` decides from besides it, as `ModelSelfTests.speechRoute` does.
    init(
        speech: DictationTranscriber, checks: [SpeechEngineID: SpeechEngineCheck] = [:],
        choice: SpeechEngineID? = nil, status: @escaping @Sendable () async -> SpeechServiceStatus?
    ) {
        let latest = LatestSpeechStatus()
        self.init(
            speech: speech, latest: latest,
            status: {
                let answer = await status()
                if let answer { await latest.note(answer) }
                return answer
            },
            route: { SpeechRoute(language: $0, choice: choice, status: latest.value, checks: checks) })
    }
}
