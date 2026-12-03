import FluidAudio
import HaloCore
import HaloSpeechEngine
import Testing

@Suite struct RoutingTests {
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
