import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window: one instance, an `NSTabViewController` with the toolbar tab style and the panes that have
/// data today (General, Dictation, Calendar, Dictionary, Snippets, Ask, Meetings with a library, Notes, Models,
/// Privacy, Advanced, About), opening on Dictation. Titled with the selected pane's name, closable, not resizable,
/// full-size content, at the token size (add-personalization D16, add-calendar-views, add-notes-editor D21). Each pane
/// owns one scroll view (a grouped form, or the Dictionary and Snippets tables) and paints `ground` under the
/// toolbar. Changes write settings at once; dictionary and snippet edits are journaled and undone through the
/// window's undo manager. The Microphone meter runs its own capture only while the window is key and shows the
/// Dictation pane (the only pane that draws it), Microphone is allowed and no dictation runs.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Where the window reads and what it does; the app passes the live pieces, tests pass fakes.
    struct Sources {
        var settings: DictationSettings
        var cleanup: CleanupSettings
        /// The learning switches (add-personalization D16).
        var personalization: PersonalizationSettings
        /// The dictionary and snippets once the library is open; nil before, or while it is locked.
        var personalStore: @MainActor () -> PersonalizationStore?
        /// Teach Halo Your Words, or Say It with that word (add-word-calibration D2).
        var teachWords: @MainActor (String?) -> Void = { _ in }
        var postPaneOutcome: @MainActor (SettingsPaneOutcome) -> Void = { _ in }
        var postTrashNotice:
            @MainActor (_ key: String, _ title: String, _ undo: @escaping @MainActor () -> Bool) ->
                Void = { _, _, _ in }
        var retireTrashNotice: @MainActor (String) -> Void = { _ in }
        var reloadLibrary: @MainActor () -> Void = {}
        /// The common-word answers for the Dictionary pane's sounds-like note (D5).
        var commonWords: SpellCheckerCommonWords
        /// Dictation history windows, Delete All and the fineness switch (add-dictation-history D5, D6).
        var history: HistorySettingsModel
        /// The notes preferences: Settings › Notes, Dictation's "Also add to Today" and Privacy's text services
        /// switch (add-notes-editor D21).
        var notes: NotesSettings
        var recovery: VaultRecovery? = nil
        var verifyRecovery: @MainActor () -> Void = {}
        var exportVault: (@MainActor (VaultExportKind) -> Void)? = nil
        /// The library's templates for "Daily note template"; empty while the library is not open.
        var templates: @MainActor () async -> [NotesSettingsViewState.Template]
        /// The Open Today shortcut's recorder.
        var openTodayRecorder: @MainActor () -> AnyView
        var network: ModelEgressSettings? = nil
        /// Update checks; nil, or a controller without feed settings, hides the Updates rows.
        var updates: UpdateController? = nil
        /// The health report (observable through `HealthMonitor`).
        var report: @MainActor () -> HealthReport
        var refreshHealth: @MainActor () -> Void
        var listener: @MainActor () -> ListenerState
        var backgroundDelivery: @MainActor () -> BackgroundDelivery
        /// A dictation is listening, paused or finalizing.
        var dictationRunning: @MainActor () -> Bool
        var inactiveSeconds: @MainActor () -> TimeInterval
        var environment: @MainActor () -> InputEnvironment
        /// The speech service's latest status, whoever read it (observable through `LatestSpeechStatus`).
        var speech: @MainActor () -> SpeechServiceStatus?
        /// Asks the speech service for its status and starts any load not running yet (`prepare`).
        var fetchSpeech: @MainActor () async -> SpeechServiceStatus?
        /// Reads the speech service's status without starting a load, to follow loads already running (`status`).
        var readSpeech: @MainActor () async -> SpeechServiceStatus?
        /// Parakeet Ultra's download or verification runs (observable through `ResourceCoordinator`).
        var ultraDownloading: @MainActor () -> Bool
        /// The meter opens the microphone, so it waits for the Terms as dictation does.
        var termsAccepted: @MainActor () -> Bool
        var makeCapture: @MainActor () -> any MicrophoneCapturing
        var loginItem: LoginItem
        var recorder: @MainActor (DictationSettingsViewState.Shortcut) -> AnyView
        /// The recorded chords, for the Notch footers that name them.
        var shortcuts: @MainActor () -> ShortcutLookup = { .fixed() }
        var openPane: @MainActor (SystemSettingsPane) -> Void
        var requestMicrophone: @MainActor () async -> Void
        var showDiagnostics: @MainActor () -> Void
        var downloadModels: @MainActor () -> Void
        /// Starts the download of one model, or its re-download through staging after a failed check.
        var downloadModel: @MainActor (ModelSpec.ID) -> Void
        /// Deletes speech and cleanup models the owner removed and keeps them out of the next launch's resume
        /// (`OnboardingInstalls.remove`).
        var removeModels: @MainActor ([ModelSpec.ID]) -> Void
        var downloadChoice: DownloadChoice
        var coordinator: ResourceCoordinator?
        /// Each model's check on this Mac (observable; add-model-self-test D8). Nil in a test host.
        var selfTests: ModelSelfTests? = nil
        /// The language models (add-llm-service D16); nil in a test host.
        var languageModels: LanguageModelCoordinator? = nil
        /// The language models someone added, and the sheet that adds one (add-model-browser D7); nil in a test host.
        var addedModels: AddedModels? = nil
        var addModel: AddModelSession? = nil
        /// The index for search by meaning (add-context-retrieval D8).
        var semanticLibrary: SemanticLibrary? = nil
        var onboardingInstalls: OnboardingInstalls? = nil
        var ask: AskSettingsHost.Sources? = nil
        var resetOnboarding: @MainActor () -> Void
        var resetSettings: @MainActor () -> Void
        var copyReport: @MainActor () -> Void
        var openLegal: @MainActor (String) -> Void
        var openBrowser: @MainActor (URL) -> Void
        /// Finds the "Keep my wording in" apps.
        var apps: AppLookup
        var lowPower: LowPowerState
        var calendar: CalendarSection? = nil
        /// Settings › Meetings and Privacy's meeting rows (add-meeting-capture D17); nil until the library opens
        /// meetings, and in tests that do not need them.
        var meetings: MeetingsSources? = nil
        /// Opens the Keyboard Shortcuts window in front of Settings (add-onboarding-shortcuts D12).
        var showKeyboardShortcuts: @MainActor () -> Void = {}
        /// Settings › General › Titles (add-notes-ai D19); nil in tests that do not need it.
        var titles: TitlesSection? = nil
        /// The learned habits of writing style, for Undo and Restore Defaults in a kind's sheet
        /// (add-writing-styles-and-languages D8); nil before the notices exist, and in tests that do not need them.
        var styleNotice: @MainActor () -> StyleNotice? = { nil }
    }

    /// What Write short titles reads and does.
    struct TitlesSection {
        var settings: TitleSettings
        /// A language model is installed.
        var hasModel: @MainActor () -> Bool
        var set: @MainActor (Bool) -> Void
        var openModels: @MainActor () -> Void

        /// The General pane's title rows.
        func fill(_ state: inout GeneralSettingsViewState) {
            state.writeShortTitles = settings.writesTitles
            state.hasLanguageModel = hasModel()
        }
    }

    /// What Settings › Meetings reads and does.
    struct MeetingsSources {
        var settings: MeetingSettings
        var retention: MeetingRetentionModel
        var calendarAccess: @MainActor () -> CalendarAccess
        var requestCalendar: @MainActor () async -> Void
        /// Set Up Meetings… and Turn On: the first-use window from Settings.
        var setUp: @MainActor () -> Void
        var recorder: @MainActor () -> AnyView
        /// Mark moment's recorder (add-notch-meetings D14).
        var markRecorder: @MainActor () -> AnyView
        var models: @MainActor () -> [MeetingModelRow]
        var download: @MainActor (String) -> Void
        /// Why the main model writes no summaries; nil when it does.
        var summaryNote: @MainActor () -> String?
    }

    struct Tab {
        var label: String
        var symbol: String
        var view: AnyView
    }

    static var contentSize: NSSize {
        NSSize(width: HaloTokens.Layout.settingsWindowWidth, height: HaloTokens.Layout.settingsWindowHeight)
    }

    /// Removes downloaded models and marks each as removed, so the launch resume does not download it again.
    static func removeModels(
        _ ids: [ModelSpec.ID], using installs: OnboardingInstalls?, coordinator: (any ModelInstalling)?
    ) async {
        // Withhold the entire batch before a deletion can yield to the running install sequence.
        for id in ids { installs?.skip(id) }
        guard let remover = installs?.installer ?? coordinator else { return }
        for id in ids { await remover.remove(id) }
    }

    /// A window over the panes; the live window, the snapshot fixtures and tests use it. `selectedIndex` 1 is Dictation.
    /// The delegate is set before the panes load, so the window's undo manager is the delegate's from the start.
    static func makeWindow(
        tabs panes: [Tab], selectedIndex: Int = 1, delegate: (any NSWindowDelegate)? = nil
    ) -> NSWindow {
        let size = contentSize
        let tabs = SettingsTabViewController()
        let window = ToastContentWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        tabs.tabStyle = .toolbar
        let selection = tabs.selection
        for pane in panes {
            tabs.symbols[pane.label] = pane.symbol
            let content = window.contentWithToast(pane.view) { selection.label == pane.label }
            tabs.addTabViewItem(item(content, label: pane.label, symbol: pane.symbol, size: size))
        }
        tabs.selectedTabViewItemIndex = panes.isEmpty ? 0 : min(max(selectedIndex, 0), panes.count - 1)
        window.delegate = delegate
        window.toolbarStyle = .preference
        // Without it macOS 26 draws the preference toolbar over an opaque band with a hairline, whatever scrolls
        // below; with it the pane's ground runs under the toolbar and the tabs sit on glass (measured 2026-12-04).
        window.titlebarAppearsTransparent = true
        window.contentViewController = tabs
        // VoiceOver, the Window menu and Mission Control name the window by the selected pane; the tabs keep it current.
        window.title = tabs.selection.label ?? ""
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        return window
    }

    private static func item(_ view: some View, label: String, symbol: String, size: NSSize) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view)
        // The window keeps its token size: the tab view controller would otherwise resize it to SwiftUI's fit.
        hosting.sizingOptions = []
        hosting.preferredContentSize = size
        let item = NSTabViewItem(viewController: hosting)
        // The toolbar item takes this identifier; `SettingsTabViewController` finds the tab by it.
        item.identifier = label
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    private let sources: Sources
    private let live = SettingsLive()
    /// The window's undo manager, which the Dictionary and Snippets panes register their change sets with.
    let undoManager = UndoManager()
    private(set) var dictionary: DictionaryPaneModel!
    private(set) var snippets: SnippetsPaneModel!
    private(set) var window: NSWindow?
    private var isKey = false
    private var capture: (any MicrophoneCapturing)?
    private var meterTask: Task<Void, Never>?
    private var captureEvents: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    /// Turns Copy Report's "Copied" back after a moment.
    private var copiedTask: Task<Void, Never>?
    /// The device the meter captures from, so a change restarts it.
    private var meterDevice: String??

    /// How often the meter samples the capture's level.
    private static let meterInterval: Duration = .milliseconds(33)
    static let dictationPane = "Dictation"
    /// The pane that draws the meter.
    static let meterPane = dictationPane

    init(sources: Sources) {
        self.sources = sources
        super.init()
        let coordinator = sources.coordinator
        let boosting = ModelRegistry.parakeetCtc110m.id
        dictionary = DictionaryPaneModel(
            environment: DictionaryPaneModel.Environment(
                store: sources.personalStore, commonWords: sources.commonWords,
                language: { sources.settings.mainLanguage },
                boosting: {
                    DictionaryPaneModel.boosting(
                        readiness: coordinator?.readiness[boosting], service: sources.speech()?.boosting)
                },
                // A paused download resumes and a queued one stays in place behind the running one (D12, MODELS-8).
                downloadBoosting: { coordinator?.requestDownload(boosting) },
                cancelBoosting: { coordinator?.cancel(boosting) },
                chooseFile: { [weak self] in await self?.chooseImportFile(snippets: false) },
                postOutcome: sources.postPaneOutcome, postTrashNotice: sources.postTrashNotice,
                retireTrashNotice: sources.retireTrashNotice, reloadLibrary: sources.reloadLibrary,
                teachWords: sources.teachWords))
        snippets = SnippetsPaneModel(
            environment: SnippetsPaneModel.Environment(
                store: sources.personalStore,
                chooseFile: { [weak self] in await self?.chooseImportFile(snippets: true) },
                postOutcome: sources.postPaneOutcome, postTrashNotice: sources.postTrashNotice,
                retireTrashNotice: sources.retireTrashNotice, reloadLibrary: sources.reloadLibrary))
        dictionary.undoManager = undoManager
        snippets.undoManager = undoManager
    }

    isolated deinit {
        stopMeter()
        speechTask?.cancel()
        if let reduceMotionObserver { NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver) }
    }

    private var reduceMotionObserver: NSObjectProtocol?

    /// Reduce Motion changed while the window is open: the Open the notch footnote reads it again (M15).
    private func observeReduceMotion() {
        guard reduceMotionObserver == nil else { return }
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshReduceMotion() }
        }
    }

    private func refreshReduceMotion() {
        let on = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if live.reduceMotion != on { live.reduceMotion = on }
    }

    /// The meter's capture runs (tests read it).
    var meterRunning: Bool { capture != nil }

    func show() {
        show(tab: nil)
    }

    /// Brings the window forward and, when `tab` names a pane, selects it.
    func show(tab label: String?, selectingModel: ModelSpec.ID? = nil) {
        live.selectedLanguageModel = selectingModel
        let window = window ?? makeLiveWindow()
        if let label, let tabs = window.contentViewController as? NSTabViewController,
            let index = tabs.tabViewItems.firstIndex(where: { $0.label == label })
        {
            tabs.selectedTabViewItemIndex = index
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    var selectedLanguageModel: ModelSpec.ID? { live.selectedLanguageModel }

    /// Dictation, scrolled to one of its sections (Edit Languages…, the language toast's Open) or with a kind's Writing
    /// style sheet open (add-writing-styles-and-languages D7, D8).
    func showDictation(section: String, style: WritingKind? = nil) {
        live.dictationOpening = SettingsLive.DictationOpening(
            section: section, style: style, request: (live.dictationOpening?.request ?? 0) + 1)
        show(tab: Self.dictationPane)
    }

    /// Help › Acknowledgements: About, scrolled to its Acknowledgements section.
    func showAcknowledgements() {
        show(tab: "About")
        live.acknowledgementsRequest += 1
    }

    /// The window is on screen showing the pane `label` (`NoticeCenter`'s suppression, improve-notch-island D16).
    func showsTab(_ label: String) -> Bool {
        guard let window, window.isVisible, let tabs = window.contentViewController as? NSTabViewController,
            tabs.tabViewItems.indices.contains(tabs.selectedTabViewItemIndex)
        else { return false }
        return tabs.tabViewItems[tabs.selectedTabViewItemIndex].label == label
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        undoManager
    }

    /// Reads the dictionary and snippets again: the library opened, or something changed them while the window was
    /// in the background.
    func reloadLibrary() {
        let dictionary = dictionary
        let snippets = snippets
        Task {
            await dictionary?.reload()
            await snippets?.reload()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        isKey = true
        observeReduceMotion()
        refreshReduceMotion()
        reloadLibrary()
        sources.refreshHealth()
        refreshEnvironment()
        live.loginItem = sources.loginItem.status()
        live.loginItemFailed = sources.loginItem.setupRefused(status: live.loginItem)
        if let meetings = sources.meetings { live.calendar = meetings.calendarAccess() }
        refreshSpeech()
        updateMeter()
    }

    func windowDidResignKey(_ notification: Notification) {
        isKey = false
        updateMeter()
    }

    func windowWillClose(_ notification: Notification) {
        dictionary.discardImport()
        snippets.discardImport()
        isKey = false
        live.selectedLanguageModel = nil
        live.dictationOpening = nil
        updateMeter()
        speechTask?.cancel()
        speechTask = nil
    }

    // MARK: Window

    private func makeLiveWindow() -> NSWindow {
        var panes = [
            Tab(
                label: "General", symbol: "gearshape",
                view: AnyView(
                    GeneralHost(
                        live: live, settings: sources.settings, updates: sources.updates, titles: sources.titles,
                        actions: generalActions))),
            Tab(
                label: "Dictation", symbol: "mic",
                view: AnyView(DictationHost(live: live, sources: sources, actions: dictationActions))),
            Tab(
                label: "Dictionary", symbol: "character.book.closed",
                view: AnyView(DictionaryHost(model: dictionary))),
            Tab(label: "Snippets", symbol: "text.badge.plus", view: AnyView(SnippetsHost(model: snippets))),
        ]
        if let meetings = sources.meetings {
            panes.append(
                Tab(
                    label: "Meetings", symbol: "video",
                    view: AnyView(
                        MeetingsHost(
                            live: live, sources: meetings, calendarService: sources.calendar?.model.service,
                            openPane: sources.openPane))))
        }
        panes += [
            Tab(label: "Notes", symbol: "note.text", view: AnyView(NotesHost(sources: sources))),
            Tab(label: "Models", symbol: "square.stack.3d.up", view: AnyView(ModelsHost(live: live, sources: sources))),
            Tab(label: "Privacy", symbol: "hand.raised", view: AnyView(PrivacyHost(sources: sources))),
            Tab(
                label: "Advanced", symbol: "slider.horizontal.3",
                view: AnyView(
                    AdvancedHost(live: live, sources: sources, copyReport: { [weak self] in self?.copyReport() }))),
            Tab(label: "About", symbol: "info.circle", view: AnyView(AboutHost(sources: sources, live: live))),
        ]
        if let ask = sources.ask {
            let host = AskSettingsHost(sources: ask, undoManager: undoManager)
            panes.insert(Tab(label: "Ask", symbol: "bubble.left", view: AnyView(host)), at: 4)
        }
        // Calendar after Dictation (add-calendar-views D21), inserted after Ask so Ask stays after Snippets.
        if let calendar = sources.calendar {
            panes.insert(
                Tab(label: "Calendar", symbol: "calendar", view: AnyView(CalendarSettingsPane(section: calendar))),
                at: 2)
        }
        let window = Self.makeWindow(tabs: panes, delegate: self)
        window.center()
        self.window = window
        live.environment = sources.environment()
        live.loginItem = sources.loginItem.status()
        live.calendar = sources.meetings?.calendarAccess() ?? .notDetermined
        observeMeterConditions()
        observeDownloads()
        return window
    }

    /// Advanced › Copy Report: copies the Diagnostics report, then the button reads "Copied" for a moment, as in
    /// Diagnostics (issue #181).
    func copyReport() {
        sources.copyReport()
        live.reportCopied = true
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: DiagnosticsViewState.copiedDuration)
            guard !Task.isCancelled else { return }
            self?.live.reportCopied = false
        }
    }

    /// Copy Report's confirmation is showing (tests read it).
    var reportCopied: Bool { live.reportCopied }

    /// General's "Open Halo at login": registers or unregisters, keeps the status macOS reports, and records a
    /// refusal, which `windowDidBecomeKey` clears (add-startup-setting D4). A refusal from Complete stays until this.
    func setOpenAtLogin(_ on: Bool) {
        live.loginItemFailed = !sources.loginItem.set(on)
        live.loginItem = sources.loginItem.status()
    }

    /// The General pane's login item row, as the pane draws it (tests read it).
    var loginItemRow: (item: GeneralSettingsViewState.LoginItem, failed: Bool) {
        (live.loginItem, live.loginItemFailed)
    }

    private var generalActions: GeneralSettingsActions {
        GeneralSettingsActions(
            setOpenAtLogin: { [weak self] on in self?.setOpenAtLogin(on) },
            openLoginItems: { [weak self] in self?.sources.loginItem.openSystemSettingsLoginItems() },
            rerunSetup: { [weak self] in self?.sources.resetOnboarding() },
            setAutomaticUpdates: { [weak self] on in self?.sources.updates?.choose(on ? .automatic : .manual) },
            checkForUpdates: { [weak self] in self?.sources.updates?.checkNow() },
            openMenuBarSettings: {
                if let url = StatusItemPlacement.menuBarSettingsURL { NSWorkspace.shared.open(url) }
            },
            setShowAttention: { [settings = sources.settings] in settings.showAttentionNotices = $0 },
            setShowBackground: { [settings = sources.settings] in settings.showBackgroundNotices = $0 },
            setKeepNotices: { [settings = sources.settings] keep in
                settings.keepNoticesOnScreen = KeepNoticesOnScreen(rawValue: keep.rawValue) ?? .standard
            },
            setAnnounceListening: { [settings = sources.settings] value in
                settings.announceListening = AnnounceListening(rawValue: value.rawValue) ?? .headphonesElseTone
            },
            setWriteShortTitles: { [weak self] on in self?.sources.titles?.set(on) },
            openModels: { [weak self] in self?.sources.titles?.openModels() })
    }

    /// A recorded chord changed: the footers that name it read it again (chords are not observable).
    func shortcutsChanged() {
        live.shortcutsRevision += 1
    }

    var dictationActions: DictationSettingsActions {
        let settings = sources.settings
        let cleanup = sources.cleanup
        return DictationSettingsActions(
            setKey: { key in settings.key = DictationKey(rawValue: key.rawValue) ?? .fn },
            setKeyBehavior: { behavior in
                settings.keyBehavior = DictationKeyBehavior(rawValue: behavior.rawValue) ?? .hold
            },
            setControlOption: { settings.controlOption = $0 },
            setKeySpace: { settings.keySpace = $0 },
            setCommands: { settings.commands = $0 },
            openModels: { [weak self] in self?.show(tab: "Models") },
            setLanguage: { id in
                if let language = DictationLanguage(rawValue: id) { settings.setMainLanguage(language) }
            },
            addLanguage: { id in
                if let language = DictationLanguage(rawValue: id) { settings.addLanguage(language) }
            },
            removeLanguage: { id in
                if let language = DictationLanguage(rawValue: id) { settings.removeLanguage(language) }
            },
            setAppLanguage: { app, id in
                if let language = DictationLanguage(rawValue: id) { settings.choose(language, for: app) }
            },
            forgetAppLanguage: { settings.forgetLanguage(of: $0) },
            setMicrophone: { [weak self] uid in self?.choose(microphone: uid) },
            status: { [weak self] action in self?.perform(action) },
            openKeyboardSettings: { [weak self] in self?.sources.openPane(.keyboard) },
            downloadModels: { [weak self] in self?.sources.downloadModels() },
            setShowHaloIn: { settings.showHaloIn = $0.rawValue },
            setShowLatency: { settings.showLatency = $0 },
            setShowLastDictation: { settings.showLastDictation = $0 },
            setOpenNotch: { settings.notchOpenOn = NotchOpenOn(rawValue: $0.rawValue) ?? .hover },
            setTrackpadFeedback: { settings.trackpadFeedback = $0 },
            setShowRecentDictations: { settings.showRecentDictations = $0 },
            setCleanupEnabled: { cleanup.enabled = $0 },
            setWritingPreset: { kind, preset in cleanup.setPreset(preset, for: kind) },
            setWritingFinalPeriod: { kind, period in cleanup.setFinalPeriod(period, for: kind) },
            setWritingLowercase: { kind, lowercase in cleanup.setLowercase(lowercase, for: kind) },
            addAppToKind: { [weak self] kind in self?.chooseApp { cleanup.move($0, to: kind) } },
            removeAppFromKind: { _, id in cleanup.removeApp(id) },
            restoreKind: { [styles = sources.styleNotice] kind in
                if let notice = styles() { notice.restoreDefaults(kind) } else { cleanup.restoreDefaults(for: kind) }
            },
            undoLearnedStyle: { [styles = sources.styleNotice] kind, trait in styles()?.undo(kind, trait) },
            setCleanupLists: { cleanup.lists = $0 },
            setCleanupMatchContext: { cleanup.matchContext = $0 },
            addRulesOnlyApp: { [weak self] in self?.chooseApp { cleanup.add($0) } },
            removeRulesOnlyApp: { cleanup.remove($0) },
            restoreRulesOnlyDefaults: { cleanup.restoreDefaultRulesOnly() },
            downloadCleanupModel: { [weak self] in self?.sources.downloadModel(ModelRegistry.s1MiniQ4KM.id) },
            setLearn: { [weak self] in self?.sources.personalization.learn = $0 },
            setScreenNames: { [weak self] in self?.sources.personalization.screenNames = $0 },
            setAlsoAddToToday: { [notes = sources.notes] in notes.dictationToToday = $0 },
            showAllShortcuts: { [weak self] in self?.sources.showKeyboardShortcuts() })
    }

    /// "Add App…": a file panel limited to applications, starting in /Applications, as a sheet on the window, or on the
    /// Writing style sheet while that is open. `add` gets the chosen bundle's id.
    private func chooseApp(_ add: @escaping @MainActor @Sendable (String) -> Void) {
        guard let window = window?.attachedSheet ?? window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            MainActor.assumeIsolated { add(id) }
        }
    }

    /// The import file panel, as a sheet on the Settings window (D15): plain text, CSV or TSV, and for snippets the
    /// Text Replacements property list.
    private func chooseImportFile(snippets: Bool) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.plainText, .commaSeparatedText, .tabSeparatedText]
        if snippets { types.append(.propertyList) }
        panel.allowedContentTypes = types
        panel.prompt = "Import"
        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    private func choose(microphone uid: String?) {
        let settings = sources.settings
        guard let uid else {
            settings.microphone = .automatic
            settings.microphoneName = nil
            return
        }
        settings.microphoneName = live.environment.devices.first { $0.uid == uid }?.name
        settings.microphone = .device(uid: uid)
    }

    private func perform(_ action: DictationSettingsViewState.StatusAction) {
        switch action {
        case .openInputMonitoring: sources.openPane(.inputMonitoring)
        case .openMicrophone: sources.openPane(.microphone)
        case .openTyping, .chooseTypingApp: sources.openPane(.typing)
        case .showDiagnostics: sources.showDiagnostics()
        case .allowMicrophone:
            Task { [weak self] in
                await self?.sources.requestMicrophone()
                self?.sources.refreshHealth()
            }
        }
    }

    private func refreshEnvironment() {
        let environment = sources.environment()
        if environment != live.environment { live.environment = environment }
    }

    /// Asks the speech service now, then reads its status once a second while Parakeet Ultra or S1-mini loads, or for
    /// up to 30 s while the boosting model starts. Only the first ask is `prepare`: it marks a model that is not
    /// installed or failed loading again, so polling it would never end while the window is open and would restart a
    /// failed load every second (QA DIAG-5).
    private func refreshSpeech() {
        guard speechTask == nil else { return }
        speechTask = Task { [weak self] in
            var boostingPolls = 0
            var first = true
            while !Task.isCancelled {
                guard let ask = first ? self?.sources.fetchSpeech : self?.sources.readSpeech else { return }
                first = false
                let status = await ask()
                guard let self, !Task.isCancelled else { return }
                let boosting = boostingStarting(status) && boostingPolls < 30
                if boosting { boostingPolls += 1 }
                guard status?.engines[.ultra] == .loading || status?.cleanup == .loading || boosting else { break }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.speechTask = nil
        }
    }

    /// The boosting model is on disk and the dictionary has a word, but the service has not loaded it yet (D16).
    private func boostingStarting(_ status: SpeechServiceStatus?) -> Bool {
        guard let status, case .ready = sources.coordinator?.readiness[ModelRegistry.parakeetCtc110m.id],
            !(dictionary?.records.entries.isEmpty ?? true)
        else { return false }
        return status.boosting == .loading || status.boosting == .notInstalled
    }

    /// A finished download changes what the speech service can load, so it is asked again.
    private func observeDownloads() {
        withObservationTracking {
            _ = sources.ultraDownloading()
            _ = sources.coordinator?.readiness[ModelRegistry.s1MiniQ4KM.id]
            _ = sources.coordinator?.readiness[ModelRegistry.parakeetCtc110m.id]
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.isKey { self.refreshSpeech() }
                self.observeDownloads()
            }
        }
    }

    // MARK: Meter

    /// The meter follows the window's key state, the selected pane, the Microphone grant, running dictations and the
    /// chosen device.
    private func observeMeterConditions() {
        withObservationTracking {
            _ = tabs?.selection.label
            _ = sources.report().microphone
            _ = sources.dictationRunning()
            _ = sources.settings.microphone
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateMeter()
                self?.observeMeterConditions()
            }
        }
    }

    private var tabs: SettingsTabViewController? {
        window?.contentViewController as? SettingsTabViewController
    }

    /// Only the Dictation pane draws the meter, so About, Acknowledgements and the other panes never turn the
    /// microphone on.
    private func updateMeter() {
        let wanted =
            isKey && tabs?.selection.label == Self.meterPane && sources.report().microphone == .granted
            && !sources.dictationRunning() && sources.termsAccepted()
        guard wanted else {
            stopMeter()
            return
        }
        let device = resolvedDevice()
        if capture != nil, meterDevice == .some(device) { return }
        stopMeter()
        startMeter(device: device)
    }

    private func resolvedDevice() -> String? {
        let environment = live.environment
        return sources.settings.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed
        ).device?.uid
    }

    private func startMeter(device: String?) {
        let capture = sources.makeCapture()
        capture.select(deviceUID: device)
        do {
            try capture.start()
        } catch {
            return
        }
        self.capture = capture
        meterDevice = .some(device)
        let events = capture.events
        captureEvents = Task { [weak self] in
            for await _ in events {
                // A device change or loss: read the devices again and follow the resolution.
                self?.refreshEnvironment()
                self?.meterDevice = nil
                self?.updateMeter()
            }
        }
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let capture = self.capture else { return }
                let level = capture.level
                if abs(level - live.level) >= 0.1 { live.level = level }
                try? await Task.sleep(for: Self.meterInterval)
            }
        }
    }

    private func stopMeter() {
        meterTask?.cancel()
        meterTask = nil
        captureEvents?.cancel()
        captureEvents = nil
        capture?.stop()
        capture = nil
        meterDevice = nil
        live.level = MicrophoneCapture.floor
    }
}

