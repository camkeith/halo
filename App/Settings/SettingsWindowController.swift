import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window: one instance, an `NSTabViewController` with the toolbar tab style and the panes that have
/// data today (General, Dictation, Dictionary, Snippets, Meetings with a library, Always-on, Models, Privacy, Advanced,
/// About), opening on Dictation. Titled, closable, not resizable, full-size content, at the token size (wide enough
/// for every tab, add-personalization D16). Each pane owns one scroll view (a grouped form, or the Dictionary and
/// Snippets tables) and paints `ground` under the toolbar. Changes write settings at once; dictionary and snippet
/// edits are journaled and undone through the window's undo manager. The Microphone meter runs its own capture only
/// while the window is key, Microphone is allowed and no dictation runs.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Where the window reads and what it does; the app passes the live pieces, tests pass fakes.
    struct Sources {
        var settings: DictationSettings
        var cleanup: CleanupSettings
        /// The learning switches (add-personalization D16).
        var personalization: PersonalizationSettings
        /// The dictionary and snippets once the library is open; nil before, or while it is locked.
        var personalStore: @MainActor () -> PersonalizationStore?
        /// The common-word answers for the Dictionary pane's sounds-like note (D5).
        var commonWords: SpellCheckerCommonWords
        var alwaysOn: AlwaysOnSettings
        /// Dictation history windows, Delete All and the fineness switch (add-dictation-history D5, D6).
        var history: HistorySettingsModel
        var network: ModelEgressSettings? = nil
        /// The health report (observable through `HealthMonitor`).
        var report: @MainActor () -> HealthReport
        var refreshHealth: @MainActor () -> Void
        var listener: @MainActor () -> ListenerState
        var backgroundDelivery: @MainActor () -> BackgroundDelivery
        /// A dictation is listening, paused or finalizing.
        var dictationRunning: @MainActor () -> Bool
        var inactiveSeconds: @MainActor () -> TimeInterval
        var environment: @MainActor () -> InputEnvironment
        /// Asks the speech service for its status.
        var fetchSpeech: @MainActor () async -> SpeechServiceStatus?
        /// Parakeet Ultra's download or verification runs (observable through `ResourceCoordinator`).
        var ultraDownloading: @MainActor () -> Bool
        var makeCapture: @MainActor () -> any MicrophoneCapturing
        var loginItem: LoginItem
        var recorder: @MainActor (DictationSettingsViewState.Shortcut) -> AnyView
        var openPane: @MainActor (SystemSettingsPane) -> Void
        var requestMicrophone: @MainActor () async -> Void
        var showDiagnostics: @MainActor () -> Void
        var downloadModels: @MainActor () -> Void
        /// Starts the download of one model, or its re-download through staging after a failed check.
        var downloadModel: @MainActor (ModelSpec.ID) -> Void
        var downloadChoice: DownloadChoice
        var coordinator: ResourceCoordinator?
        /// The language models (add-llm-service D16); nil in a test host.
        var languageModels: LanguageModelCoordinator? = nil
        var resetOnboarding: @MainActor () -> Void
        var resetSettings: @MainActor () -> Void
        var copyReport: @MainActor () -> Void
        var openLegal: @MainActor (String) -> Void
        var openBrowser: @MainActor (URL) -> Void
        /// Finds the "Keep my wording in" apps.
        var apps: AppLookup
        var lowPower: LowPowerState
        /// Settings › Meetings and Privacy's meeting rows (add-meeting-capture D17); nil until the library opens
        /// meetings, and in tests that do not need them.
        var meetings: MeetingsSources? = nil
        /// Opens the Keyboard Shortcuts window in front of Settings (add-onboarding-shortcuts D12).
        var showKeyboardShortcuts: @MainActor () -> Void = {}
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
        var models: @MainActor () -> [MeetingModelRow]
        var download: @MainActor (String) -> Void
    }

    struct Tab {
        var label: String
        var symbol: String
        var view: AnyView
    }

    static var contentSize: NSSize {
        NSSize(width: HaloTokens.Layout.settingsWindowWidth, height: HaloTokens.Layout.settingsWindowHeight)
    }

    /// A window over the panes; the live window, the snapshot fixtures and tests use it. `selectedIndex` 1 is Dictation.
    /// The delegate is set before the panes load, so the window's undo manager is the delegate's from the start.
    static func makeWindow(
        tabs panes: [Tab], selectedIndex: Int = 1, delegate: (any NSWindowDelegate)? = nil
    ) -> NSWindow {
        let size = contentSize
        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        for pane in panes {
            tabs.symbols[pane.label] = pane.symbol
            tabs.addTabViewItem(item(pane.view, label: pane.label, symbol: pane.symbol, size: size))
        }
        tabs.selectedTabViewItemIndex = panes.isEmpty ? 0 : min(max(selectedIndex, 0), panes.count - 1)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.delegate = delegate
        window.toolbarStyle = .preference
        // Without it macOS 26 draws the preference toolbar over an opaque band with a hairline, whatever scrolls
        // below; with it the pane's ground runs under the toolbar and the tabs sit on glass (measured 2026-12-04).
        window.titlebarAppearsTransparent = true
        window.contentViewController = tabs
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
    /// The device the meter captures from, so a change restarts it.
    private var meterDevice: String??

    /// How often the meter samples the capture's level.
    private static let meterInterval: Duration = .milliseconds(33)

    init(sources: Sources) {
        self.sources = sources
        super.init()
        let coordinator = sources.coordinator
        let live = live
        let boosting = ModelRegistry.parakeetCtc110m.id
        dictionary = DictionaryPaneModel(
            environment: DictionaryPaneModel.Environment(
                store: sources.personalStore, commonWords: sources.commonWords,
                language: { sources.settings.language },
                boosting: {
                    DictionaryPaneModel.boosting(
                        readiness: coordinator?.readiness[boosting], service: live.speech?.boosting)
                },
                downloadBoosting: {
                    switch coordinator?.readiness[boosting] {
                    case .failed, .ready: _ = coordinator?.redownload(boosting)
                    // A paused download resumes; a queued one stays in place (add-llm-service D12).
                    case .missing, .queued, .paused, .downloading, .verifying, .none:
                        _ = coordinator?.install(boosting)
                    }
                },
                cancelBoosting: { coordinator?.cancel(boosting) },
                chooseFile: { [weak self] in await self?.chooseImportFile(snippets: false) }))
        snippets = SnippetsPaneModel(
            environment: SnippetsPaneModel.Environment(
                store: sources.personalStore,
                chooseFile: { [weak self] in await self?.chooseImportFile(snippets: true) }))
        dictionary.undoManager = undoManager
        snippets.undoManager = undoManager
    }

    isolated deinit {
        stopMeter()
        speechTask?.cancel()
    }

    /// The meter's capture runs (tests read it).
    var meterRunning: Bool { capture != nil }

    func show() {
        show(tab: nil)
    }

    /// Brings the window forward and, when `tab` names a pane, selects it.
    func show(tab label: String?) {
        let window = window ?? makeLiveWindow()
        if let label, let tabs = window.contentViewController as? NSTabViewController,
            let index = tabs.tabViewItems.firstIndex(where: { $0.label == label })
        {
            tabs.selectedTabViewItemIndex = index
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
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
        reloadLibrary()
        sources.refreshHealth()
        refreshEnvironment()
        live.loginItem = sources.loginItem.status()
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
        updateMeter()
        speechTask?.cancel()
        speechTask = nil
    }

    // MARK: Window

    private func makeLiveWindow() -> NSWindow {
        var panes = [
            Tab(label: "General", symbol: "gearshape", view: AnyView(GeneralHost(live: live, actions: generalActions))),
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
                    view: AnyView(MeetingsHost(live: live, sources: meetings, openPane: sources.openPane))))
        }
        panes += [
            Tab(label: "Always-on", symbol: "waveform", view: AnyView(AlwaysOnHost(sources: sources))),
            Tab(label: "Models", symbol: "square.stack.3d.up", view: AnyView(ModelsHost(live: live, sources: sources))),
            Tab(label: "Privacy", symbol: "hand.raised", view: AnyView(PrivacyHost(sources: sources))),
            Tab(label: "Advanced", symbol: "slider.horizontal.3", view: AnyView(AdvancedHost(sources: sources))),
            Tab(label: "About", symbol: "info.circle", view: AnyView(AboutHost(sources: sources))),
        ]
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

    private var generalActions: GeneralSettingsActions {
        GeneralSettingsActions(
            setOpenAtLogin: { [weak self] on in
                guard let self else { return }
                sources.loginItem.set(on)
                live.loginItem = sources.loginItem.status()
            },
            openLoginItems: { [weak self] in self?.sources.loginItem.openSystemSettingsLoginItems() },
            rerunSetup: { [weak self] in self?.sources.resetOnboarding() })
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
            setLanguage: { id in
                if let language = DictationLanguage(rawValue: id) { settings.language = language }
            },
            setMicrophone: { [weak self] uid in self?.choose(microphone: uid) },
            status: { [weak self] action in self?.perform(action) },
            openKeyboardSettings: { [weak self] in self?.sources.openPane(.keyboard) },
            downloadModels: { [weak self] in self?.sources.downloadModels() },
            setShowHaloIn: { settings.showHaloIn = $0.rawValue },
            setShowLatency: { settings.showLatency = $0 },
            setShowLastDictation: { settings.showLastDictation = $0 },
            setCleanupEnabled: { cleanup.enabled = $0 },
            setCleanupStyle: { style in cleanup.style = CleanupStyle(rawValue: style.rawValue) ?? .standard },
            setCleanupLists: { cleanup.lists = $0 },
            setCleanupMatchContext: { cleanup.matchContext = $0 },
            addRulesOnlyApp: { [weak self] in self?.chooseRulesOnlyApp() },
            removeRulesOnlyApp: { cleanup.remove($0) },
            restoreRulesOnlyDefaults: { cleanup.restoreDefaultRulesOnly() },
            downloadCleanupModel: { [weak self] in self?.sources.downloadModel(ModelRegistry.s1MiniQ4KM.id) },
            setLearn: { [weak self] in self?.sources.personalization.learn = $0 },
            setScreenNames: { [weak self] in self?.sources.personalization.screenNames = $0 },
            showAllShortcuts: { [weak self] in self?.sources.showKeyboardShortcuts() })
    }

    /// "Add App…": a file panel limited to applications, starting in /Applications, as a sheet on the window. The
    /// chosen bundle's id joins the rules-only list.
    private func chooseRulesOnlyApp() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Add"
        let cleanup = sources.cleanup
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            MainActor.assumeIsolated { cleanup.add(id) }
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
        case .openTyping: sources.openPane(.typing)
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

    /// Asks the speech service now, then once a second while Parakeet Ultra or S1-mini loads, or for up to 30 s while
    /// the boosting model starts.
    private func refreshSpeech() {
        guard speechTask == nil else { return }
        speechTask = Task { [weak self] in
            var boostingPolls = 0
            while !Task.isCancelled {
                guard let fetch = self?.sources.fetchSpeech else { return }
                let status = await fetch()
                guard let self, !Task.isCancelled else { return }
                if let status { live.speech = status }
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

    /// The meter follows the window's key state, the Microphone grant, running dictations and the chosen device.
    private func observeMeterConditions() {
        withObservationTracking {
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

    private func updateMeter() {
        let wanted = isKey && sources.report().microphone == .granted && !sources.dictationRunning()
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

/// What the live window holds besides the observable sources: the devices, the speech status, the login item and the
/// meter's level.
@Observable final class SettingsLive {
    var environment = InputEnvironment(defaultInput: nil, devices: [], lidClosed: false)
    var speech: SpeechServiceStatus?
    var loginItem = GeneralSettingsViewState.LoginItem.notRegistered
    var level = MicrophoneCapture.floor
    /// Calendar's authorization for Settings › Meetings, read when the window becomes key and after Allow.
    var calendar = CalendarAccess.notDetermined
}

private struct MeetingsHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.MeetingsSources
    let openPane: @MainActor (SystemSettingsPane) -> Void

    var body: some View {
        let settings = sources.settings
        MeetingsSettingsView(
            state: MeetingsPaneBuilder.state(settings: settings, calendar: live.calendar, models: sources.models()),
            actions: MeetingsSettingsActions(
                setAskWhenCallStarts: { settings.askWhenCallStarts = $0 },
                setAutoStopSilence: { settings.autoStopSilence = $0 },
                setConsentReminder: { settings.consentReminder = $0 },
                meetingAudio: { action in
                    switch action {
                    case .openSettings: openPane(.systemAudio)
                    case .turnOn, .allow: sources.setUp()
                    }
                },
                calendar: { action in
                    switch action {
                    case .openSettings: openPane(.calendars)
                    case .allow, .turnOn:
                        Task {
                            await sources.requestCalendar()
                            live.calendar = sources.calendarAccess()
                        }
                    }
                },
                setUp: { sources.setUp() },
                download: { sources.download($0) }),
            recorder: sources.recorder)
    }
}

private struct GeneralHost: View {
    let live: SettingsLive
    let actions: GeneralSettingsActions

    var body: some View {
        GeneralSettingsView(state: GeneralSettingsViewState(loginItem: live.loginItem), actions: actions)
    }
}

private struct DictationHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources
    let actions: DictationSettingsActions

    var body: some View {
        let inputs = SettingsInputs(
            settings: sources.settings, personalization: sources.personalization, report: sources.report(),
            environment: live.environment,
            listener: sources.listener(), backgroundDelivery: sources.backgroundDelivery(),
            inactiveSeconds: sources.inactiveSeconds(), speech: live.speech,
            ultraDownloading: sources.ultraDownloading(),
            level: live.level, cleanup: sources.cleanup, apps: sources.apps,
            cleanupModel: sources.coordinator?.readiness[ModelRegistry.s1MiniQ4KM.id],
            lowPower: sources.lowPower.isOn)
        DictationSettingsView(
            state: SettingsInputs.makeState(inputs), actions: actions, recorder: sources.recorder,
            appIcon: SettingsInputs.appIcon)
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

private struct AlwaysOnHost: View {
    let sources: SettingsWindowController.Sources

    var body: some View {
        AlwaysOnSettingsView(
            state: AlwaysOnSettingsViewState(audioRetention: sources.alwaysOn.audioRetention.rawValue),
            actions: AlwaysOnSettingsActions(
                setAudioRetention: { id in
                    if let value = AlwaysOnAudioRetention(rawValue: id) {
                        sources.alwaysOn.audioRetention = value
                    }
                }))
    }
}

private struct ModelsHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources

    var body: some View {
        ModelsSettingsView(
            state: ModelsPaneBuilder.state(
                settings: sources.settings, speech: live.speech, coordinator: sources.coordinator,
                choice: sources.downloadChoice, modelDownloadsOffline: sources.network?.isOffline ?? false),
            actions: ModelsSettingsActions(
                setChoice: { sources.settings.speechPin = SpeechChoiceMap.pin($0) },
                download: { id in
                    // Resume and a first download keep staged bytes. Re-download replaces a copy already on disk.
                    switch sources.coordinator?.readiness[id] {
                    case .ready, .failed:
                        _ = sources.coordinator?.redownload(id)
                    case .queued, .paused:
                        _ = sources.coordinator?.resume(id)
                    case .missing, .downloading, .verifying, .none:
                        _ = sources.coordinator?.install(id)
                    }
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
                    let coordinator = sources.coordinator
                    Task { await coordinator?.remove(id) }
                },
                toggle: { sources.downloadChoice.toggle($0) },
                downloadSelected: { sources.downloadModels() }),
            languageModels: sources.languageModels.map {
                LanguageModelFacts.live($0, resources: sources.coordinator).input
            },
            languageActions: LanguageModelActions.make(sources.languageModels, resources: sources.coordinator)
        )
        // Polls the service's status only while the pane shows and the connection is already live (D16).
        .onAppear { sources.languageModels?.setModelsPaneVisible(true) }
        .onDisappear { sources.languageModels?.setModelsPaneVisible(false) }
    }
}

struct PrivacyHost: View {
    let sources: SettingsWindowController.Sources

    var offline: Binding<Bool>? {
        guard let network = sources.network else { return nil }
        return Binding(get: { network.isOffline }, set: { network.setOffline($0) })
    }

    var body: some View {
        let history = sources.history
        let meetings = sources.meetings?.retention
        PrivacySettingsView(
            state: PrivacyPaneBuilder.state(
                sources.report(), history: history.state, meetings: meetings?.state),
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
                    // models (add-llm-service D16) included.
                    let coordinator = sources.coordinator
                    let llm = sources.languageModels
                    let specs = ModelRegistry.all + ModelRegistry.meetings + (llm?.specs ?? [])
                    for spec in llm?.specs ?? [] { llm?.removing(spec.id) }
                    Task {
                        for spec in specs { await coordinator?.remove(spec.id) }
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
                deleteAllDictations: { Task { await history.deleteAll() } },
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
            offline: offline)
    }
}

private struct AdvancedHost: View {
    let sources: SettingsWindowController.Sources

    var body: some View {
        let history = sources.history
        AdvancedSettingsView(
            state: AdvancedSettingsViewState(showFineness: history.showFineness),
            actions: AdvancedSettingsActions(
                showDiagnostics: { sources.showDiagnostics() },
                copyReport: { sources.copyReport() },
                resetSettings: { sources.resetSettings() },
                setShowFineness: { history.setShowFineness($0) }))
    }
}

struct AboutHost: View {
    let sources: SettingsWindowController.Sources

    var body: some View {
        AboutSettingsView(
            state: AboutPaneBuilder.current(
                languageModels: sources.languageModels.map { llm in
                    llm.specs.filter { llm.installedIDs.contains($0.id) }
                } ?? []),
            actions: actions)
    }

    var actions: AboutSettingsActions {
        AboutSettingsActions(
            openPolicy: { sources.openLegal("privacy") },
            openTerms: { sources.openLegal("terms") },
            openSource: { sources.openBrowser(Self.source) },
            openIssues: { sources.openBrowser(Self.issues) },
            openLicense: { sources.openBrowser(Self.license) },
            openLicensing: { sources.openBrowser(Self.licensing) })
    }

    private static let source = URL(string: "https://github.com/camkeith/halo")!
    private static let issues = URL(string: "https://github.com/camkeith/halo/issues")!
    private static let license = URL(string: "https://github.com/camkeith/halo/blob/develop/LICENSE")!
    private static let licensing = URL(string: "https://github.com/camkeith/halo/blob/develop/LICENSING.md")!
}
