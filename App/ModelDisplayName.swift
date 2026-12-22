import HaloCore

extension ModelSpec {
    /// The name onboarding and Diagnostics show (design.md D8); a model without one shows its repository name.
    nonisolated var displayName: String {
        switch id {
        case ModelRegistry.parakeetUltra.id: "Parakeet Ultra"
        case ModelRegistry.s1MiniQ4KM.id: "S1-mini"
        case ModelRegistry.parakeetV2.id: "Parakeet TDT v2"
        case ModelRegistry.sileroVad.id: "Silero VAD"
        case ModelRegistry.localVqe.id: "LocalVQE"
        case ModelRegistry.speakerSeparation.id: "Speaker separation"
        case ModelRegistry.parakeetCtc110m.id: "Parakeet CTC 110M"
        case ModelRegistry.qwen3Embedding.id: "Qwen3-Embedding 0.6B"
        case ModelRegistry.qwen4_35BA3B3bit.id: "Qwen4-35B-A3B (3-bit)"
        case ModelRegistry.qwen4_35BA3B.id: "Qwen4-35B-A3B (4-bit)"
        default: name
        }
    }
}

extension SpeechEngineID {
    /// The engine's name in Diagnostics and on the Try it hallmark.
    var displayName: String {
        switch self {
        case .ultra: ModelRegistry.parakeetUltra.displayName
        case .parakeetV2: ModelRegistry.parakeetV2.displayName
        case .appleSpeech: "Apple Speech"
        }
    }
}