/// What the live window holds besides the observable sources: the devices, the login item, the meter's level and the Acknowledgements requests.
@Observable final class SettingsLive {
    var environment = InputEnvironment(defaultInput: nil, devices: [], lidClosed: false)
    var loginItem = GeneralSettingsViewState.LoginItem.notRegistered
    var loginItemFailed = false
    var level = MicrophoneCapture.floor
    var selectedLanguageModel: ModelSpec.ID?
    /// Where Dictation opens next; each request draws the pane anew, so it scrolls or opens its sheet again.
    struct DictationOpening: Equatable {
        var section: String
        var style: WritingKind?
        var request: Int
    }
    var dictationOpening: DictationOpening?
    /// Counts Help › Acknowledgements requests; About scrolls to its Acknowledgements section on each.
    var acknowledgementsRequest = 0
    /// Advanced's Copy Report just copied the report.
    var reportCopied = false
    /// Bumped when a recorded chord changes, so the panes that name a chord draw again.
    var shortcutsRevision = 0
    /// Reduce Motion, so the Open the notch footnote describes the membrane only when it exists (add-notch-membrane
    /// M15).
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    /// Calendar's authorization for Settings › Meetings, read when the window becomes key and after Allow.
    var calendar = CalendarAccess.notDetermined
}

private struct MeetingsHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.MeetingsSources
    let calendarService: CalendarService?
    let openPane: @MainActor (SystemSettingsPane) -> Void

    var body: some View {
        let settings = sources.settings
        MeetingsSettingsView(
            state: MeetingsPaneBuilder.state(
                settings: settings, calendar: live.calendar, models: sources.models(),
                summaryNote: sources.summaryNote()),
            actions: MeetingsSettingsActions(
                setAskWhenCallStarts: { settings.askWhenCallStarts = $0 },
                setRecognizeCallsFromCalendar: { settings.recognizeCallsFromCalendar = $0 },
                setCaptureAllAppAudio: { settings.captureAllAppAudio = $0 },
                setAutoStopSilence: { settings.autoStopSilence = $0 },
                setConsentReminder: { settings.consentReminder = $0 },
                setSeparateSpeakers: { settings.separateSpeakers = $0 },
                setShowsLiveCaptions: { settings.showLiveCaptions = $0 },
                setSummarizes: { settings.summarizeAutomatically = $0 },
                setTemplate: { settings.summaryTemplate = MeetingSummaryTemplate(rawValue: $0) ?? .general },
                meetingAudio: { action in
                    switch action {
                    case .openSettings: openPane(.systemAudio)
                    case .turnOn, .allow: sources.setUp()
                    }
                },
                calendar: { action in
                    switch action {
                    case .openSettings:
                        if let calendarService {
                            Task {
                                await calendarService.recoverAccess { openPane(.calendars) }
                                live.calendar = sources.calendarAccess()
                            }
                        } else {
                            openPane(.calendars)
                        }
                    case .allow, .turnOn:
                        Task {
                            await sources.requestCalendar()
                            live.calendar = sources.calendarAccess()
                        }
                    }
                },
                setUp: { sources.setUp() },
                download: { sources.download($0) }),
            recorder: sources.recorder, markRecorder: sources.markRecorder)
    }
}

