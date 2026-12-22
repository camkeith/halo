import Foundation
import HaloUI
import Testing

/// Settings › Dictation › Language with more than one language (add-writing-styles-and-languages D7).
@Suite struct LanguageSettingsStateTests {
    private typealias S = DictationSettingsViewState

    private static let languages = [
        S.Language(id: "en", name: "English", beta: false), S.Language(id: "de", name: "German", beta: false),
        S.Language(id: "es", name: "Spanish", beta: false), S.Language(id: "pl", name: "Polish", beta: true),
        S.Language(id: "ja", name: "Japanese", beta: true),
    ]

    private func state(
        _ main: String = "en", availability: S.LanguageAvailability = .ready, added: [S.AddedLanguage] = [],
        apps: [S.AppLanguage] = []
    ) -> S {
        S(
            languages: Self.languages, language: main, languageAvailability: availability, addedLanguages: added,
            appLanguages: apps)
    }

    @Test func oneLanguageReadsAsBefore() {
        let state = state()
        #expect(state.languageFooterText == "Halo writes in the language you choose. It doesn't guess.")
        #expect(state.languageLine == nil)
        #expect(state.addableLanguages.map(\.id) == ["de", "es", "pl", "ja"])
        #expect(state.ownLanguages.map(\.id) == ["en"])
    }

    @Test func severalLanguagesSayWhereToChoose() {
        let state = state(added: [S.AddedLanguage(id: "es", name: "Spanish")])
        #expect(
            state.languageFooterText
                == "Choose a language from the Halo menu or with the Switch language shortcut. Halo remembers it for "
                + "the app you are in. It doesn't guess.")
        #expect(state.addableLanguages.map(\.id) == ["de", "pl", "ja"])
        #expect(state.ownLanguages.map(\.id) == ["en", "es"])
    }

    @Test func everyLanguageAddedLeavesNothingToAdd() {
        let added = Self.languages.dropFirst().map { S.AddedLanguage(id: $0.id, name: $0.name) }
        #expect(state(added: added).addableLanguages.isEmpty)
    }

    @Test func anAddedLanguageSaysWhyItCannotRun() {
        func line(_ id: String, _ availability: S.LanguageAvailability, beta: Bool = false) -> String? {
            let name = Self.languages.first { $0.id == id }?.name ?? id
            return S.AddedLanguage(id: id, name: name, beta: beta, availability: availability).line
        }
        #expect(line("es", .ready) == nil)
        #expect(line("pl", .ready, beta: true) == "Beta: Halo hasn't measured its accuracy in Polish yet.")
        #expect(
            line("es", .notDownloaded(downloading: false))
                == "Spanish needs Parakeet Ultra, which isn't downloaded yet.")
        #expect(
            line("ja", .appleLocaleMissing)
                == "Japanese needs Apple's on-device speech model for Japanese, which isn't on this Mac yet.")
        #expect(line("es", .loading) == "Parakeet Ultra is starting on this Mac. Spanish works when it's ready.")
    }

    /// Download Models is offered once, wherever it is first needed.
    @Test func oneRowOffersTheDownload() {
        let missing = S.LanguageAvailability.notDownloaded(downloading: false)
        let german = S.AddedLanguage(id: "de", name: "German", availability: missing)
        let spanish = S.AddedLanguage(id: "es", name: "Spanish", availability: missing)
        let japanese = S.AddedLanguage(id: "ja", name: "Japanese", availability: .appleLocaleMissing)
        #expect(state(added: [japanese, german, spanish]).addedLanguageOfferingDownload == "de")
        #expect(state(added: [japanese]).addedLanguageOfferingDownload == nil)
        let mainMissing = state("es", availability: missing, added: [german])
        #expect(mainMissing.showsDownloadModels)
        #expect(mainMissing.addedLanguageOfferingDownload == nil)
        let running = S.AddedLanguage(
            id: "de", name: "German", availability: .notDownloaded(downloading: true))
        #expect(state(added: [running]).addedLanguageOfferingDownload == nil)
    }

    @Test func removeButtonsNameWhatTheyRemove() {
        #expect(S.AddedLanguage(id: "es", name: "Spanish").removeLabel == "Remove Spanish")
        #expect(
            S.AppLanguage(id: "net.whatsapp.WhatsApp", name: "WhatsApp", iconKey: "", language: "es").removeLabel
                == "Forget the language of WhatsApp")
    }

    /// Format lists shapes English alone, so it stays on while English is among the owner's languages.
    @Test func formatListsFollowsEveryLanguage() {
        #expect(!CleanupRowsState(language: "de", languageName: "German").listsEnabled)
        #expect(CleanupRowsState(language: "de", languageName: "German", alsoEnglish: true).listsEnabled)
        #expect(!CleanupRowsState(enabled: false, language: "de", alsoEnglish: true).listsEnabled)
    }
}
