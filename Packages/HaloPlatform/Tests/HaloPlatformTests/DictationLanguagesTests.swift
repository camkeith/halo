import Foundation
import HaloCore
import HaloPlatform
import Testing

/// The main language, the added ones and the language remembered per app (add-writing-styles-and-languages D7).
@MainActor
struct DictationLanguagesTests {
    /// A fresh suite per test, removed at the end; never the app's real domain.
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.languages.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    /// The app in front, as a test moves it.
    @MainActor private final class Front { var app: String? = DictationLanguagesTests.whatsApp }

    private let suite = Suite()
    private static let whatsApp = "net.whatsapp.WhatsApp"
    private static let mail = "com.apple.mail"

    private func settings() -> DictationSettings {
        DictationSettings(defaults: suite.defaults, globe: { .doNothing })
    }

    /// English with Spanish added.
    private func bilingual() -> DictationSettings {
        let settings = settings()
        settings.addLanguage(.es)
        return settings
    }

    @Test func oneLanguageWorksAsBefore() {
        let settings = settings()
        #expect(settings.languages == [.en])
        #expect(!settings.usesSeveralLanguages)
        #expect(settings.shownLanguage == nil)
        settings.frontApp = { Self.whatsApp }
        settings.language = .de
        #expect(settings.mainLanguage == .de)
        #expect(settings.language == .de)
        #expect(settings.languages == [.de])
        #expect(suite.defaults.string(forKey: DictationSettings.Key.language) == "de")
    }

