import Foundation
import HaloCore

/// The speech service's model host as dictation uses it (add-dictation-cleanup D9), the `DictationTranscriber`
/// pattern: `live` wraps the app's client, tests pass fakes.
public struct DictationCleaner: Sendable {
    public var generate: @Sendable (CleanupModelRequest) async throws -> CleanupModelReply

    public init(generate: @escaping @Sendable (CleanupModelRequest) async throws -> CleanupModelReply) {
        self.generate = generate
    }

    public static func live(_ client: SpeechServiceClient) -> DictationCleaner {
        DictationCleaner { try await client.cleanup($0) }
    }

    /// For callers that do not exercise the model: answers `modelNotReady`, so the model route takes the rules.
    public static let passThrough = DictationCleaner { _ in
        CleanupModelReply(text: nil, failure: .modelNotReady, modelMilliseconds: nil)
    }
}
