import AppKit
import HaloCore
import HaloPlatform
import HaloUI

/// The dial's controls and menus (improve-notch-island D12, D13, D21). Each control runs the status item's own
/// action (`StatusItemController.Actions`), so none activates Halo; only Open Dictations, Open Meeting, Open Halo and
/// Settings… bring Halo forward. More and Microphone pop up from the panel under their slot, and Undo AI Edit goes through
/// `DictationsModel`, then the dial's meta row confirms what Paste and Copy now use.
@MainActor final class NotchTools: NSObject {
    struct Dependencies {
        var actions: StatusItemController.Actions
        var settings: DictationSettings
        var cleanup: CleanupSettings
        var lastTranscript: @MainActor () -> LastTranscript?
        /// History is on and the library is open.
        var historyOn: @MainActor () -> Bool = { false }
        /// A dictation captures: the microphone cannot change now.
        var capturing: @MainActor () -> Bool = { false }
        var hideState: @MainActor () -> CaptureHideState = { .shown }
        var setHideState: @MainActor (CaptureHideState) -> Void = { _ in }
        /// `DictationsModel.toggleAIEdit(id:)`: whether the AI edit is now undone, nil when nothing changed.
        var toggleAIEdit: @MainActor (String) async -> Bool? = { _ in nil }
        var openDictations: @MainActor (String?) -> Void = { _ in }
        var openHalo: @MainActor () -> Void = {}
        var openSettings: @MainActor () -> Void = {}
        var devices: @MainActor () -> [InputDevice] = { [] }
        /// Halo's status item is parked behind the housing (D7): More carries the rest of the status menu.
        var statusItemHidden: @MainActor () -> Bool = { false }
        var statusMenu: @MainActor () -> NSMenu? = { nil }
        /// The Language menu's rows, in Settings' order and grouping.
        var languages: [DictationSettingsViewState.Language] = SettingsInputs.languages(locale: .current)
        var popUp: @MainActor (NSMenu, CGPoint) -> Void = { menu, point in
            menu.popUp(positioning: nil, at: point, in: nil)
        }
        var pointer: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
        /// The recorded chords More's rows show, as the status menu does.
        var shortcuts: @MainActor () -> ShortcutLookup = { .fixed() }
    }

    /// Languages per app (add-writing-styles-and-languages D7), set by the App once its toasts exist.
    var languageSwitch: LanguageSwitch?
    /// Shows Quick Ask; set by the App while Ask is available (add-ask).
    var openQuickAsk: (() -> Void)?
    weak var host: IslandHost?
    private let deps: Dependencies
    /// The last transcript's AI edit state, from the last Undo or Redo of it (D13).
    private(set) var aiEdit: (session: UUID, undone: Bool)?
    private var correctedSession: UUID?
    /// Keeps the microphone menu's target alive while its pop-up tracks.
    private var microphoneMenu: MicrophoneMenu?

    init(_ deps: Dependencies) {
        self.deps = deps
    }

    // MARK: Controls

    /// Dispatches the status menu's action. For Copy, true means the clipboard accepted the write.
    @discardableResult func perform(_ action: DialAction) -> Bool {
        let actions = deps.actions
        switch action {
        case .openQuickAsk:
            guard let openQuickAsk else { return false }
            openQuickAsk()
        case .startDictation: actions.start()
        case .insertNow: actions.insertNow()
        case .togglePause: actions.togglePause()
        // While writing, "Don't insert" is the same cancel: it keeps the words for Paste Last.
        case .cancelDictation, .cancelKeepingWords: actions.cancelDictation()
        case .pasteLast: actions.pasteLast()
        case .copyLast: return actions.copyLast()
        case .pasteLastAsSpoken: actions.pasteLastAsSpoken()
        case .copyLastAsSpoken: return actions.copyLastAsSpoken()
        case .openDictations: deps.openDictations(lastID)
        case .chooseMicrophone: showMicrophone()
        case .showMore: showMore()
        case .toggleAIEdit: undoAIEditFromShortcut()
        // The meeting's controls each do one thing (add-notch-meetings D8, D9): Stop never starts a meeting, Pause
        // never resumes, and Record Zoom call records only that call. Only Open Meeting brings Halo forward.
        case .startMeeting: actions.startMeeting()
        case .stopMeeting: return actions.stopMeeting()
        case .recordOffer(let pid, let appName): actions.recordOfferedCall(pid, appName)
        case .pauseMeeting: actions.pauseMeeting()
        case .resumeMeeting: actions.resumeMeeting()
        case .openMeeting: actions.openMeeting()
        case .showCaptions(let on): actions.showCaptions(on)
        case .markMoment: actions.markMoment()
        case .toggleRecent, .closeNotice, .notice, .showNoticeFigure: return false
        }
        return true
    }

    struct AIEditCommand: Equatable {
        let session: UUID
        let undone: Bool
        let title: String
    }

