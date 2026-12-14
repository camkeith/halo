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
    /// A retry whose fake `status` answers reach its own latest status, as the client's do.
    init(speech: DictationTranscriber, status: @escaping @Sendable () async -> SpeechServiceStatus?) {
        let latest = LatestSpeechStatus()
        self.init(
            speech: speech, latest: latest,
            status: {
                let answer = await status()
                if let answer { await latest.note(answer) }
                return answer
            })
    }
}