private struct GeneralHost: View {
    let live: SettingsLive
    let settings: DictationSettings
    let updates: UpdateController?
    let titles: SettingsWindowController.TitlesSection?
    let actions: GeneralSettingsActions

    var body: some View {
        var state = GeneralSettingsViewState(
            loginItem: live.loginItem, loginItemFailed: live.loginItemFailed,
            menuBarIconHidden: StatusItemPlacement.current.hidden,
            notices: Self.notices(settings), updates: updates?.settingsState)
        titles?.fill(&state)
        return GeneralSettingsView(state: state, actions: actions)
    }

    /// The Notices rows from the stored settings (improve-notch-island D20).
    static func notices(_ settings: DictationSettings) -> GeneralSettingsViewState.Notices {
        GeneralSettingsViewState.Notices(
            showAttention: settings.showAttentionNotices, showBackground: settings.showBackgroundNotices,
            keep: GeneralSettingsViewState.KeepNotices(rawValue: settings.keepNoticesOnScreen.rawValue) ?? .standard,
            announceListening: GeneralSettingsViewState.AnnounceListening(
                rawValue: settings.announceListening.rawValue) ?? .headphonesElseTone)
    }
}

private struct DictationHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources
    let actions: DictationSettingsActions

    private static func withReduceMotion(_ on: Bool, _ make: () -> SettingsInputs) -> SettingsInputs {
        var inputs = make()
        inputs.reduceMotion = on
        return inputs
    }

    var body: some View {
        var inputs = Self.withReduceMotion(live.reduceMotion) {
            SettingsInputs(
                settings: sources.settings, personalization: sources.personalization, report: sources.report(),
                environment: live.environment,
                listener: sources.listener(), backgroundDelivery: sources.backgroundDelivery(),
                inactiveSeconds: sources.inactiveSeconds(), speech: sources.speech(),
                ultraDownloading: sources.ultraDownloading(),
                level: live.level, cleanup: sources.cleanup, apps: sources.apps,
                cleanupModel: sources.coordinator?.readiness[ModelRegistry.s1MiniQ4KM.id],
                lowPower: sources.lowPower.isOn, historyOn: sources.history.state.keep != DictationKeep.off.rawValue,
                shortcuts: sources.shortcuts(), notchAvailable: IslandLiveLink.islandAvailable())
        }
        // Read again when VoiceOver changes: that observation bumps `shortcutsRevision` (issue #134).
        inputs.voiceOverRunning = NSWorkspace.shared.isVoiceOverEnabled
        inputs.commandsNeedModel = sources.languageModels?.commandModel == .missing
        let _ = live.shortcutsRevision
        var state = SettingsInputs.makeState(inputs)
        state.alsoAddToToday = sources.notes.dictationToToday
        return DictationSettingsView(
            state: state, actions: actions, recorder: sources.recorder, appIcon: SettingsInputs.appIcon,
            scrollTarget: live.dictationOpening?.section, openingStyle: live.dictationOpening?.style
        )
        .id(live.dictationOpening?.request ?? 0)
    }
}

