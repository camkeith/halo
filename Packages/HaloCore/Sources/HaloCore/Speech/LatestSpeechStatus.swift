import Observation

/// The speech service's latest status, the one copy every reader in the app uses (add-model-self-test D9).
/// `SpeechServiceClient` writes each answer here before its caller gets it, so a status read for one reader (the
/// launch, Settings, Diagnostics, onboarding, a retry or a model check) reaches all of them.
@MainActor @Observable public final class LatestSpeechStatus {
    /// Nil until the service answers.
    public private(set) var value: SpeechServiceStatus?

    public nonisolated init() {}

    public func note(_ status: SpeechServiceStatus) {
        if status != value { value = status }
    }
}
