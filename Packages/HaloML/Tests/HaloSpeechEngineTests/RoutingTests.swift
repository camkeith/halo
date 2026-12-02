import FluidAudio
import HaloCore
import HaloSpeechEngine
import Testing

@Suite struct RoutingTests {
    private let failed = SpeechEngineState.failed(description: "x")
    private let allApple = Set(DictationLanguage.allCases)

    private func route(
        _ language: DictationLanguage, ultra: SpeechEngineState, v2: SpeechEngineState = .notInstalled,
        apple: Set<DictationLanguage> = []
    ) -> SpeechEngineID? {
        SpeechRouting.engine(for: language, ultra: ultra, v2: v2, appleLanguages: apple)
    }

    @Test func englishFallsUltraThenV2ThenAppleThenNothing() {
        #expect(route(.en, ultra: .ready, v2: .ready, apple: [.en]) == .ultra)
        #expect(route(.en, ultra: .loading, v2: .ready, apple: [.en]) == .parakeetV2)
        #expect(route(.en, ultra: failed, v2: .notInstalled, apple: [.en]) == .appleSpeech)
        #expect(route(.en, ultra: .notInstalled, v2: .loading, apple: [.de]) == nil)
    }

    @Test(arguments: [DictationLanguage.de, .fr, .es, .pt, .it])
    func appleBackedLanguagesFallUltraThenApple(_ language: DictationLanguage) {
        #expect(route(language, ultra: .ready, v2: .ready, apple: [language]) == .ultra)
        #expect(route(language, ultra: failed, v2: .ready, apple: [language]) == .appleSpeech)
        #expect(route(language, ultra: .loading, v2: .ready, apple: [.en]) == nil)
    }

    @Test func germanWithUltraFailedGoesToApple() {
        #expect(route(.de, ultra: failed, apple: [.de]) == .appleSpeech)
    }

    @Test func ultraOnlyLanguagesHaveNoFallback() {
        let ultraOnly = DictationLanguage.allCases.filter {
            $0.isUltraLanguage && ![.en, .de, .fr, .es, .pt, .it].contains($0)
        }
        #expect(ultraOnly.count == 19)
        for language in ultraOnly {
            #expect(route(language, ultra: .ready, v2: .ready, apple: allApple) == .ultra)
            #expect(route(language, ultra: .loading, v2: .ready, apple: allApple) == nil)
        }
        #expect(route(.nl, ultra: .loading, v2: .ready, apple: allApple) == nil)
    }

    @Test(arguments: [DictationLanguage.ja, .zh])
    func japaneseAndChineseNeverReachParakeet(_ language: DictationLanguage) {
        #expect(route(language, ultra: .ready, v2: .ready, apple: allApple) == .appleSpeech)
        #expect(route(language, ultra: .ready, v2: .ready, apple: [.en]) == nil)
    }

    @Test func appleLocalesAreOnePerLanguage() {
        let expected: [DictationLanguage: String] = [
            .en: "en-US", .de: "de-DE", .fr: "fr-FR", .es: "es-ES", .pt: "pt-BR", .it: "it-IT", .ja: "ja-JP",
            .zh: "zh-CN",
        ]
        for language in DictationLanguage.allCases {
            #expect(SpeechRouting.appleLocaleIdentifier(for: language) == expected[language])
        }
    }

    @Test func languageHintCoversUltraLanguagesExceptFrench() {
        let hinted = DictationLanguage.allCases.filter { SpeechRouting.languageHint(for: $0) != nil }
        #expect(hinted.count == 24)
        for language in hinted {
            #expect(language.isUltraLanguage)
            #expect(SpeechRouting.languageHint(for: language)?.rawValue == language.rawValue)
        }
        for language in [DictationLanguage.fr, .ja, .zh] {
            #expect(SpeechRouting.languageHint(for: language) == nil)
        }
    }

    @Test func parakeetRunsOnTheCpuAndNeuralEngineOnly() {
        #expect(ParakeetBackend.configuration().computeUnits == .cpuAndNeuralEngine)
    }

    @Test func enginesMapToUltraAndV2Only() {
        #expect(ParakeetBackend.asrVersion(for: .ultra) == .ultra)
        #expect(ParakeetBackend.asrVersion(for: .parakeetV2) == .v2)
        #expect(ParakeetBackend.asrVersion(for: .appleSpeech) == nil)
    }
}
