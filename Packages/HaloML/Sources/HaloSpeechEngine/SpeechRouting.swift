import FluidAudio
import HaloCore

/// Which engine serves a language, evaluated once at `beginSession` (add-speech-service D4). There is no detection:
/// every session names its language.
public enum SpeechRouting {
    /// The D4 table: English falls Ultra, v2, Apple; de, fr, es, pt, it fall Ultra, Apple; the other Ultra languages
    /// have only Ultra; ja and zh have only Apple. Nil means `noEngine`.
    public static func engine(
        for language: DictationLanguage, ultra: SpeechEngineState, v2: SpeechEngineState,
        appleLanguages: Set<DictationLanguage>
    ) -> SpeechEngineID? {
        let apple: SpeechEngineID? = appleLanguages.contains(language) ? .appleSpeech : nil
        switch language {
        case .en:
            if ultra == .ready { return .ultra }
            if v2 == .ready { return .parakeetV2 }
            return apple
        case .de, .fr, .es, .pt, .it:
            return ultra == .ready ? .ultra : apple
        case .ja, .zh:
            return apple
        default:
            return ultra == .ready ? .ultra : nil
        }
    }

    /// The one Apple `SpeechTranscriber` locale per language; nil where Halo has no Apple fallback.
    public static func appleLocaleIdentifier(for language: DictationLanguage) -> String? {
        switch language {
        case .en: "en-US"
        case .de: "de-DE"
        case .fr: "fr-FR"
        case .es: "es-ES"
        case .pt: "pt-BR"
        case .it: "it-IT"
        case .ja: "ja-JP"
        case .zh: "zh-CN"
        default: nil
        }
    }

    /// FluidAudio's script filter hint for Ultra. French gets none: its hint also blocks English function words,
    /// which could drop real words in code-switched French (D4, open question 5). ja and zh never reach Parakeet.
    public static func languageHint(for language: DictationLanguage) -> Language? {
        guard language.isUltraLanguage, language != .fr else { return nil }
        return Language(rawValue: language.rawValue)
    }
}