private struct NotesHost: View {
    let sources: SettingsWindowController.Sources
    @State private var templates: [NotesSettingsViewState.Template] = []

    var body: some View {
        let notes = sources.notes
        NotesSettingsView(
            state: NotesPaneBuilder.state(notes, templates: templates),
            actions: NotesSettingsActions(
                setDailyTitleFormat: { notes.dailyTitleFormat = $0 },
                setDailyTemplate: { notes.dailyTemplateID = $0 },
                setKeepsFormatting: { notes.keepsFormatting = $0 }),
            recorder: sources.openTodayRecorder
        )
        .task { templates = await sources.templates() }
    }
}

private struct DictionaryHost: View {
    let model: DictionaryPaneModel

    var body: some View {
        DictionarySettingsView(state: model.state, actions: model.actions)
    }
}

private struct SnippetsHost: View {
    let model: SnippetsPaneModel

    var body: some View {
        SnippetsSettingsView(state: model.state, actions: model.actions)
    }
}

private struct ModelsHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources

    var body: some View {
        ModelsSettingsView(
            state: ModelsPaneBuilder.state(
                settings: sources.settings, speech: sources.speech(), coordinator: sources.coordinator,
                selfTests: sources.selfTests, choice: sources.downloadChoice,
                modelDownloadsOffline: sources.network?.isOffline ?? false,
                searchIndex: sources.semanticLibrary?.status),
            actions: ModelsSettingsActions(
                setChoice: { sources.settings.speechPin = SpeechChoiceMap.pin($0) },
                download: { id in
                    sources.onboardingInstalls?.unskip(id)
                    sources.coordinator?.requestDownload(id)
                },
                verify: { id in
                    let coordinator = sources.coordinator
                    Task { await coordinator?.verify(id) }
                },
                showInFinder: { id in
                    if case .ready(let url) = sources.coordinator?.readiness[id] {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                },
                remove: { id in
                    guard id != ModelRegistry.parakeetUltra.id, id != ModelRegistry.s1MiniQ4KM.id else { return }
                    sources.removeModels([id])
                },
                toggle: { sources.downloadChoice.toggle($0) },
                downloadSelected: { sources.downloadModels() },
                checkAgain: { sources.selfTests?.checkAgain($0) },
                useFallback: { sources.selfTests?.useFallback(for: $0) }),
            languageModels: sources.languageModels.map {
                var input = LanguageModelFacts.live($0, resources: sources.coordinator).input
                input.modelDownloadsOffline = sources.network?.isOffline ?? false
                return input
            },
            languageActions: LanguageModelActions.make(sources.languageModels, resources: sources.coordinator),
            selectedLanguageModel: live.selectedLanguageModel,
            addedModels: sources.addedModels.flatMap { added in
                sources.addModel.map {
                    AddedModelsPane.live(added, $0, offline: sources.network?.isOffline ?? false)
                }
            }
        )
        // Polls the service's status only while the pane shows and the connection is already live (D16).
        .onAppear { sources.languageModels?.setModelsPaneVisible(true) }
        .onDisappear {
            sources.languageModels?.setModelsPaneVisible(false)
            sources.addModel?.close()
        }
        .task {
            while !Task.isCancelled {
                await sources.semanticLibrary?.refresh()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}

struct AskSettingsHost: View {
    struct Sources {
        let settings: AskSettings
        let store: LocalStore
        let modelChoices: @MainActor () -> [AskSettingsView.ModelChoice]
        let model: Binding<String?>
        let getModel: @MainActor () -> Void
        let shortcut: @MainActor () -> QuickAskShortcut?
        let lookup: @MainActor () -> ShortcutLookup
        /// Delete All Chats…, through Ask's runner so replies still writing stop first.
        let deleteAll: @MainActor (_ erase: Bool, UndoManager) async throws -> Void
        /// Keep chats deleted these chats, so the main window and Quick Ask let go of them.
        let chatsExpired: @MainActor ([String]) async -> Void
        var webSearch: AskWebProviderSettings? = nil
        /// Nil while this build does not offer connected tools.
        var connectedTools: ConnectedTools? = nil
        var now: @MainActor () -> Date = { Date() }
    }

    let sources: Sources
    /// The Settings window's undo manager.
    let undoManager: UndoManager
    @State private var storage: String?
    @State private var question: AskSettingsView.RetentionQuestion?
    @State private var notice: String?

    static func storageLine(_ bytes: Int64) -> String {
        "Chats use \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) on this Mac"
    }

    /// The Model picker: "Same as main model" or "Automatic" first, a saved choice that can no longer answer (kept
    /// visible and disabled), then every model that qualifies for Ask.
    static func modelChoices(for coordinator: LanguageModelCoordinator) -> [AskSettingsView.ModelChoice] {
        let qualified = coordinator.qualifiedAskModels
        let saved = coordinator.askModelOverride
        guard !qualified.isEmpty || saved != nil else { return [] }
        let main = qualified.first { $0.id == coordinator.mainModelID }
        let title =
            main.map { "Same as main model (\($0.displayName))" }
            ?? qualified.first.map { "Automatic (\($0.displayName))" } ?? "Automatic"
        var choices: [AskSettingsView.ModelChoice] = [.init(id: nil, title: title)]
        if let saved, !qualified.contains(where: { $0.id == saved.id }) {
            let fallback = (main ?? qualified.first).map { " (using \($0.displayName))" } ?? ""
            choices.append(
                .init(id: saved.id, title: "\(saved.displayName) unavailable\(fallback)", isAvailable: false))
        }
        choices += qualified.map { .init(id: $0.id, title: $0.displayName) }
        return choices
    }

    /// Web search, then connected tools: the two ways that Ask can reach outside this Mac.
    private var webSearchSection: AnyView? {
        guard sources.webSearch != nil || sources.connectedTools != nil else { return nil }
        return AnyView(
            Group {
                if let webSearch = sources.webSearch { AskWebProviderSettingsSection(settings: webSearch) }
                if let tools = sources.connectedTools { ConnectedToolsHost(tools: tools) }
            })
    }

    /// Ask from any app: the Quick Ask chord's checkbox and recorder, with the refused sentence when macOS did not
    /// accept the chord (add-ask D12).
    @ViewBuilder private func shortcutRows(_ shortcut: QuickAskShortcut) -> some View {
        Toggle(
            "Ask from any app",
            isOn: Binding(
                get: { shortcut.state.seen && shortcut.state.checked },
                set: { shortcut.rowSeen(checked: $0) }))
        LabeledContent("Quick Ask shortcut") {
            InAppShortcuts.recorder(.quickAsk) { shortcut.apply() }
        }
        if shortcut.quickAskChordRefused {
            Text(Self.refusedLine(sources.lookup().menuKey(.quickAsk).map(AppDelegate.chordDisplay)))
                .font(.footnote)
        }
    }

    /// The sentence under the recorder when macOS did not accept the chord (add-ask D12).
    static func refusedLine(_ chord: String?) -> String {
        "macOS didn't accept \(chord ?? "that shortcut"). Record another shortcut."
    }

    private var keepChats: Binding<AskSettingsView.KeepChats> {
        let settings = sources.settings
        return Binding(
            get: { settings.keepChats },
            set: { choice in
                // A longer window (or Forever) deletes nothing, so it applies at once; a shorter one asks first
                // when it would delete chats now.
                guard let days = choice.days, (settings.keepChats.days ?? .max) > days else {
                    settings.keepChats = choice
                    return
                }
                Task {
                    let count = (try? await sources.store.askRetentionPreview(keepDays: days, at: sources.now())) ?? 0
                    if count == 0 {
                        settings.keepChats = choice
                    } else {
                        question = .init(choice: choice, count: count)
                    }
                }
            })
    }

    private func answerRetention(_ confirmed: Bool) {
        guard let pending = question else { return }
        question = nil
        guard confirmed else { return }
        sources.settings.keepChats = pending.choice
        Task {
            let expired = (try? await sources.store.expireChats(keepDays: pending.choice.days, at: sources.now())) ?? []
            await sources.chatsExpired(expired)
            await refreshStorage()
        }
    }

    private func deleteAll(erase: Bool) {
        Task {
            do {
                try await sources.deleteAll(erase, undoManager)
                notice = nil
            } catch {
                notice = "Couldn’t delete your chats. Try again."
            }
            await refreshStorage()
        }
    }

    private func refreshStorage() async {
        do {
            let bytes = try await sources.store.askStorageBytes()
            guard !Task.isCancelled else { return }
            storage = Self.storageLine(bytes)
        } catch {
            guard !Task.isCancelled else { return }
            storage = "Chat storage is unavailable."
        }
    }

    var body: some View {
        @Bindable var settings = sources.settings
        let shortcut = sources.shortcut().map { AnyView(shortcutRows($0)) }
        AskSettingsView(
            modelChoices: sources.modelChoices(), model: sources.model, idleTimeout: $settings.idleTimeout,
            keepChats: keepChats, retentionQuestion: question, storage: notice ?? storage, shortcut: shortcut,
            webSearchSection: webSearchSection, getModel: sources.getModel,
            answerRetention: { answerRetention($0) }, deleteAll: { deleteAll(erase: $0) },
            usesMemory: settings.memory.isOffered ? $settings.usesMemory : nil,
            memories: .memories(from: "your chats", in: sources.store, isOffered: settings.memory.isOffered) {
                try await $0.memoryLoss(fromAll: .ask)
            },
            // Shown once Ask has tools (add-agent-tools D17).
            changesLibrary: AgentOffer.isEnabled ? $settings.changesLibrary : nil
        )
        .task { await refreshStorage() }
    }
}

struct PrivacyHost: View {
    let sources: SettingsWindowController.Sources

    private var askWebAvailable: Bool { sources.ask?.webSearch != nil }

    var offline: Binding<Bool>? {
        guard let network = sources.network else { return nil }
        return Binding(get: { network.isOffline }, set: { network.setOffline($0) })
    }

    var body: some View {
        let history = sources.history
        let notes = sources.notes
        let meetings = sources.meetings?.retention
        var state = PrivacyPaneBuilder.state(sources.report(), history: history.state, meetings: meetings?.state)
        state.textServicesAllowed = notes.textServicesAllowed
        state.suggestsNames = notes.suggestsNames
        return PrivacySettingsView(
            state: state,
            actions: PrivacySettingsActions(
                openPermission: { id in
                    switch id {
                    case "microphone": sources.openPane(.microphone)
                    case "typing": sources.openPane(.typing)
                    default: sources.openPane(.inputMonitoring)
                    }
                },
                openPolicy: { sources.openLegal("privacy") },
                openTerms: { sources.openLegal("terms") },
                deleteModels: {
                    // Every model Halo downloaded, the meeting models (add-meeting-capture D17) and the language
                    // models (add-llm-service D16) included. The speech and cleanup models stay out of the next
                    // launch's resume until downloaded again.
                    sources.removeModels(ModelRegistry.all.map(\.id))
                    let coordinator = sources.coordinator
                    let installs = sources.onboardingInstalls
                    let llm = sources.languageModels
                    let added = sources.addedModels
                    let languageSpecs = llm?.specs ?? []
                    for spec in languageSpecs { llm?.removing(spec.id) }
                    Task {
                        // Only the setup models join the launch resume, so only they are marked as removed.
                        await SettingsWindowController.removeModels(
                            ModelRegistry.all.map(\.id), using: installs, coordinator: coordinator)
                        for spec in languageSpecs { await coordinator?.remove(spec.id) }
                        await added?.removeAll()
                    }
                },
                resetSettings: { sources.resetSettings() },
                setKeep: { id in
                    guard let keep = DictationKeep(rawValue: id) else { return }
                    Task { await history.setKeep(keep) }
                },
                setAudio: { id in
                    guard let audio = DictationAudioKeep(rawValue: id) else { return }
                    Task { await history.setAudio(audio) }
                },
                confirmHistoryChange: { history.confirm() },
                cancelHistoryChange: { history.cancel() },
                deleteAllDictations: { Task { await history.trashAll() } },
                eraseAllDictations: { Task { await history.deleteAll() } },
                undoDeleteAll: { Task { await history.undoTrashAll() } },
                setTextServices: { notes.textServicesAllowed = $0 },
                setSuggestsNames: { notes.suggestsNames = $0 },
                setMeetingAudio: { id in
                    guard let choice = MeetingAudioRetention(rawValue: id) else { return }
                    Task { await meetings?.set(choice, track: .me) }
                },
                setOthersMeetingAudio: { id in
                    guard let choice = MeetingAudioRetention(rawValue: id) else { return }
                    Task { await meetings?.set(choice, track: .others) }
                },
                confirmMeetingChange: { Task { await meetings?.confirm() } },
                cancelMeetingChange: { meetings?.cancel() },
                deleteAllMeetingAudio: { Task { await meetings?.deleteAll() } }),
            offline: offline, askWebAvailable: askWebAvailable, recoverySection: recoverySection,
            memories: .memories(
                from: "your dictations", in: sources.ask?.store,
                isOffered: sources.ask?.settings.memory.isOffered == true
            ) { try await $0.memoryLoss(fromAll: .dictation) })
    }

    private var recoverySection: AnyView? {
        guard let recovery = sources.recovery else { return nil }
        return AnyView(
            Group {
                Section {
                    HStack {
                        Text("Recovery Key")
                        Spacer()
                        switch recovery.status {
                        case .confirmed:
                            Text("Verified").foregroundStyle(.secondary)
                        case .locked:
                            Button("Enter Key…", action: sources.verifyRecovery)
                        default:
                            Button("Verify Key…", action: sources.verifyRecovery)
                        }
                    }
                } header: {
                    Text("Library Recovery")
                }
                if let export = sources.exportVault {
                    Section {
                        Button("Export as Obsidian Vault…") { export(.markdown) }
                        Button("Export Everything…") { export(.jsonl) }
                    } header: {
                        Text("Export")
                    }
                    .disabled(recovery.status == nil || recovery.status == .locked)
                }
            })
    }
}

private struct AdvancedHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources
    let copyReport: @MainActor @Sendable () -> Void

    var body: some View {
        let history = sources.history
        AdvancedSettingsView(
            state: AdvancedSettingsViewState(showFineness: history.showFineness, reportCopied: live.reportCopied),
            actions: AdvancedSettingsActions(
                showDiagnostics: { sources.showDiagnostics() },
                copyReport: copyReport,
                resetSettings: { sources.resetSettings() },
                setShowFineness: { history.setShowFineness($0) }))
    }
}

struct AboutHost: View {
    let sources: SettingsWindowController.Sources
    var live: SettingsLive?

    var body: some View {
        AboutSettingsView(
            state: AboutPaneBuilder.current(
                languageModels: (sources.languageModels.map { llm in
                    llm.specs.filter { llm.installedIDs.contains($0.id) }
                } ?? []) + (sources.addedModels?.installedSpecs ?? [])),
            actions: actions, acknowledgementsRequest: live?.acknowledgementsRequest ?? 0)
    }

    var actions: AboutSettingsActions {
        AboutSettingsActions(
            openPolicy: { sources.openLegal("privacy") },
            openTerms: { sources.openLegal("terms") },
            openSource: { sources.openBrowser(Self.source) },
            openIssues: { sources.openBrowser(Self.issues) },
            openLicense: { sources.openBrowser(Self.license) },
            openLicensing: { sources.openBrowser(Self.licensing) },
            openCreditLicense: { sources.openLegal($0) },
            openThirdPartyNotices: AboutPaneBuilder.noticeAction("ThirdPartyNotices") { notices in
                LegalWindowController.shared.showThirdPartyNotices(notices)
            },
            openSparkleNotice: AboutPaneBuilder.noticeAction("Sparkle-LICENSE") { notice in
                LegalWindowController.shared.showSparkleNotice(notice)
            })
    }

    private static let source = URL(string: "https://github.com/camkeith/halo")!
    private static let issues = URL(string: "https://github.com/camkeith/halo/issues")!
    private static let license = URL(string: "https://github.com/camkeith/halo/blob/develop/LICENSE")!
    private static let licensing = URL(string: "https://github.com/camkeith/halo/blob/develop/LICENSING.md")!
}
