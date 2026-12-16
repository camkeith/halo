import Foundation
import HaloCore

/// The speech service's model host as dictation uses it (add-dictation-cleanup D9), the `DictationTranscriber`
/// pattern: `live` wraps the app's client, tests pass fakes.
public struct DictationCleaner: Sendable {
    public var generate: @Sendable (CleanupModelRequest) async throws -> CleanupModelReply

    public init(generate: @escaping @Sendable (CleanupModelRequest) async throws -> CleanupModelReply) {
        self.generate = generate
    }

    /// While `allowsModel()` is false (S1-mini's latest self-test failed) it answers `modelNotReady` without an XPC
    /// call, so `CleanupPipeline` takes the rules (add-model-self-test D10).
    public static func live(
        _ client: SpeechServiceClient, allowsModel: @escaping @Sendable () -> Bool = { true }
    ) -> DictationCleaner {
        DictationCleaner { request in
            guard allowsModel() else { return notReady }
            return try await client.cleanup(request)
        }
    }

    private static let notReady = CleanupModelReply(text: nil, failure: .modelNotReady, modelMilliseconds: nil)

    /// For callers that do not exercise the model: answers `modelNotReady`, so the model route takes the rules.
    public static let passThrough = DictationCleaner { _ in notReady }
}
