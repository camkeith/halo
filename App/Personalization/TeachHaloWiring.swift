import AppKit
import HaloCore
import HaloPlatform
import HaloUI

/// Teach Halo in the app (add-personalization D13): the shortcut and the status menu item read the selection (or,
/// in an app Halo cannot read, offer the clipboard), the Add to Halo Dictionary Service hands Halo a selection, and
/// every outcome ends in one store write and a notice on the bar or the island.
@MainActor final class TeachHaloWiring {
    /// What Teach Halo reads and the last dictation it compares with.
    struct Environment {
        /// `TeachHalo.run` for the frontmost app: one selection read, or the clipboard where Halo cannot read.
        var read: @MainActor () async -> TeachOutcome
        /// The last dictation's final text, for the alias (D13 step 4).
        var lastText: @MainActor () -> String?
        var spelling: SpellCheckerCommonWords
        var language: @MainActor () -> DictationLanguage
    }

    private let environment: Environment
    private let show: @MainActor (PersonalNotice) -> Void
    /// Set once the library is open.
    var store: PersonalizationStore?

    init(environment: Environment, show: @escaping @MainActor (PersonalNotice) -> Void) {
        self.environment = environment
        self.show = show
    }

    /// The live reads: the frontmost app, its trust, the one AX client and the general pasteboard.
    static func live(
        accessibility: any AccessibilityClient, spelling: SpellCheckerCommonWords,
        language: @escaping @MainActor () -> DictationLanguage, lastText: @escaping @MainActor () -> String?
    ) -> Environment {
        Environment(
            read: {
                let app = FrontmostApp.current()
                // The store edition cannot read another app's selection, so it offers the copied word.
                let readable =
                    !HaloEdition.isAppStore
                    && app.flatMap { app in
                        app.bundleID.map {
                            ControlPermission.trusted(forBundleID: $0) && DictationWiring.typingAllowed(app)
                        }
                    } ?? false
                return await TeachHalo.run(
                    app: app, readable: readable, accessibility: accessibility, pasteboard: .live,
                    lastText: lastText(), spelling: spelling, language: language())
            },
            lastText: lastText, spelling: spelling, language: language)
    }

    /// Whether the status menu item can act: there is a frontmost app other than Halo to read from (D13).
    static func canTeach(_ app: FrontmostApp?) -> Bool {
        guard let app else { return false }
        return app.pid != ProcessInfo.processInfo.processIdentifier
    }

    /// The shortcut and the status menu item.
    func run() async {
        await handle(await environment.read())
    }

    /// The Add to Halo Dictionary Service: the selection itself, with no AX or clipboard read (D13).
    func service(text: String) async {
        await handle(accept(text))
    }

    private func accept(_ text: String) -> TeachOutcome {
        TeachHalo.accept(
            text: text, lastText: environment.lastText(), spelling: environment.spelling,
            language: environment.language())
    }

    private func handle(_ outcome: TeachOutcome) async {
        switch outcome {
        case .added(let term):
            await add(term, alias: nil)
        case .aliased(let term, let alias):
            await add(term, alias: alias)
        case .confirm(let text):
            show(
                PersonalNotice(.teachHaloConfirm(text: text)) { [weak self] in
                    guard let self else { return }
                    let outcome = self.accept(text)
                    Task { await self.handle(outcome) }
                })
        case .needsSelection:
            show(PersonalNotice(.teachHaloNeedsSelection))
        case .needsCopy:
            show(PersonalNotice(.teachHaloNeedsCopy))
        case .tooLong:
            show(PersonalNotice(.teachHaloTooLong))
        }
    }

    /// One `taught-word` change set and the notice whose Undo reverses it. A word (and alias) already there says so,
    /// with nothing to undo; a locked library or a refused write stores nothing and says so.
    private func add(_ term: String, alias: String?) async {
        guard let store else {
            show(PersonalNotice(.teachHaloLocked))
            return
        }
        let id: String?
        do {
            id = try await store.teach(term: term, alias: alias)
        } catch {
            show(PersonalNotice(.teachHaloFailed))
            return
        }
        guard let id else {
            show(PersonalNotice(.teachHaloKnown(term: term)))
            return
        }
        show(PersonalNotice(.learned(term: term, alias: alias)) { Task { await store.undo(id) } })
    }
}

/// The Add to Halo Dictionary Service's provider (`NSServices` in Info.plist, `NSApp.servicesProvider`). Its
/// selector is the plist's `NSMessage` with the standard Service signature.
final class TeachHaloService: NSObject {
    private let teach: TeachHaloWiring

    init(teach: TeachHaloWiring) {
        self.teach = teach
    }

    @objc func addToDictionary(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "Select a word, then choose Add to Halo Dictionary." as NSString
            return
        }
        let teach = self.teach
        Task { await teach.service(text: text) }
    }
}
