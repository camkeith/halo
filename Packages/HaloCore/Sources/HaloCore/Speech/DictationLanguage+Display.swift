import Foundation

extension DictationLanguage {
    /// The two-letter code the floating bar and the notch show with more than one language, "EN"
    /// (add-writing-styles-and-languages D7).
    public var code: String { rawValue.uppercased() }

    /// The language's name in `locale`, capitalized as Settings lists it: "Spanish".
    public func displayName(locale: Locale = .current) -> String {
        (locale.localizedString(forLanguageCode: rawValue) ?? rawValue).capitalized(with: locale)
    }
}