    @Test func anAppKeepsItsLanguageAndTheOthersUseTheMainOne() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        #expect(settings.language(for: Self.whatsApp) == .es)
        #expect(settings.language(for: Self.mail) == .en)
        #expect(settings.language(for: nil) == .en)
        // The choice survives a relaunch.
        #expect(self.settings().language(for: Self.whatsApp) == .es)
    }

    /// What the controller reads at key-down: the language of the app in front then.
    @Test func theLanguageInUseFollowsTheAppInFront() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        let front = Front()
        settings.frontApp = { front.app }
        #expect(settings.language == .es)
        #expect(settings.shownLanguage == .es)
        front.app = Self.mail
        #expect(settings.language == .en)
        #expect(settings.shownLanguage == .en)
        front.app = nil
        #expect(settings.language == .en)
    }

    @Test func choosingTheMainLanguageForgetsTheApp() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        settings.choose(.en, for: Self.whatsApp)
        #expect(settings.appLanguages.isEmpty)
        // The app follows the main language again, also when that changes.
        settings.setMainLanguage(.es)
        #expect(settings.language(for: Self.whatsApp) == .es)
    }

    @Test func aNewMainLanguageMovesOnlyAppsWithoutARow() {
        let settings = bilingual()
        settings.addLanguage(.de)
        settings.choose(.es, for: Self.whatsApp)
        settings.setMainLanguage(.de)
        #expect(settings.language(for: Self.mail) == .de)
        #expect(settings.language(for: Self.whatsApp) == .es)
    }

    @Test func anAddedLanguageThatBecomesMainSwapsPlaces() {
        let settings = bilingual()
        settings.addLanguage(.fr)
        settings.setMainLanguage(.es)
        #expect(settings.languages == [.es, .en, .fr])
        #expect(self.settings().languages == [.es, .en, .fr])
    }

    @Test func aNewLanguageReplacesTheMainOneAndItsRows() {
        let settings = bilingual()
        settings.setMainLanguage(.es)
        settings.choose(.en, for: Self.mail)
        // English is only an added language now. German takes Spanish's place.
        settings.setMainLanguage(.de)
        #expect(settings.languages == [.de, .en])
        #expect(settings.language(for: Self.mail) == .en)
        settings.choose(.de, for: Self.whatsApp)
        #expect(settings.appLanguages == [Self.mail: .en])
    }

    @Test func removingALanguageForgetsItsApps() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        settings.removeLanguage(.es)
        #expect(settings.languages == [.en])
        #expect(settings.appLanguages.isEmpty)
        #expect(settings.language(for: Self.whatsApp) == .en)
        // The main language is not an added one, so there is nothing to remove.
        settings.removeLanguage(.en)
        #expect(settings.languages == [.en])
    }

    @Test func addingIsOnceAndNeverTheMainLanguage() {
        let settings = bilingual()
        settings.addLanguage(.es)
        settings.addLanguage(.en)
        #expect(settings.otherLanguages == [.es])
    }

    @Test func aLanguageThatWasNotAddedIsNotRemembered() {
        let settings = bilingual()
        settings.choose(.fr, for: Self.whatsApp)
        #expect(settings.appLanguages.isEmpty)
        #expect(settings.language(for: Self.whatsApp) == .en)
    }

    @Test func undoRestoresARowAndTheAbsenceOfOne() {
        let settings = bilingual()
        settings.addLanguage(.de)
        let first = settings.choose(.es, for: Self.whatsApp)
        let second = settings.choose(.de, for: Self.whatsApp)
        settings.restore(second)
        #expect(settings.appLanguages == [Self.whatsApp: .es])
        settings.restore(first)
        #expect(settings.appLanguages.isEmpty)
    }

    @Test func undoOfALanguageRemovedMeanwhileFollowsTheMainOne() {
        let settings = bilingual()
        settings.addLanguage(.de)
        settings.choose(.es, for: Self.whatsApp)
        let change = settings.choose(.de, for: Self.whatsApp)
        settings.removeLanguage(.es)
        settings.restore(change)
        #expect(settings.appLanguages.isEmpty)
    }

    @Test func withNoAppInFrontTheChoiceSetsTheMainLanguageAndUndoBringsItBack() {
        let settings = bilingual()
        let change = settings.choose(.es, for: nil)
        #expect(settings.languages == [.es, .en])
        settings.restore(change)
        #expect(settings.languages == [.en, .es])
        // A language the owner does not dictate in changes nothing.
        settings.choose(.fr, for: nil)
        #expect(settings.languages == [.en, .es])
    }

    @Test func theNextLanguageGoesRound() {
        let settings = bilingual()
        settings.addLanguage(.fr)
        #expect(settings.languageAfter(.en) == .es)
        #expect(settings.languageAfter(.es) == .fr)
        #expect(settings.languageAfter(.fr) == .en)
        #expect(self.settings().languageAfter(.en) == .es)
    }

    @Test func oneLanguageHasNoNextOne() {
        #expect(settings().languageAfter(.en) == nil)
    }

    @Test func unknownStoredValuesAreIgnored() {
        suite.defaults.set(["es", "xx", "es", "en"], forKey: DictationSettings.Key.otherLanguages)
        suite.defaults.set(
            [Self.whatsApp: "es", Self.mail: "xx", "com.apple.Notes": "fr"],
            forKey: DictationSettings.Key.appLanguages)
        let settings = settings()
        #expect(settings.languages == [.en, .es])
        #expect(settings.appLanguages == [Self.whatsApp: .es])
        suite.defaults.set("not a list", forKey: DictationSettings.Key.otherLanguages)
        suite.defaults.set(7, forKey: DictationSettings.Key.appLanguages)
        #expect(self.settings().languages == [.en])
        #expect(self.settings().appLanguages.isEmpty)
    }

    @Test func forgettingAnAppIsOneRow() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        settings.choose(.es, for: Self.mail)
        settings.forgetLanguage(of: Self.mail)
        #expect(settings.appLanguages == [Self.whatsApp: .es])
    }

    @Test func resetSettingsForgetsEveryLanguage() {
        let settings = bilingual()
        settings.choose(.es, for: Self.whatsApp)
        settings.setMainLanguage(.es)
        settings.resetDictation()
        #expect(settings.languages == [.en])
        #expect(settings.appLanguages.isEmpty)
        #expect(self.settings().languages == [.en])
    }
}
