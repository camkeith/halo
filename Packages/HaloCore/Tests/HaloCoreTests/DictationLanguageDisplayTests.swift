import Foundation
import HaloCore
import Testing

@Suite struct DictationLanguageDisplayTests {
    @Test func theNameFollowsTheLocale() {
        #expect(DictationLanguage.es.displayName(locale: Locale(identifier: "en_US")) == "Spanish")
        #expect(DictationLanguage.es.displayName(locale: Locale(identifier: "de_DE")) == "Spanisch")
        #expect(DictationLanguage.de.displayName(locale: Locale(identifier: "fr_FR")) == "Allemand")
    }

    @Test func everyLanguageHasATwoLetterCodeOfItsOwn() {
        let codes = DictationLanguage.allCases.map(\.code)
        #expect(codes.allSatisfy { $0.count == 2 && $0 == $0.uppercased() })
        #expect(Set(codes).count == codes.count)
        #expect(DictationLanguage.zh.code == "ZH")
    }
}
