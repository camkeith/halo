import AppKit
import HaloCore
import HaloPlatform
import HaloUI

/// Choosing a dictation language for the app in front (add-writing-styles-and-languages D7): the Language menu of the
/// status item and the notch, and the Switch language shortcut, all change `DictationSettings` here, and each change
/// posts one toast with Undo. Halo never guesses a language, so nothing else changes one.
@MainActor final class LanguageSwitch {
    struct Dependencies {
        var settings: DictationSettings
        /// The app a dictation started now goes to: Halo while its composer has the focus, else the one in front.
        var front: @MainActor () -> FrontmostApp?
        /// Halo's own bundle id, whose windows the toast names as such.
        var ownBundleID: String?
        /// A dictation is listening, paused or finishing: it keeps the language it started with.
        var dictating: @MainActor () -> Bool
        var post: @MainActor (NoticeCenter.FeatureToast) -> Void
        /// Settings › Dictation at the Language section.
        var openLanguages: @MainActor () -> Void
    }

    static let toastKey = "language"
    static let addLanguageTitle = "Add another language in Settings."
    static let nextDictation = "From your next dictation."
    static let editLanguagesTitle = "Edit Languages…"

    private let deps: Dependencies

    init(_ deps: Dependencies) { self.deps = deps }

    /// The app the next choice is for, read as a menu opens.
    func front() -> FrontmostApp? { deps.front() }

    /// The menu's header: the app its choices are for.
    func header(for app: FrontmostApp?) -> String {
        guard let app, app.bundleID != nil else { return "Main Language" }
        return "In \(app.name ?? NoticeMapping.unknownApp)"
    }

    /// Remembers `language` for `app`, or makes it the main language with no app in front. A choice of the language
    /// already in use changes nothing and says nothing.
    func choose(_ language: DictationLanguage, for app: FrontmostApp?) {
        let settings = deps.settings
        let bundleID = app?.bundleID
        guard settings.language(for: bundleID) != language, settings.languages.contains(language) else { return }
        let change = settings.choose(language, for: bundleID)
        deps.post(
            NoticeCenter.FeatureToast(
                key: Self.toastKey, title: title(language, app: app),
                detail: deps.dictating() ? Self.nextDictation : nil,
                primary: .init("Undo", hint: "Brings the earlier language back.") {
                    settings.restore(change)
                    return true
                }))
    }

    /// The Switch language shortcut: the next of the owner's languages for the app in front. With one language there
    /// is nothing to switch to, so the toast says where to add another.
    func next() {
        let app = deps.front()
        let settings = deps.settings
        guard let next = settings.languageAfter(settings.language(for: app?.bundleID)) else {
            let open = deps.openLanguages
            deps.post(
                NoticeCenter.FeatureToast(
                    key: Self.toastKey, title: Self.addLanguageTitle,
                    primary: .init("Open", hint: "Opens Settings at Language.") {
                        open()
                        return true
                    }))
            return
        }
        choose(next, for: app)
    }

    func openLanguages() { deps.openLanguages() }

    private func title(_ language: DictationLanguage, app: FrontmostApp?) -> String {
        let name = language.displayName()
        guard let app, let bundleID = app.bundleID else { return "Halo will write \(name)." }
        if bundleID == deps.ownBundleID { return "Halo will write \(name) in Halo's own windows." }
        return "Halo will write \(name) in \(app.name ?? NoticeMapping.unknownApp)."
    }
}
