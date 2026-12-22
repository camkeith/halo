import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Choosing a language for the app in front (add-writing-styles-and-languages D7): what is remembered, what the toast
/// says and what Undo brings back.
@Suite @MainActor struct LanguageSwitchTests {
    @MainActor final class Fixture {
        static let whatsApp = FrontmostApp(pid: 1, bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", bundleURL: nil)
        static let halo = FrontmostApp(pid: 2, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)

        let rig = NotchToolsRig()
        var settings: DictationSettings { rig.settings }
        var front: FrontmostApp? = Fixture.whatsApp
        var dictating = false
        var toasts: [NoticeCenter.FeatureToast] = []
        var opened = 0
        private(set) var languages: LanguageSwitch!

        init(_ added: [DictationLanguage] = [.es, .de]) {
            for language in added { rig.settings.addLanguage(language) }
            languages = LanguageSwitch(
                .init(
                    settings: rig.settings, front: { [unowned self] in front }, ownBundleID: Self.halo.bundleID,
                    dictating: { [unowned self] in dictating }, post: { [unowned self] in toasts.append($0) },
                    openLanguages: { [unowned self] in opened += 1 }))
        }
    }

    private static let spanish = DictationLanguage.es.displayName()

    @Test func aChoiceIsRememberedForTheAppAndUndone() throws {
        let fixture = Fixture()
        fixture.languages.choose(.es, for: Fixture.whatsApp)
        #expect(fixture.settings.appLanguages == ["net.whatsapp.WhatsApp": .es])
        #expect(fixture.settings.mainLanguage == .en)
        let toast = try #require(fixture.toasts.last)
        #expect(toast.key == "language")
        #expect(toast.title == "Halo will write \(Self.spanish) in WhatsApp.")
        #expect(toast.detail == nil)
        #expect(toast.primary?.title == "Undo")
        #expect(toast.primary?.perform() == true)
        // There was no row before, so there is none now.
        #expect(fixture.settings.appLanguages.isEmpty)
    }

    @Test func undoRestoresTheEarlierRow() throws {
        let fixture = Fixture()
        fixture.languages.choose(.es, for: Fixture.whatsApp)
        fixture.languages.choose(.de, for: Fixture.whatsApp)
        #expect(fixture.toasts.last?.primary?.perform() == true)
        #expect(fixture.settings.appLanguages == ["net.whatsapp.WhatsApp": .es])
    }

    @Test func aRunningDictationKeepsItsLanguageAndTheToastSaysSo() {
        let fixture = Fixture()
        fixture.dictating = true
        fixture.languages.choose(.es, for: Fixture.whatsApp)
        #expect(fixture.toasts.last?.detail == "From your next dictation.")
    }

    @Test func halosOwnWindowsAreNamedAsSuch() {
        let fixture = Fixture()
        fixture.languages.choose(.es, for: Fixture.halo)
        #expect(fixture.toasts.last?.title == "Halo will write \(Self.spanish) in Halo's own windows.")
        #expect(fixture.settings.language(for: "io.github.camkeith.halo") == .es)
    }

    @Test func withNoAppInFrontTheMainLanguageChanges() {
        let fixture = Fixture()
        fixture.languages.choose(.es, for: nil)
        #expect(fixture.settings.languages == [.es, .en, .de])
        #expect(fixture.toasts.last?.title == "Halo will write \(Self.spanish).")
        #expect(fixture.toasts.last?.primary?.perform() == true)
        #expect(fixture.settings.languages == [.en, .es, .de])
    }

    @Test func theLanguageInUseIsNotAChange() {
        let fixture = Fixture()
        fixture.languages.choose(.en, for: Fixture.whatsApp)
        fixture.languages.choose(.fr, for: Fixture.whatsApp)
        #expect(fixture.toasts.isEmpty)
        #expect(fixture.settings.appLanguages.isEmpty)
    }

    @Test func theShortcutGoesRoundTheLanguagesOfTheAppInFront() {
        let fixture = Fixture()
        fixture.languages.next()
        #expect(fixture.settings.language(for: "net.whatsapp.WhatsApp") == .es)
        fixture.languages.next()
        #expect(fixture.settings.language(for: "net.whatsapp.WhatsApp") == .de)
        fixture.languages.next()
        // Back at the main language the app keeps no row.
        #expect(fixture.settings.appLanguages.isEmpty)
        #expect(fixture.toasts.count == 3)
    }

    @Test func withOneLanguageTheShortcutSaysWhereToAddOne() throws {
        let fixture = Fixture([])
        fixture.languages.next()
        let toast = try #require(fixture.toasts.last)
        #expect(toast.title == "Add another language in Settings.")
        #expect(toast.primary?.title == "Open")
        #expect(toast.primary?.perform() == true)
        #expect(fixture.opened == 1)
        #expect(fixture.settings.languages == [.en])
    }

    // MARK: The menu, shared by the status item and the notch

    @Test func theMenuListsTheOwnersLanguagesForTheAppInFront() throws {
        let fixture = Fixture()
        fixture.settings.choose(.es, for: "net.whatsapp.WhatsApp")
        fixture.rig.tools.languageSwitch = fixture.languages
        let menu = fixture.rig.tools.languageMenu()
        #expect(menu.items.first?.title == "In WhatsApp")
        #expect(
            menu.items.dropFirst().filter { !$0.isSeparatorItem }.map(\.title)
                == [
                    DictationLanguage.en.displayName(), Self.spanish, DictationLanguage.de.displayName(),
                    "Edit Languages…",
                ])
        #expect(menu.item(withTitle: Self.spanish)?.state == .on)
        #expect(menu.item(withTitle: DictationLanguage.en.displayName())?.state == .off)
        fixture.rig.choose(DictationLanguage.de.displayName(), in: menu)
        #expect(fixture.settings.language(for: "net.whatsapp.WhatsApp") == .de)
        fixture.rig.choose("Edit Languages…", in: menu)
        #expect(fixture.opened == 1)
    }

    /// The app is read as the menu opens, so a click that moves the focus cannot send the choice elsewhere.
    @Test func theChoiceIsForTheAppTheMenuNamed() {
        let fixture = Fixture()
        fixture.rig.tools.languageSwitch = fixture.languages
        let menu = fixture.rig.tools.languageMenu()
        fixture.front = Fixture.halo
        fixture.rig.choose(Self.spanish, in: menu)
        #expect(fixture.settings.appLanguages == ["net.whatsapp.WhatsApp": .es])
    }

    @Test func withOneLanguageTheMenuIsAsBefore() {
        let fixture = Fixture([])
        fixture.rig.tools.languageSwitch = fixture.languages
        let menu = fixture.rig.tools.languageMenu()
        #expect(menu.item(withTitle: "English")?.state == .on)
        #expect(menu.item(withTitle: "Edit Languages…") == nil)
        fixture.rig.choose("German", in: menu)
        #expect(fixture.settings.languages == [.de])
        #expect(fixture.toasts.isEmpty)
    }
}