    /// Revalidate the prepared command before editing history (D13). Then the dial confirms what Paste and Copy use.
    func toggleAIEdit(_ command: AIEditCommand) async {
        guard aiEditCommand == command else { return }
        let session = command.session
        guard let undone = await deps.toggleAIEdit(DictationHistory.key(session)),
            pasteableTranscript?.sessionID == session, deps.historyOn()
        else { return }
        noteAIEdit(session, undone: undone)
        host?.confirmAIEdit(session: session, undone: undone)
    }

    /// The dial's eligibility must describe the same session as the controller's live words.
    private var pasteableTranscript: LastTranscript? {
        guard let last = deps.lastTranscript(), let session = last.sessionID, host?.canUseTranscript(session) == true
        else { return nil }
        return last
    }

    private var spokenSession: UUID? {
        guard let last = pasteableTranscript, last.rawText != last.text else { return nil }
        return last.sessionID
    }

    var aiEditCommand: AIEditCommand? {
        guard let last = pasteableTranscript, let session = last.sessionID, session != correctedSession else {
            return nil
        }
        let undone = lastAIEditUndone
        guard
            let title = DialCatalog.aiEditMenuTitle(
                historyOn: deps.historyOn(), cleanedDiffers: last.rawText != last.text, undone: undone)
        else { return nil }
        return AIEditCommand(session: session, undone: undone, title: title)
    }

    /// The global shortcut captures the current command at keypress, independent of either menu.
    func undoAIEditFromShortcut() {
        if let command = aiEditCommand { requestAIEdit(command) }
    }

    func requestAIEdit(_ command: AIEditCommand) {
        Task { [weak self] in await self?.toggleAIEdit(command) }
    }

    /// The last transcript's AI edit changed, here or in Dictations.
    func noteAIEdit(_ session: UUID, undone: Bool) {
        aiEdit = (session, undone)
    }

    /// A manual correction supersedes AI Edit for the same transcript.
    func noteCorrection(_ session: UUID, corrected: Bool) {
        correctedSession = corrected ? session : nil
    }

    /// Whether the last transcript's AI edit is undone now.
    var lastAIEditUndone: Bool {
        guard let aiEdit, aiEdit.session == deps.lastTranscript()?.sessionID else { return false }
        return aiEdit.undone
    }

    private var lastID: String? {
        deps.lastTranscript()?.sessionID.map(DictationHistory.key)
    }

    // MARK: Microphone (D12)

    func microphoneMenuForDial() -> NSMenu {
        let menu = MicrophoneMenu(settings: deps.settings, devices: deps.devices(), capturing: deps.capturing())
        microphoneMenu = menu
        return menu.make()
    }

    private func showMicrophone() {
        deps.popUp(microphoneMenuForDial(), host?.anchor(of: .microphone) ?? deps.pointer())
    }

    // MARK: More (D12)

    private func showMore() {
        deps.popUp(moreMenu(), host?.anchor(of: .more) ?? deps.pointer())
    }

    static let cleanUpTitle = "Clean Up Dictation"
    static let showLastTitle = "Show Last Dictation in the Notch"
    static let showRecentTitle = "Show Recent Dictations in the Notch"
    static let showRecentOff = "Turn on Keep dictations in Privacy"
    static let presentingTitle = "Hide While Presenting"

    /// More's rows (D12), each reusing its Settings or status menu string, with a checkmark on current values.
    func moreMenu() -> NSMenu {
        let menu = NSMenu(title: "More")
        menu.autoenablesItems = false
        let settings = deps.settings
        menu.addItem(submenu(DictationSettingsViewState.languageTitle, languageMenu()))
        menu.addItem(item(Self.cleanUpTitle, on: deps.cleanup.enabled) { [deps] in deps.cleanup.enabled.toggle() })
        if let session = spokenSession {
            menu.addItem(
                item(DialCatalog.menuTitle(.pasteSpoken)!) { [weak self] in
                    guard let self, spokenSession == session else { return }
                    perform(.pasteLastAsSpoken)
                })
            menu.addItem(
                item("Copy Last Transcript as Spoken") { [weak self] in
                    guard let self, spokenSession == session else { return }
                    perform(.copyLastAsSpoken)
                })
        }
        if let edit = aiEditCommand {
            let row = item(edit.title) { [weak self] in
                self?.requestAIEdit(edit)
            }
            row.toolTip = DialCatalog.aiEditConfirmation(undone: !edit.undone)
            menu.addItem(row)
        }
        menu.addItem(.separator())
        menu.addItem(submenu("Listening Mode", listeningMenu()))
        menu.addItem(submenu("Show Halo In", showHaloInMenu()))
        menu.addItem(item(Self.showLastTitle, on: settings.showLastDictation) { settings.showLastDictation.toggle() })
        let recent = item(Self.showRecentTitle, on: settings.showRecentDictations) {
            settings.showRecentDictations.toggle()
        }
        if !deps.historyOn() {
            recent.isEnabled = false
            recent.toolTip = Self.showRecentOff
        }
        menu.addItem(recent)
        menu.addItem(.separator())
        let presenting = deps.hideState() == .hiddenWhilePresenting
        let presentingItem = item(Self.presentingTitle, on: presenting) { [deps] in
            deps.setHideState(presenting ? .shown : .hiddenWhilePresenting)
        }
        DictationShortcuts.apply(deps.shortcuts().menuKey(.hideWhilePresenting), to: presentingItem)
        menu.addItem(presentingItem)
        menu.addItem(submenu("Hide Halo", hideMenu()))
        menu.addItem(.separator())
        let dictations = item(DialCatalog.menuTitle(.dictations)!) { [weak self] in self?.perform(.openDictations) }
        DictationShortcuts.apply(deps.shortcuts().menuKey(.openDictations), to: dictations)
        menu.addItem(dictations)
        menu.addItem(item("Open Halo") { [deps] in deps.openHalo() })
        menu.addItem(item("Settings…") { [deps] in deps.openSettings() })
        if deps.statusItemHidden() { appendStatusMenu(to: menu) }
        return menu
    }

