import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?
    /// The onboarding model installs; outlives the onboarding window (design.md D8).
    private var onboardingInstalls: OnboardingInstalls?
    private var speechClient: SpeechServiceClient?
    /// The language models' app side (add-llm-service D9, D12); nil for a test host.
    private var languageModels: LanguageModelCoordinator?
    /// Ask runs over the open library in every launch except a test host's own launch (add-ask D23).
    private var asksEnabled = false
    private var libraryDefaults = UserDefaults.standard
    private var askRunner: AskRunner?
    private var askQuit: AskQuit?
    private var askSession: AskSession?
    private var askSettings: AskSettings?
    private var askLiveWebConfiguration: AskLiveWebConfiguration?
    private var askWebProviderSettings: AskWebProviderSettings?
    private var askMenuActivity: Task<Void, Never>?
    private var hasAskActivity = false
    private var stoppingAskReplies = false
    private var quickAsk: QuickAskController?
    private(set) var quickAskShortcut: QuickAskShortcut?
    /// The live dictation pipeline; nil for a test host and a snapshot run (add-dictation D3).
    private var dictation: DictationWiring?
    /// The floating bar; created with dictation, so a test host and a snapshot run never show it.
    private var floatingBar: FloatingBarController?
    /// The notch island; created with dictation, so a test host never orders its panels front.
    private var island: IslandHost?
    /// The speech service's latest status, for the status item's engine line (add-dictation D11).
    private var speechStatus: SpeechServiceStatus?
    private var healthMonitor: HealthMonitor?
    private var diagnosticsWindowController: DiagnosticsWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var onboardingModel: OnboardingModel?
    private let progress = OnboardingProgress(defaults: .standard)
    let modelEgressSettings: ModelEgressSettings
    private lazy var downloadChoice = DownloadChoice(progress: progress, memoryBytes: HardwareMemory.bytes)
    /// The encrypted library; nil for a test host and a snapshot run, which never open it (add-local-store D10).
    private var localStore: LocalStore?
    /// The main window's state. Created on first use, after `localStore` is set for a normal launch.
    private(set) lazy var libraryModel: LibraryWindowModel = makeLibraryModel()
    /// The dictation history windows and fineness line (add-dictation-history D5).
    private let historySettings = DictationHistorySettings(defaults: .standard)
    /// Settings' history section: holds a shortening change until it is confirmed (D5).
    private lazy var historySettingsModel = HistorySettingsModel(
        settings: historySettings, deleteAll: { [weak self] in await self?.dictations?.deleteAll() ?? false })
    /// Dictation history, replay, retry, retention and launch recovery (add-dictation-history D3, D4, D5, D8, D9).
    /// Created with dictation, so a test host and a snapshot run have none of them.
    private var history: DictationHistory?
    private var player: DictationPlayer?
    private var retry: DictationRetry?
    private var retention: HistoryRetention?
    private var recovery: DictationRecovery?
    private var showedDictationsBeforeRecovery = false
    private var historyChanges: Task<Void, Never>?
    /// Lets the launch's recovered notice show once (D4).
    private var recoveredNotice = OnceGate()
    /// The Dictations section's model; nil for a test host and a snapshot run.
    private var dictations: DictationsModel?
    /// The dictionary and snippets over the open library (add-personalization D3); nil until it opens.
    private var personalizationStore: PersonalizationStore?
    /// Teach Halo's shortcut, menu item and Service (add-personalization D13); created with dictation.
    private var teachHalo: TeachHaloWiring?
    private var teachHaloService: TeachHaloService?

    init(networkDefaults: UserDefaults = .standard) {
        modelEgressSettings = ModelEgressSettings(defaults: networkDefaults)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try HaloFonts.registerBundledFonts()
        } catch {
            HaloLog.ui.error("font registration failed: \(String(describing: error), privacy: .public)")
        }
        #if DEBUG
            // Debug snapshot mode: renders the registered windows to PNG and exits; nothing else starts (fix-main-window-chrome D6).
            if WindowSnapshot.runIfRequested() { return }
            // Debug permission probe: writes the TCC state to JSON and exits (add-permissions-onboarding D1).
            if PermissionProbe.runIfRequested() { return }
            // Debug dictation load gate: drives fixture dictations into its own window and exits (add-dictation-cleanup D13).
            if G0Runner.runIfRequested() { return }
        #endif
        statusItemController = StatusItemController(
            openWindow: { [weak self] in self?.showMainWindow() },
            openOnboarding: { [weak self] in self?.onboardingWindowController?.show() },
            openDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            menuWillShow: { [weak self] in
                self?.updateStatusItem()
                self?.refreshSpeechStatusIfNotReady()
            }
        )

        // Launch diagnostic: a failed ping is logged and contained (design.md D6).
        Task {
            _ = await ServicePingCheck.run([.embedded(.speech), .embedded(.llm)])
        }

        // A test host never touches the real model store or shows onboarding (add-model-store design.md D3, D11).
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            showMainWindow()
            return
        }
        // The OS version and signature are read once per process; the monitor re-runs only the probes (D11).
        let monitor = HealthMonitor(probes: .live, facts: SystemFacts.read())
        healthMonitor = monitor
        HaloLog.app.notice("\(monitor.report.logLine, privacy: .public)")
        let producers = ModelDownloadProducers(settings: modelEgressSettings, defaults: .standard, progress: progress)
        let coordinator = producers.resources
        resourceCoordinator = coordinator
        let llmClient = LLMServiceClient.embedded()
        let llm = LanguageModelCoordinator(
            client: llmClient, installs: coordinator, catalog: LanguageModelCoordinator.bundledCatalog(),
            defaults: .standard)
        let tier = HardwareModelTiers.recommend(memoryBytes: HardwareMemory.bytes ?? 0).tier
        configureLibrary(
            service: llmClient, tier: tier, languageModels: llm,
            quickAskRegistration: DictationShortcuts.live.quickAskRegistration,
            quickAskLookup: DictationShortcuts.live.lookup)
        if asksEnabled {
            installAskWebProviderSettings(
                AskWebProviderSettings(
                    defaults: .standard,
                    credentials: AskWebKeychain(
                        bundleIdentifier: Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo")))
        }
        let installs = producers.installs
        onboardingInstalls = installs
        // Created after the test-host guard, so a test host never makes the service load a model (D3, D11).
        let speech = SpeechServiceClient.embedded()
        speechClient = speech
        // History and replay exist before the controller, so its first session is journaled (D3).
        let player = DictationPlayer()
        self.player = player
        let history = DictationHistory(settings: historySettings, stopPlayback: { [weak player] in player?.stop() })
        self.history = history
        retry = DictationRetry.live(speech)
        // The one microphone input: dictation, onboarding and the Settings meter are its clients (add-capture-hub D1).
        let wiring = DictationWiring(monitor: monitor, speech: speech, hub: CaptureHub(), history: history.sink)
        dictation = wiring
        if let retry {
            makeDictations(wiring: wiring, monitor: monitor, history: history, retry: retry, player: player)
        }
        attachDictation(wiring)
        observeLibraryInputs()
        // The app-wide dictation guard: keyDown until 1 s after settled (add-llm-service D9).
        let signals = wiring.controller.signals()
        Task {
            for await signal in signals {
                switch signal {
                case .keyDown(let session, _): coordinator.keyDown(session: session)
                case .settled(let session, _, _, _, _): coordinator.settled(session: session, at: .now)
                }
            }
        }
        if let askSession {
            askSession.dictation = wiring.controller
            AskComposerDictation.install(
                on: wiring.controller, main: { [weak self] in self?.mainWindowController },
                quickAsk: { [weak self] in self?.quickAsk })
            NSApp.mainMenu = MainMenu.make(registry: libraryModel.state.registry)
        }

        // Onboarding replaces the main window until it is complete, at the saved step (D12).
        switch producers.launch.route {
        case .mainWindow:
            showMainWindow()
        case .onboarding:
            let onboarding = makeOnboarding(monitor: monitor, installs: installs, speech: speech, dictation: wiring)
            onboarding.show()
        }
        updateStatusItem()

        Task {
            await coordinator.refresh()
            llm.start()
            producers.resumeSavedChecklist(downloadChoice.installOrder)
            #if DEBUG
                await producers.runDebugInstalls(arguments: ProcessInfo.processInfo.arguments)
            #endif
            // Loads the installed speech models, including one installed just above (add-speech-service D11).
            do {
                let status = try await speech.prepare()
                speechStatus = status
                await retry?.noteStatus(status)
                updateDictationStatus()
                let engines = SpeechEngineID.allCases.compactMap { id in
                    status.engines[id].map { "\(id.rawValue)=\(Self.stateName($0))" }
                }
                let apple = status.appleLanguages.map(\.rawValue).joined(separator: ",")
                let line = "\(engines.joined(separator: " ")) apple=\(apple) cleanup=\(Self.stateName(status.cleanup))"
                HaloLog.speech.notice("speech status \(line, privacy: .public)")
            } catch {
                HaloLog.speech.notice("speech prepare failed: \(String(describing: error), privacy: .public)")
            }
            observeCleanupModel(coordinator: coordinator, speech: speech)
            #if DEBUG
                // Runs beside the speech path: the load conditions loop until the app quits (D18, D20).
                Task { await LLMDebugTrigger.runIfRequested(client: llmClient, installs: coordinator) }
                await SpeechDebugTrigger.runIfRequested(client: speech, dictation: wiring)
            #endif
        }

        // The store opens off the main actor. A test host returned above and does not create one (add-local-store D10).
        Task {
            await self.openStore()
        }
    }

    deinit {
        askMenuActivity?.cancel()
    }

    /// The owner library. Ask's chats live in it beside dictations and notes (add-ask D23). Injectable roots and
    /// keys let hosted tests exercise the same composition without touching user data.
    static func makeLibraryStore(
        root: URL = StoreLocation.defaultRoot(),
        identifier: String = Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo",
        keys: (String) -> any KeyStore = { LoginKeychainStore(bundleIdentifier: $0) }
    ) -> LocalStore {
        LocalStore(root: root, keys: keys(identifier))
    }

    /// Compose the library before the window's lazy model is first used. The hosted test supplies an isolated
    /// store and a fake service to this same launch path, without starting onboarding or the capture pipeline.
    func configureLibrary(
        service: any AskStreamingService, tier: HardwareTier,
        languageModels: LanguageModelCoordinator? = nil, defaults: UserDefaults = .standard,
        quickAskRegistration: QuickAskRegistration? = nil, quickAskLookup: ShortcutLookup = .fixed(),
        askVisibility: (() -> AskNotices.Visibility)? = nil,
        makeWebSearch: ((ModelEgressPolicy) -> AskWebSearch?)? = nil,
        makeStore: () -> LocalStore = { AppDelegate.makeLibraryStore() }
    ) {
        asksEnabled = true
        libraryDefaults = defaults
        self.languageModels = languageModels
        let store = makeStore()
        localStore = store
        let settings = AskSettings(defaults: defaults)
        askSettings = settings
        let notices = AskNotices(
            visibility: askVisibility ?? { [weak self] in self?.askVisibility ?? .init() },
            openChat: { [weak self] id, quick in self?.openAskAnswer(id, inQuickAsk: quick) ?? false })
        let policy = modelEgressSettings.policy
        let configuredSearch = makeWebSearch?(policy)
        let webSearch = configuredSearch.flatMap { $0.egress === policy ? $0 : nil }
        let runner = AskRunner(
            store: store, service: service, tier: tier, webSearch: webSearch,
            replyCompleted: { [weak notices] chatID, title in notices?.completed(chatID: chatID, title: title) })
        askRunner = runner
        let liveWebConfiguration = AskLiveWebConfiguration(
            runner: runner, egress: policy, openSettings: { [weak self] in self?.showSettings(tab: "Ask") },
            openCitation: { NSWorkspace.shared.open($0) })
        askLiveWebConfiguration = liveWebConfiguration
        // Keep the menu current even when neither Ask host is showing.
        askMenuActivity = Task { [weak self] in
            for await activity in await runner.activityUpdates() {
                guard !Task.isCancelled, let self else { return }
                hasAskActivity = !activity.isEmpty
                statusItemController?.menu.setAskActivity(activity)
                island?.setAskActivity(activity)
            }
        }
        askQuit = AskQuit(runner: runner)
        libraryModel.askRunner = runner
        libraryModel.askNotices = notices
        askSession = AskSession(
            store: store, runner: runner, liveWebConfiguration: liveWebConfiguration,
            languageModels: languageModels,
            openModels: { [weak self] id in self?.showSettings(tab: "Models", selectingModel: id) },
            checkSpeechStatus: { [weak self] in try? await self?.speechClient?.prepare() },
            openSpeechModels: { [weak self] in self?.showSettings(tab: "Models") })
        askSession?.notices = notices
        if let quickAskRegistration {
            let state = QuickAskChordState(defaults: defaults)
            let shortcut = QuickAskShortcut(state: state, registration: quickAskRegistration) { [weak self] in
                self?.quickAsk?.summon()
            }
            quickAskShortcut = shortcut
            askSession?.quickAskLookup = quickAskLookup
        }
    }

    /// Opens the store and reports to the library: its rows, or the unavailable state (add-library-views D20).
    func openStore() async {
        guard let store = localStore else { return }
        do {
            try await store.open()
        } catch {
            // LocalStore.open logs the case name. History drops its events and says so (R3); Dictations shows the
            // locked state, and the library its unavailable state with Try Again (add-library-views D20).
            libraryModel.storeOpenFailed()
            await dictations?.attach(nil)
            return
        }
        #if DEBUG
            do {
                try await seedStoreIfRequested(store)
            } catch {
                HaloLog.store.notice("store seed failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        #endif
        // The library first, so Home draws without waiting for the Dictations model's full reload.
        await libraryModel.storeOpened()
        await storeDidOpen(store)
    }

    /// The library opened, at launch or through the library's Try Again: dictation history and the Dictations
    /// section use it (add-dictation-history D3, D10).
    private func storeDidOpen(_ store: LocalStore) async {
        startHistory(store)
        startPersonalization(store)
        historySettingsModel.store = store
        await dictations?.attach(store)
        await startAsk(store)
    }

    func installAskWebProviderSettings(
        _ settings: AskWebProviderSettings,
        transport: @escaping AskWebSearch.Transport = { request in
            .body(try await AskWebHTTPTransport.body(for: request.http, start: request.start))
        }
    ) {
        guard let configuration = askLiveWebConfiguration, askWebProviderSettings == nil else { return }
        askWebProviderSettings = settings
        configuration.bindProviderSettings(settings, transport: transport)
    }

    private var askVisibility: AskNotices.Visibility {
        let state = libraryModel.state
        let mainChat: String? =
            if state.section == .ask, state.overlay == nil, case .item(.chat, let id)? = state.path.last {
                id
            } else { nil }
        let quickChat: String? =
            if let quickAsk, quickAsk.isPresented, quickAsk.panel.isVisible,
                quickAsk.panel.occlusionState.contains(.visible)
            { quickAsk.chatID } else { nil }
        let mainKey = mainWindowController?.window.isKeyWindow == true
        return .init(
            mainIsActiveAndKey: NSApp.isActive && mainKey, mainChat: mainChat, quickChat: quickChat,
            usesIsland: floatingBar?.showsOnIsland == true)
    }

    private func openAskAnswer(_ id: String, inQuickAsk: Bool) -> Bool {
        if inQuickAsk { return quickAsk?.openChat(id) == true }
        libraryModel.state.select(.section(.ask))
        libraryModel.state.lens.query = ""
        libraryModel.state.overlay = nil
        libraryModel.state.open(.item(.chat, id))
        showMainWindow()
        return true
    }

    /// Settings › Ask › Keep chats, applied when the library opens and hourly after (add-ask D14).
    private var askRetention: Task<Void, Never>?

    private func applyAskRetention(_ store: LocalStore) async {
        guard let days = askSettings?.keepChats.days else { return }
        do {
            try await store.applyAskRetention(keepDays: days, at: .now)
        } catch {
            HaloLog.llm.notice("\(AskLogLine.failed(.libraryUnavailable), privacy: .public)")
        }
    }

    /// Starts Ask over the open library: recovers replies a quit cut off, applies Keep chats, and builds Quick Ask
    /// with the status item's Ask Halo… row and the shortcut the owner acknowledged (add-ask D7, D12, D14).
    private func startAsk(_ store: LocalStore) async {
        guard asksEnabled, quickAsk == nil, let askRunner, let readAloud = askSession?.readAloud else { return }
        do {
            try await askRunner.start()
        } catch {
            HaloLog.llm.notice("\(AskLogLine.failed(.libraryUnavailable), privacy: .public)")
            return
        }
        await applyAskRetention(store)
        askRetention?.cancel()
        askRetention = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3_600))
                guard !Task.isCancelled, let self else { return }
                await applyAskRetention(store)
            }
        }
        guard quickAsk == nil else { return }
        let session = AskSession(
            store: store, runner: askRunner, liveWebConfiguration: askLiveWebConfiguration,
            languageModels: languageModels,
            openModels: { [weak self] id in self?.showSettings(tab: "Models", selectingModel: id) },
            checkSpeechStatus: { [weak self] in try? await self?.speechClient?.prepare() },
            openSpeechModels: { [weak self] in self?.showSettings(tab: "Models") }, readAloud: readAloud)
        session.dictation = dictation?.controller
        session.notices = askSession?.notices
        let settings = askSettings
        quickAsk = QuickAskController(
            session: session,
            display: {
                let point = NSEvent.mouseLocation
                let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
                return screen.map { QuickAskController.Display(screen: $0) }
            },
            dictationKey: { [weak self] in self?.libraryModel.state.dictationKeyName ?? "Fn" },
            idleTimeout: { settings?.idleTimeout ?? AskSettings.defaultIdleTimeout },
            openInHalo: { [weak self] chatID, draft in
                guard let self, self.askSession?.adoptDraft(draft) == true else { return false }
                libraryModel.state.select(.section(.ask))
                libraryModel.state.lens.query = ""
                if let chatID { libraryModel.state.open(.item(.chat, chatID)) }
                showMainWindow()
                return true
            })
        quickAsk?.dictations = dictations
        quickAsk?.openDictation = { [weak self] id in
            self?.libraryModel.showDictations(selecting: id)
            self?.showMainWindow()
        }
        quickAskShortcut?.apply()
        askSession?.quickAskShortcut = quickAskShortcut
        applyLibraryInputs()
        statusItemController?.menu.installQuickAsk(
            shortcut: quickAskShortcut, lookup: askSession?.quickAskLookup ?? .fixed(),
            actions: .init(
                summon: { [weak self] in self?.quickAsk?.summon() },
                continueChat: { [weak self] in self?.quickAsk?.continueChat },
                openChat: { [weak self] id in _ = self?.quickAsk?.openChat(id) },
                openAsk: { [weak self] in self?.performLibrary(.section(.ask)) }))
    }

    /// The Dictations section's model and how the window and the status item reach it (add-dictation-history D10).
    private func makeDictations(
        wiring: DictationWiring, monitor: HealthMonitor, history: DictationHistory, retry: DictationRetry,
        player: DictationPlayer
    ) {
        let controller = wiring.controller
        let settings = wiring.settings
        let model = DictationsModel(
            retry: retry, player: player, history: history,
            pasteboard: PasteboardWriter(sourceBundleID: Bundle.main.bundleIdentifier ?? ""),
            settings: historySettings,
            environment: DictationsModel.Environment(
                chord: { [weak monitor] voiceOverRunning in
                    DictationsModel.chordName(
                        key: settings.key, globeFree: (monitor?.report.globe ?? .doNothing) == .doNothing,
                        controlOption: settings.controlOption, voiceOverRunning: voiceOverRunning)
                },
                lastTranscriptID: { controller.lastTranscript?.sessionID },
                replaceLastTranscript: { controller.replaceLastTranscript(id: $0, text: $1) },
                openPrivacySettings: { [weak self] in self?.showSettings(tab: "Privacy") },
                openDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
                isCapturing: {
                    switch controller.state {
                    case .listening, .paused, .finalizing: true
                    case .idle, .inserted, .failed: false
                    }
                },
                glossary: { wiring.vocabulary.glossary },
                snippets: { wiring.vocabulary.snippets },
                commonWords: { wiring.commonWords.answers(for: $0, language: $1) },
                learnFromCorrections: { wiring.personalization.learn },
                personalization: { [weak self] in self?.personalizationStore }),
            cleanup: wiring.retryCleanup)
        model.start()
        dictations = model
        quickAsk?.dictations = model
        statusItemController?.menu.openRecovered = { [weak self] id in self?.openDictations(selecting: id) }
    }

    /// The one recovered notice of this launch (D4): the island's when it is the surface, otherwise the bar's.
    private func showRecovered(count: Int, newestID: String) {
        guard let floatingBar else { return }
        if floatingBar.showsOnIsland {
            island?.showRecovered(count: count, newestID: newestID)
        } else {
            floatingBar.showRecovered(count: count, newestID: newestID)
        }
    }

    /// The dictionary and snippets of the open library, published to dictation, with the boosting model kept in step
    /// with them (add-personalization D3, D6).
    private func startPersonalization(_ store: LocalStore) {
        guard let dictation, let speechClient else { return }
        let vocabulary = dictation.vocabulary
        let personal = PersonalizationStore(
            backend: store,
            hooks: PersonalizationStore.Hooks(
                publish: { vocabulary.publish($0) },
                prepareBoosting: { await speechClient.prepareBoosting(enabled: $0) },
                learned: { [weak self] term, alias, id in self?.showLearned(term: term, alias: alias, changeSetID: id) }
            ))
        personalizationStore = personal
        vocabulary.store = personal
        teachHalo?.store = personal
        settingsWindowController?.reloadLibrary()
        Task {
            await personal.rebuild()
            observeBoostingModel()
        }
    }

    /// Tells the store when the boosting model's readiness changes, so a download starts boosting at once (D6).
    private func observeBoostingModel() {
        guard let coordinator = resourceCoordinator, let personal = personalizationStore else { return }
        let id = ModelRegistry.parakeetCtc110m.id
        let ready = withObservationTracking {
            if case .ready = coordinator.readiness[id] { true } else { false }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeBoostingModel() }
        }
        Task { await personal.boostingModel(ready: ready) }
    }

    /// A learning or Teach Halo notice: the island's when it is the surface, otherwise the bar's (D17).
    private func showPersonal(_ notice: PersonalNotice) {
        guard let floatingBar else { return }
        if floatingBar.showsOnIsland {
            island?.showPersonal(notice)
        } else {
            floatingBar.showPersonal(notice)
        }
    }

    /// What Halo learned, with Undo of that change set (D12, D13).
    private func showLearned(term: String, alias: String?, changeSetID: String?) {
        let personal = personalizationStore
        var undo: (@MainActor () -> Void)?
        if let changeSetID {
            undo = { Task { await personal?.undo(changeSetID) } }
        }
        showPersonal(PersonalNotice(.learned(term: term, alias: alias), action: undo))
    }

    /// Opens the main window on Dictations, selecting `id` when given.
    private func openDictations(selecting id: String?) {
        showMainWindow()
        libraryModel.showDictations(selecting: id)
    }

    /// Hands the open library to dictation history, then starts the retention sweeps and launch recovery
    /// (add-dictation-history D4, D5). The library list follows the history's changes. Runs once: a second open
    /// report (Try Again racing the launch open) starts nothing again.
    private func startHistory(_ store: LocalStore) {
        guard historyChanges == nil, let history, let retry else { return }
        historyChanges = Task { [weak self] in
            await history.attach(store)
            for await change in await history.changes() {
                switch change {
                case .changed, .removed, .reloaded: await self?.libraryModel.reload()
                case .transcribing: break
                case .recoveredNotice(let count, let newestID):
                    guard let self, self.recoveredNotice.take() else { continue }
                    self.showRecovered(count: count, newestID: newestID)
                }
            }
        }
        let retention = HistoryRetention(settings: historySettings) { windows in
            do {
                if let windows {
                    try await store.applyDictationRetention(
                        keepSeconds: windows.keepSeconds, audioSeconds: windows.audioSeconds,
                        untilTranscribed: windows.untilTranscribed, at: Date())
                } else {
                    try await store.runRetention(at: Date())
                }
                await history.post(.reloaded)
            } catch {
                HaloLog.store.notice("retention failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
        self.retention = retention
        retention.start()
        let vocabulary = dictation?.vocabulary
        let commonWords = dictation?.commonWords
        let recovery = DictationRecovery(
            store: store, retry: retry, history: history, settings: historySettings, cleanup: dictation?.retryCleanup,
            vocabulary: {
                RetryVocabulary(
                    glossary: vocabulary?.glossary ?? .empty, snippets: vocabulary?.snippets ?? .empty,
                    commonWords: { commonWords?.answers(for: $0, language: $1) ?? CommonWords() })
            })
        attachDictationRecovery(recovery)
        Task { await recovery.run() }
    }

    func attachDictationRecovery(_ recovery: DictationRecovery) {
        self.recovery = recovery
        if showedDictationsBeforeRecovery { recovery.markSeen() }
    }

    private func makeLibraryModel() -> LibraryWindowModel {
        let registry: LibrarySectionRegistry =
            asksEnabled && localStore != nil ? .shipping : LibraryOwnerViews.liveRegistry
        let model = LibraryWindowModel(store: localStore, registry: registry, defaults: libraryDefaults)
        model.host = LibraryWindowModel.Host(
            openSettings: { [weak self] tab in
                if let tab { self?.showSettings(tab: tab) } else { self?.showSettings(nil) }
            },
            showDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            copyLastTranscript: { [weak self] in self?.dictation?.controller.copyLast() },
            newAskChat: { [weak self] in self?.newAskChat(nil) },
            quickAsk: { [weak self] in self?.quickAsk?.summon() },
            stopAllAskReplies: { [weak self] in self?.stopAllAskReplies(nil) },
            askHalo: { [weak self] text in
                guard let self, canAskAboutThis else { return }
                showMainWindow()
                mainWindowController?.askHalo(text)
            },
            dictationsShown: { [weak self] in
                guard let self else { return }
                if let recovery { recovery.markSeen() } else { showedDictationsBeforeRecovery = true }
            },
            storeReopened: { [weak self] in
                guard let self, let store = self.localStore else { return }
                Task { await self.storeDidOpen(store) }
            })
        return model
    }

    /// Keeps the library's footer and dictation lines current: the installed speech model, the dictation key,
    /// whether a last transcript exists (D2, D10, D20), and what the Dictations list shows, so Home draws the same rows
    /// and the toolbar counts the rows shown.
    private func observeLibraryInputs() {
        withObservationTracking {
            _ = libraryInputs()
            _ = dictations?.libraryInputs
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLibraryInputs() }
        }
        applyLibraryInputs()
    }

    /// Applies the inputs again; the shortcut recorder calls it, because recorded chords are not observable.
    private func applyLibraryInputs() {
        let inputs = libraryInputs()
        libraryModel.setInputs(
            modelName: inputs.modelName, dictationKeyName: inputs.keyName, hasLastTranscript: inputs.hasLast,
            copyLastTranscriptHint: inputs.copyHint)
        let quickAskHint = quickAskChordText()
        if libraryModel.state.quickAskHint != quickAskHint { libraryModel.state.quickAskHint = quickAskHint }
        if let rows = dictations?.libraryInputs {
            libraryModel.setDictationRows(
                fineness: rows.fineness, showFineness: rows.showFineness, rowDates: rows.rowDates)
        }
    }

    private func libraryInputs() -> (modelName: String?, keyName: String, hasLast: Bool, copyHint: String?) {
        let modelName = LibraryWindowModel.speechModelName(readiness: resourceCoordinator?.readiness ?? [:])
        guard let dictation else { return (modelName, Self.chordName(.fn), false, nil) }
        let hint = DictationShortcuts.live.lookup.menuKey(.copyLastTranscript).map(Self.chordDisplay)
        return (
            modelName, Self.chordName(dictation.settings.key), dictation.controller.lastTranscript != nil, hint
        )
    }

    /// The Quick Ask chord as text while macOS accepted it, for the dial and the palette.
    private func quickAskChordText() -> String? {
        guard quickAskShortcut?.isRegistered == true, let key = askSession?.quickAskLookup.menuKey(.quickAsk)
        else { return nil }
        return Self.chordDisplay(key)
    }

    /// A recorded shortcut as menus draw it ("⌃⌘C").
    static func chordDisplay(_ key: MenuKeyEquivalent) -> String {
        var modifiers: KeyChord.Modifiers = []
        if key.modifierMask.contains(.control) { modifiers.insert(.control) }
        if key.modifierMask.contains(.option) { modifiers.insert(.option) }
        if key.modifierMask.contains(.shift) { modifiers.insert(.shift) }
        if key.modifierMask.contains(.command) { modifiers.insert(.command) }
        return KeyChord(key.keyEquivalent, modifiers).display
    }

    #if DEBUG
        private func seedStoreIfRequested(_ store: LocalStore) async throws {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSeedStore"), arguments.indices.contains(index + 1),
                arguments[index + 1] == "YES"
            else { return }
            let id = try await store.insertDictation(
                rawText: "halo-seed-marker", cleanedText: nil, bundleID: nil, createdAt: Date())
            _ = try await store.writeRecording(
                subject: .dictation, subjectID: id, samples: Array(repeating: 0, count: 16_000), createdAt: Date())
            HaloLog.store.notice("store seeded")
        }
    #endif

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let askQuit { return askQuit.request(reply: sender.reply(toApplicationShouldTerminate:)) }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let onboardingWindowController {
            onboardingWindowController.show()
        } else {
            showMainWindow()
        }
        return true
    }

    /// The onboarding window and its model; Open Halo on Complete closes it and opens the main window (D12).
    private func makeOnboarding(
        monitor: HealthMonitor, installs: OnboardingInstalls, speech: SpeechServiceClient, dictation: DictationWiring
    ) -> OnboardingWindowController {
        let guide = SettingsGuidePanel(anchorWindow: nil)
        let hub = dictation.hub
        let model = OnboardingModel(
            progress: progress, monitor: monitor,
            effects: .live(openLegal: { [weak self] id in self?.showLegal(id) }), guide: .live(guide),
            makeCapture: { hub.client() }, installs: installs,
            prepare: { try await speech.prepare() }, transcriber: .live(speech), dictation: .live(dictation),
            practiceNote: PracticeNote(), choice: downloadChoice)
        let controller = OnboardingWindowController(model: model)
        guide.anchorWindow = controller.window
        model.onComplete = { [weak self] in self?.finishOnboarding() }
        onboardingModel = model
        onboardingWindowController = controller
        return controller
    }

    private func finishOnboarding() {
        // Open at login is on by default: registered once, the first time onboarding completes (add-dictation D11).
        if let dictation { LoginItem.live.offerOnce(dictation.settings) }
        onboardingWindowController?.close()
        onboardingWindowController = nil
        onboardingModel = nil
        updateStatusItem()
        showMainWindow()
    }

    private static func chordName(_ key: DictationKey) -> String {
        switch key {
        case .fn: "Fn"
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        }
    }

    private static func stateName(_ state: SpeechEngineState) -> String {
        switch state {
        case .notInstalled: "notInstalled"
        case .loading: "loading"
        case .ready: "ready"
        case .failed: "failed"
        }
    }

    /// Help › Halo Diagnostics and the status item's Diagnostics… (D11). A test host has no health monitor.
    @objc func showDiagnostics(_ sender: Any?) {
        diagnosticsController()?.show()
    }

    /// Halo › Settings… and the status item's Settings… (add-dictation D11): one window, brought to the front again.
    /// A test host has no health monitor and no dictation.
    @objc func showSettings(_ sender: Any?) {
        guard let healthMonitor, let dictation, let speechClient else { return }
        let controller =
            settingsWindowController ?? makeSettings(monitor: healthMonitor, dictation: dictation, speech: speechClient)
        settingsWindowController = controller
        controller.show()
    }

    private func makeSettings(
        monitor: HealthMonitor, dictation: DictationWiring, speech: SpeechServiceClient
    ) -> SettingsWindowController {
        let controller = dictation.controller
        let hub = dictation.hub
        let coordinator = resourceCoordinator
        let ultra = ModelRegistry.parakeetUltra.id
        let alwaysOn = AlwaysOnSettings(defaults: .standard)
        let history = historySettingsModel
        return makeSettingsWindow(
            SettingsWindowController.Sources(
                settings: dictation.settings,
                cleanup: dictation.cleanupSettings,
                personalization: dictation.personalization,
                personalStore: { [weak self] in self?.personalizationStore },
                commonWords: dictation.commonWords,
                alwaysOn: alwaysOn,
                history: historySettingsModel,
                network: modelEgressSettings,
                report: { monitor.report },
                refreshHealth: { monitor.refresh() },
                listener: { controller.listener },
                backgroundDelivery: { controller.backgroundDelivery },
                dictationRunning: {
                    switch controller.state {
                    case .listening, .paused, .finalizing: true
                    case .idle, .inserted, .failed: false
                    }
                },
                inactiveSeconds: { dictation.inactiveSeconds },
                environment: { InputEnvironment.current() },
                fetchSpeech: { try? await speech.prepare() },
                ultraDownloading: {
                    switch coordinator?.readiness[ultra] {
                    case .downloading, .verifying: true
                    default: false
                    }
                },
                makeCapture: { hub.client() },
                loginItem: .live,
                recorder: { [weak self] shortcut in
                    guard let action = ShortcutAction(rawValue: shortcut.rawValue) else { return AnyView(EmptyView()) }
                    return AnyView(
                        InAppShortcuts.recorder(action) {
                            self?.updateDictationStatus()
                            self?.applyLibraryInputs()
                        })
                },
                openPane: { $0.open() },
                requestMicrophone: { _ = await PermissionRequests.microphone() },
                showDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
                downloadModels: { [weak self] in
                    guard let self else { return }
                    // The open onboarding model also clears a removed model that is checked and arms its engine poll.
                    // After Open Halo only the installs object remains.
                    if let onboardingModel {
                        onboardingModel.downloadModels()
                        return
                    }
                    let ids = downloadChoice.installOrder
                    guard !ids.isEmpty else { return }
                    onboardingInstalls?.download(ids)
                },
                downloadModel: { [weak self] id in
                    guard let self else { return }
                    // A copy that failed its check is replaced through staging; otherwise the download starts or
                    // resumes the way Download Models does.
                    if case .failed = coordinator?.readiness[id] {
                        _ = coordinator?.redownload(id)
                        return
                    }
                    onboardingInstalls?.download([id], resumesChecklist: false)
                },
                downloadChoice: downloadChoice,
                coordinator: coordinator,
                languageModels: languageModels,
                resetOnboarding: { [weak self] in self?.rerunSetup() },
                resetSettings: { [weak self] in
                    self?.askSettings?.reset()
                    Task {
                        await Self.resetSettings(
                            dictation: dictation.settings, cleanup: dictation.cleanupSettings,
                            personalization: dictation.personalization, alwaysOn: alwaysOn, history: history)
                        // A reset that would delete dictations waits for its question, which Privacy shows.
                        if history.state.confirmation != nil { self?.showSettings(tab: "Privacy") }
                    }
                },
                copyReport: { [weak self] in self?.diagnosticsController()?.copyReportToPasteboard() },
                openLegal: { [weak self] id in self?.showLegal(id) },
                openBrowser: { NSWorkspace.shared.open($0) },
                apps: .live,
                lowPower: LowPowerState()))
    }

    /// Settings with the Ask pane when Ask runs over the open library (add-ask D15).
    func makeSettingsWindow(_ base: SettingsWindowController.Sources) -> SettingsWindowController {
        guard asksEnabled, let store = localStore, let askSession, let askSettings else {
            return SettingsWindowController(sources: base)
        }
        var sources = base
        var askSources = AskSettingsHost.Sources(
            settings: askSettings, store: store,
            modelChoices: { [weak languageModels] in
                languageModels.map(AskSettingsHost.modelChoices(for:)) ?? []
            },
            model: Binding(
                get: { [weak languageModels] in languageModels?.askModelOverride?.id },
                set: { [weak askSession] in askSession?.chooseModel($0) }),
            getModel: { [weak askSession] in askSession?.getModel() },
            shortcut: { [weak askSession] in askSession?.quickAskShortcut },
            lookup: { [weak askSession] in askSession?.quickAskLookup ?? .fixed() })
        askSources.webSearch = askWebProviderSettings
        sources.ask = askSources
        return SettingsWindowController(sources: sources)
    }

    /// Settings › Reset Settings: the dictation, cleanup (add-dictation-cleanup D10), learning, Always-on and
    /// dictation history defaults. History goes through its Settings model, so a reset that would delete dictations
    /// states how many and asks first (add-dictation-history D5). The dictionary and snippets are library data, not
    /// settings, and stay (add-personalization D16).
    static func resetSettings(
        dictation: DictationSettings, cleanup: CleanupSettings, personalization: PersonalizationSettings,
        alwaysOn: AlwaysOnSettings, history: HistorySettingsModel
    ) async {
        dictation.resetDictation()
        cleanup.resetCleanup()
        personalization.reset()
        alwaysOn.reset()
        await history.reset()
    }

    private func diagnosticsController() -> DiagnosticsWindowController? {
        guard let healthMonitor else { return nil }
        let controller =
            diagnosticsWindowController
            ?? DiagnosticsWindowController(
                monitor: healthMonitor, coordinator: resourceCoordinator, speech: speechClient, dictation: dictation)
        diagnosticsWindowController = controller
        return controller
    }

    private func rerunSetup() {
        if let onboardingModel {
            onboardingModel.restartAtWelcome()
            onboardingWindowController?.show()
            return
        }
        progress.completed = false
        progress.skipped = []
        progress.step = .welcome
        guard let healthMonitor, let onboardingInstalls, let speechClient, let dictation else { return }
        makeOnboarding(
            monitor: healthMonitor, installs: onboardingInstalls, speech: speechClient, dictation: dictation
        ).show()
    }

    func showLegal(_ id: String) {
        guard let document = LegalWindowController.Document(rawValue: id) else { return }
        LegalWindowController.shared.show(document)
    }

    @objc func showAbout(_ sender: Any?) {
        showSettings(tab: "About")
    }

    @objc func showPrivacyPolicy(_ sender: Any?) {
        showLegal("privacy")
    }

    @objc func showTerms(_ sender: Any?) {
        showLegal("terms")
    }

    @objc func showAcknowledgements(_ sender: Any?) {
        showSettings(tab: "About")
    }

    private func showSettings(tab: String, selectingModel: ModelSpec.ID? = nil) {
        guard let healthMonitor, let dictation, let speechClient else { return }
        let controller =
            settingsWindowController ?? makeSettings(monitor: healthMonitor, dictation: dictation, speech: speechClient)
        settingsWindowController = controller
        controller.show(tab: tab, selectingModel: selectingModel)
    }

    /// Checks health as the status item menu opens, so a grant revoked in System Settings shows at once (D11).
    private func updateStatusItem() {
        guard let healthMonitor else { return }
        healthMonitor.refresh()
        let attention = needsAttention(
            report: healthMonitor.report, readiness: resourceCoordinator?.readiness ?? [:],
            skipped: progress.skipped, downloadConsent: progress.downloadConsent,
            selectedModelIDs: downloadChoice.installOrder)
        statusItemController?.update(attention: attention, onboardingComplete: progress.completed)
        updateDictationStatus()
    }

    /// The status item's dictation menu commands, and its button and items following the controller (add-dictation
    /// D11).
    private func attachDictation(_ wiring: DictationWiring) {
        let controller = wiring.controller
        let settings = wiring.settings
        let teach = makeTeachHalo(wiring)
        statusItemController?.menu.chord = Self.chordName(settings.key)
        statusItemController?.attach(
            StatusItemController.Actions(
                start: { controller.startFromMenu() }, stop: { controller.stop() },
                togglePause: { controller.togglePause() }, pasteLast: { controller.pasteLast() },
                copyLast: { controller.copyLast() },
                pasteLastAsSpoken: { controller.pasteLast(asSpoken: true) },
                copyLastAsSpoken: { controller.copyLast(asSpoken: true) },
                recordMeeting: {},
                chooseListening: { settings.keyBehavior = settings.keyBehavior == .hold ? .tap : .hold },
                hideHalo: { controller.setHideState(.hiddenUntilNextLaunch) },
                insertNow: { controller.stop() },
                cancelDictation: { controller.cancelFromMenu() },
                teachHalo: { Self.teach(teach, unless: controller) },
                canTeach: { TeachHaloWiring.canTeach(FrontmostApp.current()) }),
            shortcuts: DictationShortcuts.live.lookup)
        let keeps: @MainActor () -> Bool = { [weak self] in self?.history?.isKeeping ?? false }
        let open: @MainActor (String?) -> Void = { [weak self] id in self?.openDictations(selecting: id) }
        let bar = FloatingBarController(dictation: controller, keepsDictations: keeps, openDictations: open)
        floatingBar = bar
        let island = IslandHost(
            dictation: controller, settings: settings, bar: bar, keepsDictations: keeps, openDictations: open)
        self.island = island
        bar.start(askNotices: askSession?.notices)
        island.openChats = { [weak self] in self?.performLibrary(.section(.ask)) }
        island.start(
            askNotices: askSession?.notices,
            quickAsk: askSession == nil
                ? nil
                : .init(
                    summon: { [weak self] in self?.quickAsk?.summon() },
                    chord: { [weak self] in self?.quickAskChordText() }))
        observeDictation()
    }

    /// Teach Halo over the live AX client, the shortcut's action and the Add to Halo Dictionary Service (D13).
    private func makeTeachHalo(_ wiring: DictationWiring) -> TeachHaloWiring {
        let controller = wiring.controller
        let settings = wiring.settings
        let teach = TeachHaloWiring(
            environment: TeachHaloWiring.live(
                accessibility: wiring.accessibility, spelling: wiring.commonWords, language: { settings.language },
                lastText: { controller.lastTranscript?.text }),
            show: { [weak self] in self?.showPersonal($0) })
        teachHalo = teach
        wiring.teachHalo = { Self.teach(teach, unless: controller) }
        let service = TeachHaloService(teach: teach)
        teachHaloService = service
        NSApp.servicesProvider = service
        NSUpdateDynamicServices()
        return teach
    }

    /// Teach Halo runs outside a dictation only (D13): a press while one is capturing or finishing does nothing.
    private static func teach(_ teach: TeachHaloWiring, unless controller: DictationController) {
        switch controller.state {
        case .listening, .paused, .finalizing: return
        case .idle, .inserted, .failed: Task { await teach.run() }
        }
    }

    private func observeDictation() {
        withObservationTracking {
            updateDictationStatus()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeDictation() }
        }
    }

    private func updateDictationStatus() {
        guard let dictation else { return }
        statusItemController?.menu.chord = Self.chordName(dictation.settings.key)
        let controller = dictation.controller
        statusItemController?.update(
            dictation: StatusItemController.Dictation(
                state: controller.state, lastOutcome: controller.lastOutcome,
                lastOutcomeDate: controller.lastOutcomeDate, transcript: controller.lastTranscript,
                speech: speechStatus, language: dictation.settings.language,
                recoveredID: recovery?.hasUnseenRecovered == true ? recovery?.newestRecoveredID : nil,
                keepsDictations: history?.isKeeping ?? false))
    }

    /// Asks the speech service to load S1-mini once the store reports it ready after a download or a repair, so
    /// cleanup starts without a relaunch (add-dictation-cleanup task 8.1). A launch's own `prepare` covers a copy that
    /// was already installed, so only a change to ready after it counts.
    private func observeCleanupModel(
        coordinator: ResourceCoordinator, speech: SpeechServiceClient, wasReady: Bool? = nil
    ) {
        let id = ModelRegistry.s1MiniQ4KM.id
        let ready = Self.isReady(coordinator.readiness[id])
        withObservationTracking {
            _ = coordinator.readiness[id]
        } onChange: { [weak self, weak coordinator] in
            Task { @MainActor in
                guard let self, let coordinator else { return }
                self.observeCleanupModel(coordinator: coordinator, speech: speech, wasReady: ready)
            }
        }
        guard Self.cleanupModelBecameReady(wasReady: wasReady, isReady: ready) else { return }
        Task {
            guard let status = try? await speech.prepare() else { return }
            speechStatus = status
            updateDictationStatus()
        }
    }

    static func isReady(_ readiness: ModelReadiness?) -> Bool {
        if case .ready = readiness { true } else { false }
    }

    /// Only a change to ready after the first observation asks the service to prepare; a model already ready at
    /// launch (`wasReady` nil) and a ready that stays ready do not.
    static func cleanupModelBecameReady(wasReady: Bool?, isReady: Bool) -> Bool {
        isReady && wasReady == false
    }

    /// When the launch status has no engine for the dictation language (a model still loading), asks the service
    /// again as the menu opens, so the engine line catches up. Nothing is asked before the launch `prepare` answered.
    private func refreshSpeechStatusIfNotReady() {
        guard let speechClient, let dictation, let speechStatus,
            speechStatus.engine(for: dictation.settings.language) == nil
        else { return }
        Task {
            guard let status = try? await speechClient.prepare() else { return }
            self.speechStatus = status
            await retry?.noteStatus(status)
            updateDictationStatus()
        }
    }

    func makeMainWindowController() -> MainWindowController {
        MainWindowController(model: libraryModel, dictations: dictations, ask: askSession)
    }

    /// The main window is created when first shown, so a launch into onboarding does not build it (D12).
    private func showMainWindow() {
        let controller = mainWindowController ?? makeMainWindowController()
        mainWindowController = controller
        controller.show()
        NSApp.activate()
        Task { await libraryModel.reload() }
    }

    // MARK: Library menu commands (add-library-views D14)

    /// Opens the main window when needed and forwards the command to it.
    private func performLibrary(_ command: LibraryMenuCommand) {
        showMainWindow()
        mainWindowController?.perform(command)
    }

    @objc func showLibrarySection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let section = LibrarySection(rawValue: raw) else { return }
        performLibrary(.section(section))
    }

    @objc func askAboutThis(_ sender: Any?) {
        guard canAskAboutThis else { return }
        showMainWindow()
        mainWindowController?.askAboutThis(sender)
    }

    @objc func newAskChat(_ sender: Any?) {
        guard canNewAskChat else { return }
        if let quickAsk, NSApp.keyWindow === quickAsk.panel {
            quickAsk.newChat()
            return
        }
        showMainWindow()
        mainWindowController?.newAskChat(sender)
    }

    private var canNewAskChat: Bool {
        if let quickAsk, NSApp.keyWindow === quickAsk.panel { return quickAsk.canNewChat }
        return canAskAboutThis && mainWindowController?.canNewAskChat != false
    }

    @objc func stopAllAskReplies(_ sender: Any?) {
        guard canStopAllAskReplies, let askRunner else { return }
        stoppingAskReplies = true
        Task {
            await askRunner.stopAll()
            stoppingAskReplies = false
        }
    }

    private var canStopAllAskReplies: Bool {
        canAskAboutThis && hasAskActivity && !stoppingAskReplies
    }

    private var canAskAboutThis: Bool {
        askSession != nil && libraryModel.state.registry.shipped.contains(.ask)
    }

    @objc func showLibraryMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = LibraryViewMode(rawValue: raw) else { return }
        performLibrary(.mode(mode))
    }

    @objc func libraryBack(_ sender: Any?) {
        performLibrary(.back)
    }

    @objc func showCommandPalette(_ sender: Any?) {
        performLibrary(.palette)
    }

    @objc func searchLibrary(_ sender: Any?) {
        performLibrary(.search)
    }

    @objc func openQuickly(_ sender: Any?) {
        performLibrary(.openQuickly)
    }

    @objc func newLibraryFolder(_ sender: Any?) {
        performLibrary(.newFolder)
    }

    @objc func moveLibraryItemsToTrash(_ sender: Any?) {
        performLibrary(.moveToTrash)
    }

    /// Edit › Correct Dictation… while the main window is not in the responder chain: the dictation it last showed.
    @objc func correctDictation(_ sender: Any?) {
        guard mainWindowController?.correctableDictation != nil else { return }
        mainWindowController?.correctDictation(sender)
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// The library's items while the main window is not in the responder chain (it is closed, or another app window
    /// is key and main); otherwise `MainWindowController` answers them first (D14).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(askAboutThis(_:)) { return canAskAboutThis }
        if menuItem.action == #selector(newAskChat(_:)) { return canNewAskChat }
        if menuItem.action == #selector(stopAllAskReplies(_:)) { return canStopAllAskReplies }
        if menuItem.action == #selector(correctDictation(_:)) {
            return mainWindowController?.correctableDictation != nil
        }
        return libraryModel.validate(menuItem, editingText: NSApp.keyWindow?.firstResponder is NSText)
    }
}
