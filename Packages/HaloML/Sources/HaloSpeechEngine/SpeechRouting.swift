import FluidAudio
import HaloCore

/// The Apple locale and the FluidAudio hint per language. The engine table itself is
/// `SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)` in `HaloCore` (add-permissions-onboarding D3).
public enum SpeechRouting {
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