    /// Language ▸, shared with the status menu (D21). With more than one language it lists the owner's own for the app
    /// in front, which is read once here: the menu names the app its choice is for.
    func languageMenu() -> NSMenu {
        let menu = NSMenu(title: DictationSettingsViewState.languageTitle)
        menu.autoenablesItems = false
        if let languageSwitch, deps.settings.usesSeveralLanguages {
            let app = languageSwitch.front()
            let current = deps.settings.language(for: app?.bundleID)
            menu.addItem(.sectionHeader(title: languageSwitch.header(for: app)))
            for language in deps.settings.languages {
                menu.addItem(
                    item(language.displayName(), on: language == current) {
                        languageSwitch.choose(language, for: app)
                    })
            }
            menu.addItem(.separator())
            menu.addItem(item(LanguageSwitch.editLanguagesTitle) { languageSwitch.openLanguages() })
            return menu
        }
        let current = deps.settings.mainLanguage.rawValue
        let add: (DictationSettingsViewState.Language) -> Void = { [deps] language in
            menu.addItem(
                self.item(language.name, on: language.id == current) {
                    if let chosen = DictationLanguage(rawValue: language.id) { deps.settings.setMainLanguage(chosen) }
                })
        }
        deps.languages.filter { !$0.beta }.forEach(add)
        let beta = deps.languages.filter(\.beta)
        if !beta.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: DictationSettingsViewState.betaTitle))
            beta.forEach(add)
        }
        return menu
    }

    /// Listening Mode ▸, shared with the status menu (D21).
    func listeningMenu() -> NSMenu {
        let menu = NSMenu(title: "Listening Mode")
        menu.autoenablesItems = false
        let settings = deps.settings
        for behavior in DictationSettingsViewState.KeyBehavior.allCases {
            menu.addItem(
                item(behavior.title, on: settings.keyBehavior.rawValue == behavior.rawValue) {
                    if let chosen = DictationKeyBehavior(rawValue: behavior.rawValue) { settings.keyBehavior = chosen }
                })
        }
        return menu
    }

    private func showHaloInMenu() -> NSMenu {
        let menu = NSMenu(title: "Show Halo In")
        menu.autoenablesItems = false
        let settings = deps.settings
        for place in DictationSettingsViewState.HaloIn.allCases {
            menu.addItem(
                item(place.title, on: settings.showHaloIn == place.rawValue) { settings.showHaloIn = place.rawValue })
        }
        return menu
    }

    private func hideMenu() -> NSMenu {
        let menu = NSMenu(title: "Hide Halo")
        menu.autoenablesItems = false
        menu.addItem(item("For 1 Hour") { [deps] in deps.setHideState(.hiddenForOneHour) })
        menu.addItem(item("Until Halo Relaunches") { [deps] in deps.setHideState(.hiddenUntilNextLaunch) })
        return menu
    }

    /// The status menu's rows that More does not already carry, copied, when the status item is hidden (D7).
    private func appendStatusMenu(to menu: NSMenu) {
        guard let status = deps.statusMenu() else { return }
        let carried = Set(menu.items.map(\.title))
        let rest = status.items.filter {
            !$0.isHidden && !$0.isSeparatorItem && !carried.contains($0.title)
                && !StatusItemController.Menu.isMoreTranscriptRow($0)
        }
        guard !rest.isEmpty else { return }
        menu.addItem(.separator())
        for row in rest {
            guard let copy = row.copy() as? NSMenuItem else { continue }
            menu.addItem(copy)
        }
    }

    // MARK: Items

    private func item(_ title: String, on: Bool = false, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = MenuAction(run)
        item.state = on ? .on : .off
        return item
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @objc private func choose(_ item: NSMenuItem) {
        (item.representedObject as? MenuAction)?.run()
    }

    /// A menu row's effect.
    private final class MenuAction: NSObject {
        let run: @MainActor () -> Void
        init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    }
}
