import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI
import os

/// The two ways to obtain speech status: only prepare may start a load.
protocol SpeechStatusSource: Sendable {
    func prepare() async throws -> SpeechServiceStatus
    func status() async throws -> SpeechServiceStatus
}

extension SpeechServiceClient: SpeechStatusSource {}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?
    private var retrievalBackfill: RetrievalBackfillRunner?
    private var retrievalBackfillTask: Task<Void, Never>?
    private var semanticLibrary: SemanticLibrary?
    private var nameSuggestionsTask: Task<Void, Never>?
    /// The onboarding model installs; outlives the onboarding window (design.md D8).
    private var onboardingInstalls: OnboardingInstalls?
    private var speechClient: SpeechServiceClient?
    /// Proves each installed model runs on this Mac (add-model-self-test D1); nil for a test host and a snapshot run.
    private var selfTests: ModelSelfTests?
    /// "Halo Needs Attention" leads only for a failed model check, so it opens Settings › Models (D11).
    private var attentionOpensModels = false
    /// The models whose files failed their SHA-256 at launch and still do, which the repair toast speaks for; nil
    /// until the launch check ends (D17).
    private var damagedAtLaunch: Set<ModelSpec.ID>?
    /// The language models' app side (add-llm-service D9, D12); nil for a test host.
    private var languageModels: LanguageModelCoordinator?
    /// The language models someone added, and the sheet that adds one (add-model-browser D7).
    private var addedModels: AddedModels?
    private var addModelSession: AddModelSession?
    private var llmClient: LLMServiceClient?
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
    /// Voice commands in notes; created with dictation (add-voice-commands).
    private var commands: CommandController?
    /// The live dictation pipeline; nil for a test host and a snapshot run (add-dictation D3).
    private var dictation: DictationWiring?
    /// The floating bar; created with dictation, so a test host and a snapshot run never show it.
    private var floatingBar: FloatingBarController?
    /// The notch island; created with dictation, so a test host never orders its panels front.
    private var island: IslandLiveLink?
    /// Halo's notices for the notch and the floating bar (improve-notch-island D16).
    private var notices: NoticeCenter?
    /// The permission guide a command's "Open Settings" shows, held while it is on screen.
    private var commandGuide: SettingsGuidePanel?
    private lazy var notificationToasts = AppNotificationToasts {
        guard NSApp.isActive, NSApp.modalWindow == nil, let window = NSApp.keyWindow as? ToastContentWindow,
            window.isVisible, !window.isMiniaturized, window.attachedSheet == nil, window.sheetParent == nil,
            window.styleMask.contains(.titled), window.contentViewController != nil
        else { return nil }
        return window
    }
    /// The dial's controls and menus (improve-notch-island D12, D13).
    private var notchTools: NotchTools?
    /// Ask's working ring beside the closed notch (add-ask D22).
    private let askRing = AskRingPresenter()
    /// The notch shelf's recent dictations (improve-notch-island D15).
    private var recentDictations: RecentDictationsCache?
    private var wakeObserver: NSObjectProtocol?
    /// The speech service's latest status, which the client keeps for every reader (add-model-self-test D9).
    private var speechStatus: SpeechServiceStatus? { speechClient?.latest.value }
    /// Reads the status once a second while a speech engine loads.
    private var speechFollow: Task<Void, Never>?
    private var healthMonitor: HealthMonitor?
    private var diagnosticsWindowController: DiagnosticsWindowController?
    private var settingsWindowController: SettingsWindowController?
    /// Help › Keyboard Shortcuts (add-onboarding-shortcuts D12); created on first show. Internal so a test can attach
    /// one.
    var shortcutSheetController: ShortcutSheetWindowController?
    private var wordCalibration: WordCalibrationWindowController?
    private var voiceOverObservation: NSKeyValueObservation?
    private var onboardingWindowController: OnboardingWindowController?
    private var onboardingModel: OnboardingModel?
    /// The launch Terms sheet, kept until Agree or Quit (update-legal-terms OD-15).
    private var termsSheet: NSWindow?
    private let progress = OnboardingProgress(defaults: .standard)
    let modelEgressSettings: ModelEgressSettings
    /// Update checks (add-release-pipeline D6): no controls and no driver unless the build carries strict feed settings.
    private(set) lazy var updates = UpdateController.live(egress: modelEgressSettings, defaults: .standard)
    private lazy var downloadChoice = DownloadChoice(progress: progress, memoryBytes: HardwareMemory.bytes)
    /// The encrypted library; nil for a test host and a snapshot run, which never open it (add-local-store D10).
    private var localStore: LocalStore?
    /// The main window's state. Created on first use, after `localStore` is set for a normal launch.
    private(set) lazy var libraryModel: LibraryWindowModel = makeLibraryModel()
    /// The dictation history windows and fineness line (add-dictation-history D5).
    private let historySettings = DictationHistorySettings(defaults: .standard)
    private let titleSettings = TitleSettings(defaults: .standard)
    private var titles: TitleCoordinator?
    /// Settings' history section: holds a shortening change until it is confirmed (D5).
    private lazy var historySettingsModel = HistorySettingsModel(
        settings: historySettings, deleteAll: { [weak self] in await self?.dictations?.deleteAll() ?? .failed },
        trashAll: { [weak self] in await self?.trashAllDictations() ?? .failed },
        undoTrash: { [weak self] id in await self?.dictations?.undoTrash(changeSetID: id) ?? false })
    /// Dictation history, replay, retry, retention and launch recovery (add-dictation-history D3, D4, D5, D8, D9).
    /// Created with dictation, so a test host and a snapshot run have none of them.
    private var history: DictationHistory?
    private var player: TranscriptPlayer?
    private var meetingPlayback: MeetingPlaybackController?
    private var retry: DictationRetry?
    private var retention: HistoryRetention?
    private var recovery: DictationRecovery?
    private var showedDictationsBeforeRecovery = false
    private var historyChanges: Task<Void, Never>?
    /// Lets the launch's recovered notice show once (D4).
    private var recoveredNotice = OnceGate()
    /// The Dictations section's model; nil for a test host and a snapshot run.
    private var dictations: DictationsModel?
    private var calendarSection: CalendarSection?
    /// The notes preferences (add-notes-editor D16, D17, D19).
    private lazy var notesSettings = NotesSettings(defaults: .standard, history: historySettings)
    /// Holds background notes work while a dictation runs (D22).
    private let notesGate = NotesWorkGate()
    /// Every note write the App makes (D15); created when the library opens, never for a test host.
    private(set) var notesCoordinator: NotesCoordinator?
    private(set) var vaultRecovery: VaultRecovery?
    private var vaultImports: VaultImportCoordinator?
    private var vaultGraphSources: VaultGraphSources?
    private let vaultExports = VaultExportPanel()
    private(set) var needsLibraryRecovery = false
    private var notesBackfillStarted = false
    private var noteTermination: NoteTermination?
    /// No-field dictation into today's note (D17); created with dictation.
    private var today: TodayDictation?
    /// What the main window's note views share (D18); created with the coordinator.
    private var noteViews: NoteViewContext?
    /// Meetings (add-meeting-capture D19): created once the library opens, so a test host and a snapshot run have
    /// none, and nothing records before the store can journal it.
    private var meetings: MeetingCoordinator?
    private lazy var meetingSettings = MeetingSettings(defaults: .standard)
    private var meetingRecovery: MeetingRecovery?
    private var meetingCaptions: MeetingCaptionsController?
    private var markMomentShortcut: MarkMomentShortcut?
    private var callDetector: CallDetector?
    private var outputRoute: OutputRouteObserver?
    private var meetingTasks: [Task<Void, Never>] = []
    /// The first-use window, or Set Up Meetings… from Settings (D14).
    private var meetingSetup: MeetingAudioStepWindowController?
    private lazy var meetingCalendar = CalendarLink()
    /// Keep my meeting audio, Keep call audio and Delete All Meeting Audio (D17); its store is set when the library
    /// opens.
    private lazy var meetingRetention = MeetingRetentionModel(settings: meetingSettings)
    /// The dictionary and snippets over the open library (add-personalization D3); nil until it opens.
    private var personalizationStore: PersonalizationStore?
    /// Teach Halo's shortcut, menu item and Service (add-personalization D13); created with dictation.
    private var teachHalo: TeachHaloWiring?
    /// The learned habits of writing style (add-writing-styles-and-languages D8), once notices exist.
    private var styleNotice: StyleNotice?
    private var teachHaloService: TeachHaloService?
    #if DEBUG
        private var graphRendererSpikeWindow: NSWindow?
        private var isGraphRendererSpike = false
        private var isG0Run = false
    #endif

    init(
        networkDefaults: UserDefaults = .standard, localStore: LocalStore? = nil, notices: NoticeCenter? = nil
    ) {
        modelEgressSettings = ModelEgressSettings(defaults: networkDefaults)
        self.localStore = localStore
        self.notices = notices
    }

    /// Binds the admitted writer before the Library model captures it.
    @MainActor static func prepareCommittedLibrary(_ store: LocalStore) async -> AppDelegate {
        let delegate = AppDelegate()
        delegate.localStore = store
        await delegate.libraryModel.storeOpened()
        return delegate
    }

    // The shipping entry point has a separate composition; it cannot start interim writers.
    #if !HALO_DISTRIBUTION
        // Test-host evidence reads the actual startup objects, not the environment guard.
        var liveStartupIsIdle: Bool {
            localStore == nil && resourceCoordinator == nil && speechClient == nil
                && languageModels == nil && addedModels == nil && selfTests == nil && dictation == nil
                && commands == nil && onboardingWindowController == nil
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            do {
                try HaloFonts.registerBundledFonts()
            } catch {
                HaloLog.ui.error("font registration failed: \(String(describing: error), privacy: .public)")
            }
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains(GraphRendererSpikeFixture.flag) {
                    isGraphRendererSpike = true
                    guard let count = GraphRendererSpikeFixture.requestedCount(ProcessInfo.processInfo.arguments) else {
                        HaloLog.ui.error("graph renderer spike requires a valid node count")
                        NSApp.terminate(nil)
                        return
                    }
                    do {
                        let canvas = try GraphRendererSpikeView(scene: GraphRendererSpikeScene(count: count))
                        let window = GraphRendererSpikeFixture.makeWindow(canvas: canvas)
                        graphRendererSpikeWindow = window
                        if let output = GraphRendererSpikeReceipt.requestedURL(ProcessInfo.processInfo.arguments) {
                            GraphRendererSpikeReceipt.run(canvas: canvas, window: window, output: output)
                        }
                        NSApp.activate()
                        window.makeKeyAndOrderFront(nil)
                    } catch {
                        HaloLog.ui.error("graph renderer spike setup failed")
                        NSApp.terminate(nil)
                    }
                    return
                }
                // Debug snapshot mode: renders the registered windows to PNG and exits; nothing else starts (fix-main-window-chrome D6).
                if WindowSnapshot.runIfRequested() { return }
                if NotchFixtures.runIfRequested() { return }
                // Debug permission probe: writes the TCC state to JSON and exits (add-permissions-onboarding D1).
                if PermissionProbe.runIfRequested() { return }
                // Debug self-test probe (`-HaloSelfTestProbe <absolute file>`): checks every installed model, writes
                // one JSON line each and exits, before any store, monitor, hotkey or window exists (add-model-self-test D13).
                if SelfTestProbe.runIfRequested() { return }
                #if HALO_APP_STORE
                    // Debug store probe: vault work on a granted folder, written to JSON (add-macos-testflight D9).
                    if StoreSandboxProbe.runIfRequested() { return }
                #endif
                // Debug dictation load gate: drives fixture dictations into its own window and exits (add-dictation-cleanup D13).
                if G0Runner.runIfRequested() {
                    isG0Run = true
                    return
                }
                // Debug Meeting audio probe: runs the tap self-probe, writes its verdict to JSON and exits (add-meeting-capture D3).
                if TapProbeLaunch.runIfRequested() { return }
            #endif
            statusItemController = StatusItemController(
                openWindow: { [weak self] in self?.showMainWindow() },
                openOnboarding: { [weak self] in self?.onboardingWindowController?.show() },
                // Diagnostics… is hidden while "Halo Needs Attention" leads, so this is also the lead's action, which opens
                // Settings › Models when only a failed model check needs the user (add-model-self-test D11).
                openDiagnostics: { [weak self] in
                    guard let self else { return }
                    if attentionOpensModels { showSettings(tab: "Models") } else { showDiagnostics(nil) }
                },
                menuWillShow: { [weak self] in
                    self?.updateStatusItem()
                    self?.refreshSpeechStatusIfNotReady()
                }
            )

            statusItemController?.menu.openShortcuts = { [weak self] in self?.showKeyboardShortcuts(source: "menu") }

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
            let producers = ModelDownloadProducers(
                settings: modelEgressSettings, defaults: .standard, progress: progress)
            let coordinator = producers.resources
            resourceCoordinator = coordinator
            let llmClient = LLMServiceClient.embedded()
            self.llmClient = llmClient
            let llm = LanguageModelCoordinator(
                client: llmClient, installs: coordinator, catalog: LanguageModelCoordinator.bundledCatalog(),
                defaults: .standard)
            // Registered here, before the launch refresh reads the download queue (add-model-browser D2).
            let added = AddedModels(
                client: llmClient, installs: coordinator,
                offered: ModelRegistry.all + ModelRegistry.meetings + llm.specs, defaults: .standard,
                isBusy: { [weak llm] in llm.map { $0.pressureHeld || $0.runningCheck != nil } ?? false })
            addedModels = added
            addModelSession = AddModelSession(
                added: added, network: modelEgressSettings,
                hasRow: { [weak llm, weak coordinator] id in
                    llm?.specs.contains { $0.id == id } == true && coordinator?.readiness[id] != .missing
                })
            let tier = HardwareModelTiers.recommend(memoryBytes: HardwareMemory.bytes ?? 0).tier
            let semantic = SemanticLibrary(
                client: llmClient, resources: coordinator,
                isRecording: { [weak self] in
                    switch self?.meetings?.activity {
                    case .recording, .paused: true
                    case .idle, .processing, nil: false
                    }
                },
                wasRemoved: { [progress] in progress.removedModels.contains(SemanticSearch.model.id) })
            semanticLibrary = semantic
            configureLibrary(
                service: llmClient, tier: tier, embedder: semantic.embedder, languageModels: llm,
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
            let player = TranscriptPlayer()
            self.player = player
            // A capture pauses playback and holds back a running word timing pass until it settles (add-transcript-player
            // D6, D8).
            let history = DictationHistory(
                settings: historySettings,
                pausePlayback: { [weak self, weak player] in
                    self?.meetingPlayback?.pause()
                    if let dictations = self?.dictations { dictations.captureWillStart() } else { player?.pause() }
                })
            self.history = history
            // The one microphone input: dictation, onboarding and the Settings meter are its clients (add-capture-hub D1).
            // The cleaner reads the self-tests' S1-mini gate and sessions take their route-around (add-model-self-test
            // D9, D10); the checks are created just below, over the controller's signals.
            let cleanupGate = OSAllocatedUnfairLock(initialState: true)
            let wiring = DictationWiring(
                monitor: monitor, speech: speech, hub: CaptureHub(), history: history.sink,
                workAdmission: notesGate.workAdmission,
                allowsModel: { cleanupGate.withLock { $0 } },
                engineRoute: { [weak self] pin in
                    guard let selfTests = self?.selfTests else { return pin }
                    return selfTests.preferredEngine(pin: pin)
                })
            dictation = wiring
            wiring.vocabulary.history = history
            // After the coordinator and the speech client; started after the launch `refresh()` below. The quiet gate is
            // the app's one dictation guard, fed below (add-model-self-test D6, D7; add-llm-service D9).
            let selfTests = ModelSelfTests(
                installs: coordinator, service: .live(speech), store: ModelSelfTestStore(defaults: .standard),
                quiet: QuietGate(isHeld: { coordinator.isGuardHeld }, heldChanges: coordinator.guardChanges()),
                speechPin: { [settings = wiring.settings] in settings.speechPin },
                language: { [settings = wiring.settings] in settings.mainLanguage }, cleanupGate: cleanupGate)
            selfTests.onFailure = { [weak self] _ in self?.announceFailedChecks() }
            self.selfTests = selfTests
            // A pass over a stored dictation takes the engine dictation would use for its language (D9).
            let retry = DictationRetry.live(
                speech,
                route: { [settings = wiring.settings] language in
                    selfTests.speechRoute(pin: settings.speechPin, language: language)
                })
            self.retry = retry
            makeDictations(wiring: wiring, history: history, retry: retry, player: player)
            attachDictation(wiring)
            installCommands(on: wiring, service: llmClient, languageModels: llm)
            observeLibraryInputs()
            observeSpeechStatus()
            // The app-wide dictation guard: keyDown until 1 s after settled (add-llm-service D9).
            let signals = wiring.controller.signals()
            Task { [weak self] in
                for await signal in signals {
                    switch signal {
                    case .keyDown(let session, _): coordinator.keyDown(session: session)
                    case .settled(let session, let outcome, _, _, _):
                        coordinator.settled(
                            session: session, at: .now,
                            holdOver: outcome == .command ? .zero : DictationGuard.holdOver)
                        self?.dictations?.captureDidSettle()
                    }
                }
            }
            if let askSession {
                askSession.dictation = wiring.controller
                AskComposerDictation.install(
                    on: wiring.controller, main: { [weak self] in self?.mainWindowController },
                    quickAsk: { [weak self] in self?.quickAsk })
                NSApp.mainMenu = MainMenu.make(
                    registry: libraryModel.state.registry, checksForUpdates: updates.policy.isAvailable)
            }

            // Onboarding replaces the main window until it is complete, at the saved step (D12).
            let route = producers.launch.route
            let showsWindow = route.showsWindow(
                openedAtLogin: LaunchRoute.openedAtLogin(NSAppleEventManager.shared().currentAppleEvent),
                termsNeeded: TermsAssent(defaults: .standard).needsAcceptance)
            switch route {
            case .mainWindow:
                // Opened at login: the Dock icon, the menu bar item and the dictation keys are enough (D3).
                if showsWindow { showMainWindow() } else { HaloLog.app.notice("launch at login window=0") }
            case .onboarding:
                let onboarding = makeOnboarding(
                    monitor: monitor, installs: installs, speech: speech, selfTests: selfTests, dictation: wiring)
                onboarding.show()
            }
            presentTermsAssentIfNeeded()
            updateStatusItem()

            Task {
                await coordinator.refresh()
                selfTests.start()
                llm.start()
                added.start()
                // A damaged model is offered for repair, never downloaded on its own (add-model-self-test D17).
                offerRepair(coordinator: coordinator)
                producers.resumeSavedChecklist(downloadChoice.firstRunOrder)
                #if DEBUG
                    await producers.runDebugInstalls(arguments: ProcessInfo.processInfo.arguments)
                #endif
                // Loads the installed speech models, including one installed just above (add-speech-service D11).
                do {
                    let status = try await speech.prepare()
                    let engines = SpeechEngineID.allCases.compactMap { id in
                        status.engines[id].map { "\(id.rawValue)=\(Self.stateName($0))" }
                    }
                    let apple = status.appleLanguages.map(\.rawValue).joined(separator: ",")
                    let line =
                        "\(engines.joined(separator: " ")) apple=\(apple) cleanup=\(Self.stateName(status.cleanup))"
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
    #else
        /// The shipping lane binds its committed library before AppKit runs (`AppLaunch`). Speech, dictation and the
        /// model roots wait on the provisioned topology (OD6); this composition shows the library and offers updates,
        /// asking the first-contact question before the updater starts (D6, OD7 defaults).
        func applicationDidFinishLaunching(_ notification: Notification) {
            do {
                try HaloFonts.registerBundledFonts()
            } catch {
                HaloLog.ui.error("font registration failed: \(String(describing: error), privacy: .public)")
            }
            showMainWindow()
            updates.launch()
            updates.askIfNeeded()
        }
    #endif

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
        LocalStore(
            root: root, keys: keys(identifier), requiresNotesRecovery: true, independentDictationJournal: true)
    }

    /// Compose the library before the window's lazy model is first used. The hosted test supplies an isolated
    /// store and a fake service to this same launch path, without starting onboarding or the capture pipeline.
    func configureLibrary(
        service: any AskStreamingService, tier: HardwareTier, embedder: (any PassageEmbedder)? = nil,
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
        vaultRecovery = VaultRecovery(store: store)
        let imports = VaultImportCoordinator(store: store, gate: notesGate)
        imports.libraryChanged = { [weak self] in await self?.libraryModel.reload() }
        vaultImports = imports
        let settings = AskSettings(defaults: defaults)
        askSettings = settings
        let notices = AskNotices(
            visibility: askVisibility ?? { [weak self] in self?.askVisibility ?? .init() },
            openChat: { [weak self] id, quick in self?.openAskAnswer(id, inQuickAsk: quick) ?? false },
            post: { [weak self] toast in self?.notices?.postToast(toast) ?? false },
            retire: { [weak self] key in self?.notices?.retireToast(key: key) })
        let policy = modelEgressSettings.policy
        let configuredSearch = makeWebSearch?(policy)
        let webSearch = configuredSearch.flatMap { $0.egress === policy ? $0 : nil }
        let runner = AskRunner(
            store: store, service: service, tier: tier, embedder: embedder, webSearch: webSearch,
            memory: settings.memory,
            replyCompleted: { [weak notices] chatID, title in notices?.completed(chatID: chatID, title: title) },
            replyFailed: { [weak notices] chatID in notices?.failed(chatID: chatID) },
            agent: makeAgent(changes: settings.changes))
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
                askRing.setActivity(activity)
            }
        }
        askQuit = AskQuit(runner: runner)
        libraryModel.askRunner = runner
        libraryModel.embedder = embedder
        libraryModel.askNotices = notices
        askSession = AskSession(
            store: store, runner: runner, liveWebConfiguration: liveWebConfiguration,
            languageModels: languageModels,
            openModels: { [weak self] id in self?.showSettings(tab: "Models", selectingModel: id) },
            checkSpeechStatus: { [weak self] in try? await self?.speechClient?.prepare() },
            openSpeechModels: { [weak self] in self?.showSettings(tab: "Models") }, memory: settings.memory,
            loadModelEarly: { [weak self] in self?.loadAskModelEarly($0) })
        askSession?.notices = notices
        if let askSession {
            connectMemory(askSession, store: store)
            connectChanges(askSession) { [weak self] in self?.mainWindowController?.window }
            if let memories { askSession.remember = { memories.remember($0) } }
        }
        VoiceInventory.shared.prepare()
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
        // HaloNotes indexes every body write from the first one after open (add-notes-editor D6).
        await store.setNoteIndexer(NoteIndexAdapter())
        do {
            try await store.open()
        } catch {
            // LocalStore.open logs the case name. History drops its events and says so (R3); Dictations shows the
            // locked state, and the library its unavailable state with Try Again (add-library-views D20).
            needsLibraryRecovery = (error as? StoreError) == .recoveryRequired
            stopRetrievalBackfill()
            await vaultRecovery?.refresh()
            libraryModel.storeOpenFailed(outOfSpace: store.isLowOnSpace)
            notices?.storeOpened(false)
            await dictations?.attach(nil)
            return
        }
        needsLibraryRecovery = false
        await vaultRecovery?.refresh()
        #if DEBUG
            do {
                try await seedStoreIfRequested(store)
            } catch {
                HaloLog.store.notice("store seed failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        #endif
        notices?.storeOpened(true)
        // The library first, so Home draws without waiting for the Dictations model's full reload.
        await libraryModel.storeOpened()
        await storeDidOpen(store)
        offerRecoveryOnHome()
    }

    @discardableResult
    func verifyVaultRecovery(in window: NSWindow? = nil) async -> Bool {
        guard let vaultRecovery, let parent = window ?? mainWindowController?.window else { return false }
        let wasLocked = needsLibraryRecovery
        let verified = await vaultRecovery.verify(in: parent, locked: wasLocked)
        if verified, wasLocked, needsLibraryRecovery {
            needsLibraryRecovery = false
            await openStore()
        } else if verified, let store = localStore {
            startNotesBackfill(store)
        }
        return verified
    }

    private func offerRecoveryOnHome() {
        let seen = "vault.recoveryHomeOfferSeen"
        guard !libraryDefaults.bool(forKey: seen), let recovery = vaultRecovery,
            let window = mainWindowController?.window, window.isKeyWindow, window.attachedSheet == nil,
            libraryModel.state.destination == .section(.home), libraryModel.state.path.isEmpty,
            libraryModel.state.load == .ready
        else { return }
        libraryDefaults.set(true, forKey: seen)
        let offer = NSAlert()
        offer.messageText = "Build your brain"
        offer.informativeText =
            vaultGraphSources == nil
            ? "Save a recovery key and bring your notes into your library."
            : "Save a recovery key, bring in notes, or choose whether to connect Calendar and Contacts."
        var actions: [@MainActor () -> Void] = []
        if !recovery.canWriteNotes {
            offer.addButton(withTitle: "Verify Recovery Key…")
            actions.append { [weak self, weak window] in Task { await self?.verifyVaultRecovery(in: window) } }
        }
        offer.addButton(withTitle: "Import Markdown Notes…")
        actions.append { [weak self] in self?.importMarkdownNotes(nil) }
        offer.addButton(withTitle: "Bring in Apple Notes…")
        actions.append { [weak self] in self?.showAppleNotesHelp() }
        if vaultGraphSources != nil, libraryModel.state.registry.shipped.contains(.sources) {
            offer.addButton(withTitle: "Review Sources…")
            actions.append { [weak self] in self?.libraryModel.state.select(.section(.sources)) }
        }
        offer.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        offer.beginSheetModal(for: window) { answer in
            let index = answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard actions.indices.contains(index) else { return }
            // AppKit still counts the question as the window's sheet here, and these actions open the next one.
            Task { @MainActor in actions[index]() }
        }
    }

    @objc func importMarkdownNotes(_ sender: Any?) {
        guard let store = localStore, let imports = vaultImports, libraryModel.state.load == .ready,
            imports.phase != .scanning, imports.phase != .importing
        else { return }
        showMainWindow()
        guard let window = mainWindowController?.window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Markdown Folder"
        panel.message = "Choose an Obsidian vault or a folder of Markdown notes. Halo copies the reviewed files."
        panel.prompt = "Review"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let picked = panel.url else { return }
            libraryModel.state.select(.section(.sources))
            imports.prepare(picked: picked, protecting: vaultProtectedRoots(store))
        }
    }

    @objc func exportObsidianVault(_ sender: Any?) {
        showVaultExport(.markdown)
    }

    @objc func exportEverything(_ sender: Any?) {
        showVaultExport(.jsonl)
    }

    private func showVaultExport(_ kind: VaultExportKind, in parent: NSWindow? = nil) {
        guard vaultImports != nil, let store = localStore, libraryModel.state.load == .ready else { return }
        if parent == nil { showMainWindow() }
        guard let window = parent ?? mainWindowController?.window else { return }
        vaultExports.present(
            kind, in: window, using: store, protecting: vaultProtectedRoots(store), gate: notesGate,
            meetingIsRecording: { [weak self] in self?.meetingIsRecording ?? false })
    }

    private var meetingIsRecording: Bool {
        if case .recording? = meetings?.activity { return true }
        return false
    }

    /// A meeting needs the memory more, so then the model loads when the question is sent.
    private func loadAskModelEarly(_ model: AskRunner.Model) {
        guard !meetingIsRecording, let askRunner else { return }
        Task { await askRunner.loadEarly(model) }
    }

    private func vaultProtectedRoots(_ store: LocalStore) -> [URL] {
        let library = store.storageRoot
        let storage = [library.lastPathComponent == "HaloData.noindex" ? library.deletingLastPathComponent() : library]
        let models = ModelStoreLocation.defaultRoot()
        return FileManager.default.fileExists(atPath: models.path) ? storage + [models] : storage
    }

    private func showAppleNotesHelp() {
        guard let window = mainWindowController?.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = VaultAppleNotesHelp.title
        alert.informativeText = VaultAppleNotesHelp.body
        alert.addButton(withTitle: VaultAppleNotesHelp.doneButton)
        alert.beginSheetModal(for: window)
    }

    private func forgetVaultSource(_ sourceID: String) {
        guard let store = localStore, let imports = vaultImports, let controller = mainWindowController,
            controller.window.attachedSheet == nil
        else { return }
        Task { [weak self] in
            do {
                guard let preview = try await store.vaultForgetPreview(sourceID: sourceID) else {
                    return await imports.refreshSources()
                }
                controller.presentMemorySheet { close in
                    AnyView(
                        VaultForgetSheet(
                            preview: preview, store: store,
                            forgotten: { ids, cleanupPending in
                                guard let self else { return }
                                let doomed = Set(ids)
                                self.libraryModel.state.path.removeAll { route in
                                    guard case .item(.note, let id) = route else { return false }
                                    return doomed.contains(id)
                                }
                                if cleanupPending {
                                    self.notices?.postToast(
                                        .init(
                                            key: "vault.forget", title: "Source removed",
                                            detail: "Halo will finish cleaning up its files when the library reopens."
                                        ))
                                }
                                Task {
                                    await self.libraryModel.reload()
                                    await imports.refreshSources()
                                }
                            }, close: close))
                }
            } catch {
                await self?.showVaultMessage(
                    "Couldn’t forget this source", detail: "Try again from Sources.", in: controller.window)
            }
        }
    }

    private func showVaultMessage(_ title: String, detail: String, in window: NSWindow) async {
        guard window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        _ = await alert.beginSheetModal(for: window)
    }

    private func vaultSourcesView() -> AnyView? {
        guard let imports = vaultImports else { return nil }
        let sourcesVisible = libraryModel.state.registry.shipped.isSuperset(of: [.graph, .people])
        return AnyView(
            VaultSourcesView(
                coordinator: imports, pick: { [weak self] in self?.importMarkdownNotes(nil) },
                appleNotesHelp: { [weak self] in self?.showAppleNotesHelp() },
                verifyRecovery: { [weak self] in await self?.verifyVaultRecovery() == true },
                forget: { [weak self] in self?.forgetVaultSource($0) },
                graphSources: sourcesVisible ? vaultGraphSources : nil))
    }

    /// The library opened, at launch or through the library's Try Again: dictation history and the Dictations
    /// section use it (add-dictation-history D3, D10).
    private func storeDidOpen(_ store: LocalStore) async {
        startHistory(store)
        startPersonalization(store)
        historySettingsModel.store = store
        await startMeetings(store, root: StoreLocation.defaultRoot())
        await dictations?.attach(store)
        await calendarSection?.model.reloadHaloItems()
        startNotes(store)
        await vaultGraphSources?.open()
        await startAsk(store)
        startRetrievalBackfill(store)
    }

    private func startRetrievalBackfill(_ store: LocalStore) {
        semanticLibrary?.open(store)
        guard retrievalBackfillTask == nil, let resources = resourceCoordinator else { return }
        let mentionIndexer = GraphMentionAdapter()
        let runner = RetrievalBackfillRunner(
            store: store,
            mayRun: { [weak self] in
                guard let self else { return false }
                switch meetings?.activity {
                case .recording, .paused: return false
                case .idle, .processing, nil:
                    return VaultExchange.historyPowerAndIdleReady()
                }
            },
            mayRunForOwner: { [weak self] in
                guard let self, !GraphSectionModel.isReading else { return false }
                switch meetings?.activity {
                case .recording, .paused: return false
                case .idle, .processing, nil: return true
                }
            },
            shouldPause: resources.shouldPause, graphNoteIndexer: mentionIndexer, graphMeetingIndexer: mentionIndexer,
            onError: { error in
                let reason = DictationHistory.reason(error)
                HaloLog.store.notice("library projection failed reason=\(reason, privacy: .public)")
            })
        retrievalBackfill = runner
        notesSettings.suggestsNamesChanged = { [weak self] in self?.applyNameSuggestions(store) }
        applyNameSuggestions(store)
        libraryModel.readNames = { [weak self] in self?.retrievalBackfill?.ownerIsWaiting(steps: $0) }
        retrievalBackfillTask = Task(priority: .background) { [weak self] in
            await runner.run()
            guard let self, retrievalBackfill === runner else { return }
            retrievalBackfill = nil
            retrievalBackfillTask = nil
        }
    }

    private func applyNameSuggestions(_ store: LocalStore) {
        let on = notesSettings.suggestsNames
        let previous = nameSuggestionsTask
        nameSuggestionsTask = Task {
            await previous?.value
            do {
                try await store.setFindsGraphNames(on)
            } catch {
                let reason = DictationHistory.reason(error)
                HaloLog.store.notice("name suggestions failed reason=\(reason, privacy: .public)")
            }
        }
    }

    private func stopRetrievalBackfill() {
        semanticLibrary?.close()
        retrievalBackfillTask?.cancel()
        retrievalBackfillTask = nil
        retrievalBackfill = nil
    }

    /// The notes coordinator over the open library, and the launch backfill of notes never indexed (D6, D15). Runs
    /// once: a second open report starts nothing again.
    private func startNotes(_ store: LocalStore) {
        guard notesCoordinator == nil else { return }
        let coordinator = NotesCoordinator(store: store, settings: notesSettings, gate: notesGate)
        coordinator.canWriteNotes = { [weak self] in self?.vaultRecovery?.canWriteNotes == true }
        coordinator.verifyRecovery = { [weak self] in await self?.verifyVaultRecovery() == true }
        coordinator.undoManager = { [weak self] in self?.mainWindowController?.window.undoManager }
        coordinator.notesChanged = { [weak self] in
            guard let self else { return }
            Task { await self.libraryModel.reload() }
        }
        coordinator.noteClosed = { [weak self] in self?.commands?.noteClosed($0) }
        notesCoordinator = coordinator
        noteTermination = NoteTermination(coordinator: coordinator)
        let noteViews = makeNoteViews(coordinator)
        self.noteViews = noteViews
        libraryModel.attachNotes(noteViews)
        if LibrarySectionRegistry.shipping.showsNoteActions {
            statusItemController?.menu.openToday = { [weak self] in self?.openToday() }
        }
        startNotesBackfill(store)
    }

    private func startNotesBackfill(_ store: LocalStore) {
        guard !notesBackfillStarted, vaultRecovery?.canWriteNotes == true else { return }
        notesBackfillStarted = true
        NotesBackfill(store: store, gate: notesGate).start()
    }

    /// The note views' context: the window's stack, the library's notes and tags for completion, and the Dictate
    /// item over the live controller (D11, D18).
    private func makeNoteViews(_ coordinator: NotesCoordinator) -> NoteViewContext {
        let context = NoteViewContext.live(coordinator: coordinator, settings: notesSettings) { [weak self] in
            self?.modelEgressSettings.isOffline ?? false
        }
        context.openNote = { [weak self] id in self?.libraryModel.state.open(.item(.note, id)) }
        context.links.openInHalo = { [weak self] in self?.libraryModel.openHaloLink($0) ?? false }
        context.isOpenInWindow = { [weak self] id in
            self?.libraryModel.state.path.contains(.item(.note, id)) ?? false
        }
        context.notes = { [weak self] in
            guard let self else { return [] }
            let folders = Dictionary(
                libraryModel.state.snapshot.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            return libraryModel.state.snapshot.notes.map {
                NoteCandidate(title: $0.title, folderPath: $0.folderID.flatMap { folders[$0] })
            }
        }
        context.tags = { [weak self] in self?.libraryModel.state.snapshot.tags.map(\.path) ?? [] }
        context.dictation = NoteDictation(
            isReady: { [weak self] in
                guard let report = self?.healthMonitor?.report, self?.dictation != nil else { return false }
                return report.hotkeyReady && report.microphone == .granted
            },
            isListening: { [weak self] in
                switch self?.dictation?.controller.state {
                case .listening?, .paused?: true
                default: false
                }
            },
            level: { [weak self] in self?.dictation?.controller.level ?? -160 },
            toggle: { [weak self] in
                guard let controller = self?.dictation?.controller else { return }
                switch controller.state {
                case .listening, .paused: controller.stop()
                default: controller.startFromMenu()
                }
            })
        return context
    }

    /// A no-field notice's Open Today: the daily note that got the words, even after midnight, else today's (D17).
    func openDictatedToday() {
        guard let today else { return openToday() }
        showMainWindow()
        Task {
            do {
                guard let id = try await today.noteToOpen() else { return }
                libraryModel.state.open(.item(.note, id))
            } catch {
                HaloLog.notes.notice("notes today failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
    }

    /// File › Today and the status item's Open Today: today's note in the main window, created when missing (D16).
    func openToday() {
        guard let coordinator = notesCoordinator else { return }
        showMainWindow()
        Task {
            do {
                let id = try await coordinator.openToday()
                libraryModel.state.open(.item(.note, id))
            } catch {
                HaloLog.notes.notice("notes today failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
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
        return .init(mainIsActiveAndKey: NSApp.isActive && mainKey, mainChat: mainChat, quickChat: quickChat)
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
            let expired = try await store.expireChats(keepDays: days, at: .now)
            await libraryModel.chatsExpired(expired)
        } catch {
            HaloLog.llm.notice("\(AskLogLine.failed(.libraryUnavailable), privacy: .public)")
        }
    }

    /// The Memory section's model over the open library (add-agent-memory D7). Nil while Memory is not offered.
    private(set) lazy var memories: MemoryModel? = {
        guard let localStore, let askSettings, askSettings.memory.isOffered else { return nil }
        return MemoryModel(
            store: localStore, library: libraryModel,
            host: .init(
                use: { [weak self] in
                    guard askSettings.usesMemory else { return .off }
                    guard let model = self?.askSession?.modelID else { return .on }
                    return askSettings.memory.isRead(by: model) ? .on : .modelNotPassed
                },
                turnOn: { askSettings.usesMemory = true },
                post: { [weak self] in self?.notices?.postToast($0) },
                retire: { [weak self] in self?.notices?.retireToast(key: $0) },
                forget: { [weak self] question, chosen in
                    guard let self, let dictations else { throw MemoryError.changed }
                    return try await dictations.forgetMemory(
                        question, chosen: chosen, in: localStore
                    ) { report in self.libraryModel.memoryForgotten(in: report.chatIDs) }
                },
                present: { [weak self] in self?.mainWindowController?.presentMemorySheet($0) ?? false }))
    }()

    private func trashAllDictations() async -> DictationsTrashOutcome {
        let outcome = await dictations?.trashAll() ?? .failed
        if case .moved = outcome {
            await libraryModel.sayMemoriesGoing(with: "these dictations") {
                try await $0.memoryLoss(fromAll: .dictation)
            }
        }
        return outcome
    }

    private func openMemory(_ id: String) {
        libraryModel.state.select(.section(.memory))
        libraryModel.state.lens.query = ""
        libraryModel.state.overlay = nil
        libraryModel.state.open(.memory(id))
        showMainWindow()
    }

    /// Ask's tools (add-agent-tools D5, D17): reads always, writes through the notes coordinator while Let Ask change
    /// your library is on. `AgentOffer` decides whether a model gets any of them.
    private func makeAgent(changes: ChangesSwitch) -> AskRunner.Agent {
        // The switch is read again at each write (`AgentWriterTests.changesTurnedOffBetweenTwoWritesRefuseTheSecond`).
        .app(
            changes: changes, notes: { [weak self] in self?.notesCoordinator },
            host: { [weak self] in self?.agentHost ?? AgentHost() })
    }

    /// What the app does around a change of Ask's or its Undo (add-agent-tools 2.3, 3.3, 3.4).
    private var agentHost: AgentHost {
        AgentHost(
            movedToTrash: { [weak self] items in
                self?.libraryModel.askMovedToTrash(
                    items.compactMap { item in ItemKind(rawValue: item.kind).map { ($0, item.id) } })
            },
            changed: { [weak self] tool, items in
                guard let self else { return }
                if items.contains(where: { $0.kind == "dictation" }) { libraryModel.host.dictationsChanged() }
                switch tool {
                case .saveWord: await personalizationStore?.rebuild()
                case .savePerson: libraryModel.readNames(24)
                // The notes coordinator reads the window again after a change of a note.
                default: if !items.contains(where: { $0.kind == "note" }) { await libraryModel.reload() }
                }
            },
            trashChat: { [weak self] id, asking, time in
                guard let runner = self?.askRunner else { throw StoreError.notOpen }
                _ = try await runner.trashConversation(id: id, askedBy: asking, at: time)
            })
    }

    /// Change cards (add-agent-tools D6, D14): Open shows the item in the main window, Undo goes through the notes so
    /// an open editor saves first, Do It runs the call the card froze, and Retry asks first on `window`.
    private func connectChanges(_ session: AskSession, window: @escaping @MainActor () -> NSWindow?) {
        session.openItem = { [weak self] item in
            guard let self else { return }
            switch item.kind {
            case "note": libraryModel.showNote(item.id)
            case "meeting": libraryModel.showMeeting(item.id)
            case "person":
                libraryModel.state.select(.section(.people))
                libraryModel.state.open(.graphIdentity(item.id))
            default: return
            }
            showMainWindow()
        }
        session.undoStep = { [weak self] id in
            guard let self, let coordinator = notesCoordinator else { throw StoreError.invalidJournal }
            let tool = try await coordinator.store.askStep(id: id).flatMap { AgentToolName(rawValue: $0.tool) }
            let items = try await coordinator.store.askStepItems(id: id)
            let results = try await coordinator.undoStep(id)
            if let tool { await agentHost.changed(tool, items) }
            return results
        }
        session.changesLibrary = { [weak self] in self?.askSettings?.changesLibrary ?? true }
        session.doIt = { [weak self] id in
            // Turned off since the card was drawn: nothing runs, and the card says why (D6).
            guard let self, askSettings?.changesLibrary == true else {
                return .notDone(AskChangeCard.changesOffText)
            }
            guard let coordinator = notesCoordinator else { return .notDone(AgentWriter.doItProblem) }
            return await AgentWriter(store: coordinator.store, notes: coordinator, host: agentHost).doIt(id)
        }
        session.confirmRetry = { count in await AskRetryQuestion.ask(changes: count, in: window()) }
    }

    /// Delete on something that Ask refused to remember drops the app's copies too (D4).
    private func connectMemory(_ session: AskSession, store: LocalStore) {
        if memories != nil {
            session.openMemory = { [weak self] in self?.openMemory($0) }
            session.useMemory = { [weak self] in self?.askSettings?.usesMemory = true }
        }
        session.eraseMessage = { [weak self] id in
            guard let dictations = self?.dictations else { return false }
            return await dictations.eraseRefusedMessage(id, in: store) != .failed
        }
        session.eraseDictation = { [weak self] id in
            switch await self?.dictations?.erase(id: id) {
            case .finished, .cleanupIncomplete: true
            case .failed, nil: false
            }
        }
    }

    /// Connected tools (add-agent-tools D11). Nil while `ConnectedToolsOffer` is off, and then nothing of them exists:
    /// no section in Settings, no keychain read, no server and no program.
    private(set) var connectedTools: MCPHost?

    private func startConnectedTools(_ store: LocalStore) async {
        guard ConnectedToolsOffer.isEnabled, connectedTools == nil else { return }
        let tools = ConnectedTools.live(
            egress: modelEgressSettings.policy, bundleIdentifier: Bundle.main.bundleIdentifier ?? HaloLog.subsystem,
            library: store.storageRoot)
        connectedTools = MCPHost(
            tools: tools, records: MCPNoCallRecords(), announce: { DictationsModel.postAnnouncement($0) })
        await tools.open(store)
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
        await startConnectedTools(store)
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
            openSpeechModels: { [weak self] in self?.showSettings(tab: "Models") }, readAloud: readAloud,
            memory: askSettings?.memory ?? false,
            loadModelEarly: { [weak self] in self?.loadAskModelEarly($0) })
        session.dictation = dictation?.controller
        session.notices = askSession?.notices
        connectMemory(session, store: store)
        let settings = askSettings
        connectChanges(session) { [weak self] in self?.quickAsk?.panel }
        quickAsk = QuickAskController(
            session: session,
            display: {
                let point = NSEvent.mouseLocation
                let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
                return screen.map { QuickAskController.Display(screen: $0) }
            },
            dictationKey: { [weak self] in self?.libraryModel.state.dictationKeyName },
            idleTimeout: { settings?.idleTimeout ?? AskSettings.defaultIdleTimeout },
            openInHalo: { [weak self] chatID, draft in
                guard let self, let askSession, mainWindowController?.window.attachedSheet == nil,
                    AskOwnerView.acceptQuickAsk(chatID, draft: draft, session: askSession, library: libraryModel)
                else { return false }
                showMainWindow()
                return true
            })
        quickAsk?.dictations = dictations
        quickAsk?.openDictation = { [weak self] id in
            self?.libraryModel.showDictations(selecting: id)
            self?.showMainWindow()
        }
        quickAsk?.openIndexedCitation = { [weak self] kind, replyID, number in
            self?.libraryModel.openIndexedCitation(kind: kind, replyID: replyID, number: number)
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

    /// Voice commands in notes, over the dictation controller and the main model (add-voice-commands D1, D4).
    private func installCommands(
        on wiring: DictationWiring, service: LLMServiceClient, languageModels: LanguageModelCoordinator
    ) {
        let dictation = wiring.controller
        let runner = CommandRunner(
            .init(
                service: service, model: { languageModels.commandModel },
                prepareModel: { try await languageModels.prepareCommandModel() },
                contextTokens: FitEstimator.agentContext,
                // With no main model the command's own "needs a model" panel speaks, not the larger-model one.
                writesAvailable: {
                    languageModels.commandModelID.map { CommandJob.writesAvailable(modelID: $0) } ?? true
                },
                // Asked again of the model the write runs on, once it is ready (round 9 N4).
                writesOn: { CommandJob.writesAvailable(modelID: $0) }))
        let commands = CommandController(
            runner: runner,
            dependencies: .init(
                capture: { [weak self] in
                    NoteCommandTarget.capture(NSApp.keyWindow?.firstResponder, coordinator: self?.notesCoordinator)
                },
                postNotice: { [weak self] title, detail in
                    self?.notices?.postToast(.init(key: CommandController.noticeKey, title: title, detail: detail))
                },
                openModels: { [weak self] in self?.showSettings(tab: "Models") },
                apps: Self.commandApps(wiring),
                postToast: { [weak self] in self?.notices?.postToast($0) },
                retireToast: { [weak self] in self?.notices?.retireToast(key: $0) },
                openTypingGuide: { [weak self] in self?.openTypingGuide() },
                openClipboardSettings: { SystemSettingsPane.openPasteFromOtherApps() }))
        #if HALO_APP_STORE
            commands.observe(workspace: NSWorkspace.shared.notificationCenter, distributed: nil)
        #else
            commands.observe(
                workspace: NSWorkspace.shared.notificationCenter, distributed: DistributedNotificationCenter.default())
        #endif
        dictation.onCommandBegan = { [weak commands] in commands?.began($0) }
        dictation.onCommand = { [weak commands] in commands?.heard($0) }
        dictation.onCommandEnded = { [weak commands] id, _ in commands?.ended(id) }
        self.commands = commands
    }

    /// Commands on text selected in other apps (add-voice-commands slice 2) go through dictation's AX client and
    /// inserter. The store edition has no Accessibility API, so its commands stay in notes.
    private static func commandApps(_ wiring: DictationWiring) -> AppCommandTarget.Access {
        #if HALO_APP_STORE
            return AppCommandTarget.Access()
        #else
            let inserter = wiring.inserter
            return .live(
                accessibility: wiring.accessibility,
                insert: { text, target, borrow, proceed in
                    // Its own task: retiring the command stops the write through `proceed` until the chord, and no
                    // cancel reaches the waits after it (round 2).
                    let result = await Task { @MainActor in
                        await inserter.insert(text, into: target, proceed: proceed, returnsClipboard: borrow)
                    }.value
                    return .init(
                        outcome: result.outcome, restore: result.restore,
                        clipboardNotRestored: result.clipboardNotRestored)
                },
                typingAllowed: { DictationWiring.typingAllowed($0) },
                // Replace, Undo, dictation and Paste Last are jobs on the inserter's one queue (round 2).
                queue: inserter.queue)
        #endif
    }

    /// The guide to the typing permission over System Settings, as Diagnostics opens it (lead decision 1).
    private func openTypingGuide() {
        let guide = commandGuide ?? SettingsGuidePanel(anchorWindow: nil)
        commandGuide = guide
        guard SystemSettingsPane.typing.requestAndOpen() else { return }
        guide.show(pane: .typing, regime: healthMonitor?.report.regime ?? .current)
    }

    /// The one meeting coordinator over the live seams (add-meeting-capture D2, D3, D5, D12, D13): the Me track is a
    /// `.standard` client of the dictation hub, the Others track a process tap, and the call detector, the output
    /// route and the dictation signals feed it. Launch recovery then runs the waiting final passes. Runs once: a
    /// second open report (Try Again racing the launch open) starts nothing again.
    private func startMeetings(_ store: LocalStore, root: URL) async {
        guard meetings == nil, let dictation, let speechClient else { return }
        let hub = dictation.hub
        let controller = dictation.controller
        let dictationSignals = controller.signals(replayingUnsettled: true)
        let dictationSettings = dictation.settings
        let calendar = meetingCalendar
        let route = OutputRouteObserver { [weak self] route in
            Task { @MainActor in self?.meetings?.routeChanged(route) }
        }
        outputRoute = route
        let coordinator = MeetingCoordinator(
            MeetingCoordinator.Dependencies(
                store: store, speech: speechClient, makeMic: { hub.client(role: .standard) },
                makeSystemAudio: { SystemAudioTap(scope: $0) }, probe: SystemAudioTap.Probe(), calendar: calendar,
                settings: meetingSettings, language: { dictationSettings.mainLanguage }, power: SystemPowerAssertion(),
                sleep: SystemSleepNotifier(), freeBytes: { freeSpace(at: root) }, route: { route.route },
                hideState: { controller.hideState }, presentingChord: { nil },
                pasteboard: PasteboardWriter(sourceBundleID: Bundle.main.bundleIdentifier ?? ""), announcer: .live,
                clock: ContinuousClock(), now: Date.init, hostNow: { mach_absolute_time() }, timebase: .live,
                termsAccepted: { TermsAssent(defaults: .standard).acceptsCurrent },
                speakerModelReady: { [weak self] in
                    if case .ready = self?.resourceCoordinator?.readiness[ModelRegistry.speakerSeparation.id] {
                        true
                    } else {
                        false
                    }
                }))
        meetings = coordinator
        // Retry's queue, so a Retry and these passes never run at once.
        let words = MeetingWordTimes { [weak self] audio, language in
            await self?.retry?.wordTimes(audio: audio, language: language)
        }
        let playback = MeetingPlaybackController(words: words)
        meetingPlayback = playback
        await store.setMeetingPlaybackInvalidationHandler { [weak playback] ids in playback?.invalidate(ids) }
        playback.willPlay = { [weak self] in self?.player?.pause() }
        playback.canPlay = { [weak coordinator, weak controller] in
            if case .recording = coordinator?.activity { return false }
            switch controller?.state {
            case .listening, .paused, .finalizing, nil: return false
            case .idle, .inserted, .failed: return true
            }
        }
        player?.prepareToPlay = { [weak coordinator, weak playback] in
            if case .recording = coordinator?.activity { return false }
            playback?.pause()
            return true
        }
        coordinator.willCapture = { [weak self, weak playback] in
            // Before the meeting's microphone opens, so none of the take is in it (add-word-calibration D18).
            self?.wordCalibration?.meetingStarted()
            self?.retrievalBackfill?.captureWillStart()
            self?.semanticLibrary?.captureWillStart()
            playback?.pause()
            self?.player?.pause()
        }
        // The palette's Record Meeting shows the recorded chord once meetings exist.
        applyLibraryInputs()
        coordinator.activate()
        floatingBar?.attach(meetings: coordinator)
        // The notch draws the meeting when it is Halo's surface (add-notch-meetings D4, D6).
        island?.attach(meetings: coordinator)
        // The live captions card hangs under the notch or beside the bar, whichever draws the meeting (D13).
        let captions = MeetingCaptionsController(
            .init(
                coordinator: coordinator,
                place: { [weak self] in
                    guard let self, let bar = floatingBar else { return nil }
                    return MeetingCaptionsController.place(
                        presentation: bar.presentation, meetingOnNotch: bar.meetingOnNotch,
                        metrics: island?.host.snapshot.metrics, bar: bar.shownFrame)
                },
                meeting: { id in try? await store.meeting(id: id) },
                languageSupport: { [weak self] language in
                    MeetingPageModel.languageSupport(language, status: self?.speechStatus)
                }))
        meetingCaptions = captions
        // Option-Command-B is Halo's only while a meeting records, so other apps keep it the rest of the time (D14).
        let mark = MarkMomentShortcut(registration: DictationShortcuts.live.markMomentRegistration) {
            [weak coordinator] in coordinator?.markMoment()
        }
        markMomentShortcut = mark
        coordinator.onCanMark = { [weak mark] in mark?.setRecording($0) }
        floatingBar?.onSync = { [weak captions] in captions?.refresh() }
        libraryModel.host.recordMeeting = { [weak self] stop in self?.recordOrStopMeeting(stop: stop) }
        libraryModel.state.canRecordMeeting = true
        libraryModel.meetingPages = MeetingPageContext(
            store: store, coordinator: coordinator,
            languageSupport: { [weak self] language in
                MeetingPageModel.languageSupport(language, status: self?.speechStatus)
            },
            echoModel: { [weak self] in MeetingModelRows.echo(coordinator: self?.resourceCoordinator) },
            downloadEchoModel: { [weak self] in _ = self?.resourceCoordinator?.install(ModelRegistry.localVqe.id) },
            openMeetingAudio: { [weak self] in self?.showMeetingSetup(.setUp) },
            onChanged: { [weak self] in
                self?.meetingCaptions?.detailsChanged()
                Task { await self?.libraryModel.reload() }
            },
            playback: playback,
            speakerModel: { [weak self] in MeetingModelRows.speakers(coordinator: self?.resourceCoordinator) },
            downloadSpeakerModel: { [weak self] in
                _ = self?.resourceCoordinator?.install(ModelRegistry.speakerSeparation.id)
            },
            summaries: startSummaries(store, coordinator: coordinator))
        coordinator.onOpenMeeting = { [weak self] id in self?.openMeeting(id) }
        // Every meeting notice is a toast (#116, add-notch-meetings D10).
        coordinator.onToast = { [weak self] _, toast in self?.notices?.postToast(toast) ?? false }
        coordinator.onRetireToast = { [weak self] key in self?.notices?.retireToast(key: key) }
        coordinator.onTrashedMeeting = { [weak self] id, changeSet in
            guard let self else { return }
            libraryModel.meetingDeleted(id: id, changeSet: changeSet)
            Task { await self.libraryModel.reload() }
        }
        coordinator.onTermsNeeded = { [weak self] in self?.askForTerms() }
        coordinator.onFirstUse = { [weak self] in self?.showMeetingSetup(.firstUse) }
        coordinator.onOpenSettings = { [weak self] in self?.showSettings(tab: "Meetings") }
        meetingRetention.store = store
        let retention = meetingRetention
        Task { await retention.apply() }
        let detector = CallDetector(linkedEventInProgress: { [meetingSettings] in
            await MainActor.run {
                calendar.linkedEventInProgress(
                    whenCalendarDetectionEnabled: meetingSettings.calendarCallDetectionEnabled)
            }
        })
        callDetector = detector
        let recovery = MeetingRecovery(store: store, postPass: coordinator.postPass) { [weak coordinator] count, id in
            coordinator?.showRecovered(count: count, newestID: id)
        }
        meetingRecovery = recovery
        meetingTasks = [
            Task {
                await detector.start()
                for await activity in detector.activities { coordinator.callActivityChanged(activity) }
            },
            Task {
                for await signal in dictationSignals { coordinator.dictationSignal(signal) }
            },
            Task { [weak self] in
                await recovery.run()
                await self?.libraryModel.reload()
                await self?.libraryModel.meetingPages?.summaries?.summarizer.recover()
            },
        ]
        observeMeetingActivity()
        observeMeetingStatus()
        updateDictationStatus()
    }

    /// Summaries of finished meetings over the one language model service (add-meeting-notes).
    private func startSummaries(_ store: LocalStore, coordinator: MeetingCoordinator) -> MeetingSummaries? {
        guard let languageModels, let llmClient else { return nil }
        let summarizer = MeetingSummarizer(
            .init(
                store: store, service: llmClient, model: { languageModels.summaryModel },
                isRecording: { [weak coordinator] in coordinator?.currentMeetingID != nil }, settings: meetingSettings))
        coordinator.onTranscript = { [weak summarizer] id in Task { await summarizer?.transcriptWritten(id) } }
        summarizer.onWritten = { [weak coordinator] id in coordinator?.summaryWritten(id) }
        return MeetingSummaries(
            summarizer: summarizer,
            editor: MeetingSummaryEditor(
                store: store, undoManager: { [weak self] in self?.libraryModel.undoManager() }),
            machine: {
                .init(
                    model: languageModels.summaryModel, choices: languageModels.summaryChoices,
                    memoryBytes: HardwareMemory.bytes ?? 0,
                    freeBytes: languageModels.freeBytes())
            },
            openModels: { [weak self] in self?.showSettings(tab: "Models") },
            window: { [weak self] in self?.mainWindowController?.window })
    }

    /// The status item's meeting header and items follow the meeting's state, timer and offer (D18).
    private func observeMeetingStatus() {
        guard let meetings else { return }
        withObservationTracking {
            _ = meetings.activity
            _ = meetings.elapsedMilliseconds
            _ = meetings.offer
            _ = meetings.showsLiveCaptions
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateDictationStatus()
                self?.observeMeetingStatus()
            }
        }
    }

    // MARK: Meeting commands (add-meeting-capture D18)

    /// Option-Cmd-R: Stop while a meeting shows as open when the key is pressed, otherwise Record. Decided at the
    /// press, so a meeting that stops on its own a moment later is not followed by a new one (add-notch-meetings D8).
    private func recordMeetingShortcut() {
        guard let meetings else { return }
        recordOrStopMeeting(stop: meetings.activity.isOpen)
    }

    /// Record Meeting or Stop Recording Meeting as the surface showed it: Stop never starts a meeting and Record never
    /// stops one, so a press from a stale surface does nothing (add-notch-meetings D8).
    private func recordOrStopMeeting(stop: Bool) {
        if stop {
            meetingCommand { await $0.stop(reason: .owner) }
        } else {
            meetingCommand { await $0.start(source: .manual) }
        }
    }

    /// The first-use window (a meeting waits for its Continue) or Set Up Meetings… (D14). A first use replaces an
    /// open Set Up window, so the waiting meeting gets its Continue.
    private func showMeetingSetup(_ mode: MeetingAudioStepState.Mode) {
        if let meetingSetup {
            guard mode == .firstUse, meetingSetup.model.mode != .firstUse else { return meetingSetup.show() }
            meetingSetup.window.close()
        }
        let model = MeetingAudioStepModel(
            mode: mode,
            dependencies: MeetingAudioStepModel.Dependencies(
                settings: meetingSettings, probe: SystemAudioTap.Probe(), calendar: meetingCalendar,
                openPane: { $0.open() },
                models: { [weak self] in MeetingModelRows.make(coordinator: self?.resourceCoordinator) },
                download: { [weak self] id in _ = self?.resourceCoordinator?.install(id) }, clock: ContinuousClock(),
                coordinator: meetings))
        let controller = MeetingAudioStepWindowController(model: model)
        controller.onClose = { [weak self, weak controller] in
            if let controller, self?.meetingSetup === controller { self?.meetingSetup = nil }
        }
        meetingSetup = controller
        controller.show()
    }

    /// Open Meeting, Open note and the notices' Open: the main window on that meeting (D16).
    private func openMeeting(_ id: String) {
        meetings?.meetingSeen(id)
        showMainWindow()
        libraryModel.showMeeting(id)
    }

    private func openCurrentMeeting() {
        guard let meetings, let id = meetings.currentMeetingID else { return }
        openMeeting(id)
    }

    /// The one-way meeting commands of the dial, the status menu and the shortcut (add-notch-meetings D8, D9).
    private func meetingCommand(_ command: @escaping @MainActor @Sendable (MeetingCoordinator) async -> Void) {
        guard let meetings else { return }
        Task { await command(meetings) }
    }

    /// The library lists follow a meeting's start, stop and final pass (D16).
    private func observeMeetingActivity() {
        guard let meetings else { return }
        withObservationTracking {
            _ = meetings.activity
            // A Retry or Redo while another meeting records leaves the activity alone; its pass still shows.
            _ = meetings.postPass.running
        } onChange: { [weak self] in
            Task { @MainActor in
                await self?.libraryModel.reload()
                self?.observeMeetingActivity()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A paste still inside its restore window: AppKit has already asked for Halo's promised text during the quit, so
        // put the earlier clipboard back over it, or clear borrowed text, while the clipboard still holds Halo's write
        // (add-voice-commands rounds 3 and 4).
        dictation?.inserter.settlePendingRestore()
        connectedTools?.tools.quit()
        stopRetrievalBackfill()
        meetings?.applicationWillTerminate()
        libraryModel.meetingPages?.summaries?.summarizer.applicationWillTerminate()
    }

    /// The Dictations section's model and how the window and the status item reach it (add-dictation-history D10).
    private func makeDictations(
        wiring: DictationWiring, history: DictationHistory, retry: DictationRetry, player: TranscriptPlayer
    ) {
        let controller = wiring.controller
        let settings = wiring.settings
        let model = DictationsModel(
            retry: retry, player: player, history: history,
            pasteboard: PasteboardWriter(sourceBundleID: Bundle.main.bundleIdentifier ?? ""),
            settings: historySettings,
            environment: DictationsModel.Environment(
                chord: { [weak monitor = healthMonitor] voiceOverRunning in
                    DictationsModel.chordName(
                        key: settings.key, globeFree: monitor?.report.globe.acts != true,
                        controlOption: settings.controlOption, voiceOverRunning: voiceOverRunning)
                },
                lastTranscriptID: { controller.lastTranscript?.sessionID },
                writesTitles: { [settings = titleSettings] in settings.writesTitles },
                replaceLastTranscript: { controller.replaceLastTranscript(id: $0, text: $1) },
                dictationsDeleted: { [weak self] ids in
                    AppDelegate.revokeDeletedDictations(
                        ids, recent: self?.recentDictations, notices: self?.notices, controller: controller)
                    self?.recovery?.dictationsDeleted(ids)
                    self?.updateDictationStatus()
                },
                lastAIEditChanged: { [weak self] in self?.notchTools?.noteAIEdit($0, undone: $1) },
                lastCorrectionChanged: { [weak self] in self?.notchTools?.noteCorrection($0, corrected: $1) },
                openPrivacySettings: { [weak self] in self?.showSettings(tab: "Privacy") },
                openDictationSettings: { [weak self] in self?.showSettings(tab: "Dictation") },
                tryAgain: { [weak self] in
                    guard let self else { return }
                    Task { await self.libraryModel.tryAgain() }
                },
                libraryOutOfSpace: { [weak self] in self?.libraryModel.state.outOfSpace ?? false },
                isCapturing: {
                    switch controller.state {
                    case .listening, .paused, .finalizing: true
                    case .idle, .inserted, .failed: false
                    }
                },
                postLibraryOutcome: { [weak self] in self?.postLibraryOutcome($0) },
                onCopiedIDs: { [weak self] ids in self?.island?.host.setShelfCopied(ids) },
                glossary: { wiring.vocabulary.glossary },
                snippets: { wiring.vocabulary.snippets },
                commonWords: { wiring.commonWords.answers(for: $0, language: $1) },
                learnFromCorrections: { wiring.personalization.learn },
                personalization: { [weak self] in self?.personalizationStore },
                movedToTrash: { [weak self] result, id in self?.libraryModel.dictationsMovedToTrash(result, id: id) }),
            cleanup: wiring.retryCleanup)
        model.start()
        dictations = model
        quickAsk?.dictations = model
        statusItemController?.menu.openRecovered = { [weak self] id in
            guard self?.recovery?.newestRecoveredID == id else { return }
            self?.openDictations(selecting: id)
        }
    }

    /// The one recovered notice of this launch (D4), on whichever surface `NoticeCenter` posts it for.
    private func showRecovered(count: Int, newestID: String) {
        guard recovery?.newestRecoveredID == newestID else { return }
        notices?.recovered(count: count, newestID: newestID)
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
                learned: { [weak self] term, alias, id in
                    self?.showLearned(term: term, alias: alias, changeSetID: id)
                },
                habits: { [weak self] habits, announces in
                    if let notice = self?.styleNotice {
                        notice.publish(habits, announces: announces)
                    } else {
                        dictation.cleanupSettings.habits = habits
                    }
                }))
        personalizationStore = personal
        vocabulary.store = personal
        teachHalo?.store = personal
        settingsWindowController?.reloadLibrary()
        wordCalibration?.libraryOpened()
        libraryModel.state.offersWordCalibration = !libraryDefaults.bool(forKey: Self.calibrationOfferDone)
        Task {
            await personal.rebuild()
            await personal.refreshHabits(announces: false)
            observeBoostingModel()
        }
        if let history { Task { await personal.follow(history.changes()) } }
    }

    /// Set once the person closed Home's offer, saved words or finished a session (add-word-calibration D15).
    private static let calibrationOfferDone = "calibration.homeOfferDone"

    private static func isDictating(_ state: HaloPlatform.DictationState) -> Bool {
        switch state {
        case .listening, .paused, .finalizing: true
        case .idle, .inserted, .failed: false
        }
    }

    private func retireCalibrationOffer() {
        libraryDefaults.set(true, forKey: Self.calibrationOfferDone)
        libraryModel.state.offersWordCalibration = false
    }

    /// Teach Halo Your Words, or Say It for one dictionary word (add-word-calibration D2).
    private func showWordCalibration(word: String? = nil) {
        // A take listens as a dictation does, so it needs the same agreement to the terms.
        guard TermsAssent(defaults: .standard).acceptsCurrent else {
            showMainWindow()
            return presentTermsAssentIfNeeded()
        }
        guard let controller = wordCalibration ?? makeWordCalibration() else { return }
        wordCalibration = controller
        controller.show(word: word)
    }

    private func makeWordCalibration() -> WordCalibrationWindowController? {
        guard let dictation, let speechClient, let healthMonitor else { return nil }
        let controller = dictation.controller
        let settings = dictation.settings
        let vocabulary = dictation.vocabulary
        let commonWords = dictation.commonWords
        let boosting = ModelRegistry.parakeetCtc110m.id
        let window = WordCalibrationWindowController(
            environment: WordCalibrationSession.Environment(
                capture: { [hub = dictation.hub] in InputDevice.current() == nil ? nil : hub.client() },
                transcriber: .live(speechClient),
                block: { [weak self] in
                    WordCalibrationWindowController.block(
                        libraryOpen: self?.personalizationStore != nil, microphone: healthMonitor.report.microphone,
                        route: self?.selfTests?.speechRoute(pin: settings.speechPin).engine,
                        status: self?.selfTests?.speechStatus, dictating: Self.isDictating(controller.state),
                        meeting: self?.meetingIsRecording ?? false)
                },
                language: { settings.mainLanguage },
                preferredEngine: { [weak self] in
                    self?.selfTests?.preferredEngine(pin: settings.speechPin) ?? settings.speechPin
                },
                glossary: { vocabulary.glossary },
                commonWords: WordCalibrationSession.commonWords(commonWords),
                removed: { [weak self] in await self?.personalizationStore?.removedSpellings(term: $0) ?? [] },
                finalText: { transcript in
                    await DictationRetryCleanup.fields(
                        transcript, bundleID: nil, cleanup: dictation.retryCleanup,
                        vocabulary: RetryVocabulary(
                            glossary: vocabulary.glossary, snippets: vocabulary.snippets,
                            commonWords: { commonWords.answers(for: $0, language: $1) })
                    ).cleanedText ?? ""
                },
                save: { [weak self] in
                    guard let store = self?.personalizationStore else { throw StoreError.notOpen }
                    return try await store.teachWords($0, known: $1)
                },
                undo: { [weak self] in await self?.personalizationStore?.undoTeachWords($0, words: $1) ?? false },
                boostingMissing: { [weak self] in
                    guard settings.mainLanguage == .en else { return false }
                    if case .ready = self?.resourceCoordinator?.readiness[boosting] { return false }
                    return true
                },
                fixBlock: { [weak self] block in
                    switch block {
                    case .microphone(denied: false):
                        Task {
                            _ = await PermissionRequests.microphone()
                            healthMonitor.refresh()
                        }
                    case .microphone(denied: true): SystemSettingsPane.microphone.open()
                    case .modelMissing: self?.showSettings(tab: "Models")
                    case .modelLoading, .libraryClosed, .dictating, .meeting: break
                    }
                },
                showDictionary: { [weak self] in self?.showSettings(tab: "Dictionary") },
                completed: { [weak self] in self?.retireCalibrationOffer() },
                log: { [weak self] in self?.personalizationStore?.logTake($0, words: $1) }))
        Task { [weak window] in
            for await signal in controller.signals() {
                if case .keyDown = signal { window?.dictationStarted() }
            }
        }
        return window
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

    /// Learning and Teach Halo use the same ephemeral toast route as dictation outcomes.
    private func showPersonal(_ notice: PersonalNotice) {
        notices?.postPersonal(notice)
    }

    /// A finished dictation's words could not be written to Dictations (QA RES-2). The bar may already have said
    /// "Saved to Dictations", so a toast says it was not, and how to get the words.
    private func showNotSaved(id: String, outOfSpace: Bool) {
        notices?.postToast(Self.notSavedToast(id: id, outOfSpace: outOfSpace))
    }

    static func notSavedToast(id: String, outOfSpace: Bool) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: "dictation.notSaved.\(id)",
            title: outOfSpace ? "Your Mac is out of space. Not saved to Dictations." : "Couldn't save to Dictations.",
            detail: "Use Paste Last Transcript.", tier: .p1, role: .error)
    }

    /// One toast for the models whose files failed their SHA-256 at launch: Repair downloads them again through the
    /// store's repair path; Not Now, or letting it close, leaves them as they are (add-model-self-test D17).
    private func offerRepair(coordinator: ResourceCoordinator) {
        let ids = DamagedModels.ids(readiness: coordinator.readiness)
        damagedAtLaunch = Set(ids)
        let toast = DamagedModels.toast(for: ids, offline: modelEgressSettings.isOffline) { [weak coordinator] in
            guard let coordinator else { return false }
            let damaged = DamagedModels.ids(readiness: coordinator.readiness).filter(ids.contains)
            for id in damaged { coordinator.install(id) }
            return !damaged.isEmpty
        }
        if let toast { notices?.postToast(toast) }
    }

    /// One toast when a selected model fails its check after onboarding; Settings opens Settings › Models. The status
    /// item's attention item stays as the lasting state (add-model-self-test D11).
    private func announceFailedChecks() {
        guard progress.completed, let selfTests else { return }
        let ids = FailedChecks.ids(selected: downloadChoice.attentionOrder, checks: selfTests.checks)
        let toast = FailedChecks.toast(for: ids) { [weak self] in self?.showSettings(tab: "Models") }
        if let toast { notices?.postToast(toast) }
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
        showMainWindow { $0.showDictations(selecting: id) }
    }

    /// Hands the open library to dictation history, then starts the retention sweeps and launch recovery
    /// (add-dictation-history D4, D5). The library list follows the history's changes. Runs once: a second open
    /// report (Try Again racing the launch open) starts nothing again.
    private func startHistory(_ store: LocalStore) {
        guard historyChanges == nil, let history, let retry else { return }
        historyChanges = Task { [weak self] in
            await history.attach(store)
            let changes = await history.changes()
            await Self.consumeHistoryChanges(
                changes, store: store, recent: self?.recentDictations,
                reloadLibrary: { [weak self] in await self?.libraryModel.reload() },
                showRecovered: { [weak self] count, newestID in
                    guard let self, self.recoveredNotice.take() else { return }
                    self.showRecovered(count: count, newestID: newestID)
                },
                showNotSaved: { [weak self] id, diskFull in
                    self?.showNotSaved(id: id, outOfSpace: diskFull || store.isLowOnSpace)
                })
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
        startTitles(store, history: history)
    }

    /// Short titles for settled dictations over the one language model service (add-notes-ai D15, D16).
    private func startTitles(_ store: LocalStore, history: DictationHistory) {
        guard let llmClient, let resourceCoordinator else { return }
        let coordinator = TitleCoordinator(
            .init(
                store: store, service: llmClient, isEnabled: { [settings = titleSettings] in settings.writesTitles },
                isRecording: { [weak self] in
                    switch self?.meetings?.activity {
                    case .recording, .paused: true
                    case .idle, .processing, nil: false
                    }
                },
                isGuardHeld: { resourceCoordinator.isGuardHeld },
                changed: { id in
                    await history.post(id.map { DictationHistoryChange.changed(id: $0) } ?? .reloaded)
                }))
        titles = coordinator
        coordinator.start(history)
    }

    /// Settings › General › Write short titles (add-notes-ai D19). A closed library removes the titles when it opens.
    private func setWritesTitles(_ on: Bool) {
        titleSettings.set(on)
        Task { await titles?.settingChanged() }
    }

    func attachDictationRecovery(_ recovery: DictationRecovery) {
        self.recovery = recovery
        if showedDictationsBeforeRecovery { recovery.markSeen() }
    }

    static func consumeHistoryChanges(
        _ changes: AsyncStream<DictationHistoryChange>, store: any RecentDictationsStore,
        recent: RecentDictationsCache?, reloadLibrary: @escaping @MainActor @Sendable () async -> Void,
        showRecovered: @MainActor (Int, String) -> Void,
        showNotSaved: @MainActor (String, Bool) -> Void = { _, _ in }
    ) async {
        // Reads must not hold up removal events. Each worker keeps at most one pending refresh.
        let (shelfUpdates, shelf) = AsyncStream.makeStream(of: UInt64.self, bufferingPolicy: .bufferingNewest(1))
        let (libraryUpdates, library) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let shelfWorker = Task {
            for await revision in shelfUpdates { await recent?.refresh(revision: revision) }
        }
        let libraryWorker = Task {
            for await _ in libraryUpdates { await reloadLibrary() }
        }
        if let recent { shelf.yield(recent.beginAttachment(store)) }
        for await change in changes {
            if let revision = recent?.record(change) { shelf.yield(revision) }
            switch change {
            case .changed, .removed, .deletedAll, .reloaded: library.yield(())
            case .transcribing: break
            case .recoveredNotice(let count, let newestID): showRecovered(count, newestID)
            case .notSaved(let id, let diskFull): showNotSaved(id, diskFull)
            }
        }
        shelf.finish()
        library.finish()
        if Task.isCancelled {
            shelfWorker.cancel()
            libraryWorker.cancel()
        }
        await shelfWorker.value
        await libraryWorker.value
    }

    static func revokeDeletedDictations(
        _ ids: Set<String>, recent: RecentDictationsCache?, notices: NoticeCenter?,
        controller: DictationController? = nil
    ) {
        // Let the cache identify the last session before clearing it from the controller.
        recent?.evictDeleted(ids)
        let sessions = Set(ids.compactMap(UUID.init(uuidString:)))
        controller?.forgetDictations(sessions)
        notices?.dictationsDeleted(sessions)
    }

    private func postLibraryOutcome(_ outcome: NoticeCatalog.LibraryOutcome) {
        notices?.post(NoticeCatalog.library(outcome))
    }

    private static let chatsTrashedToast = "ask.chats-trashed"

    private func makeLibraryModel() -> LibraryWindowModel {
        var sections = LibrarySectionRegistry.shipping.shipped
        if localStore == nil { sections = LibraryOwnerViews.liveRegistry.shipped }
        if !asksEnabled { sections.subtract([.ask, .memory]) }
        if vaultImports == nil { sections.remove(.sources) }
        let registry = LibrarySectionRegistry(shipped: sections)
        let model = LibraryWindowModel(store: localStore, registry: registry, defaults: libraryDefaults)
        model.observeCalendar()
        model.host = LibraryWindowModel.Host(
            postOutcome: { [weak self] in self?.postLibraryOutcome($0) },
            openSettings: { [weak self] tab in
                if let tab { self?.showSettings(tab: tab) } else { self?.showSettings(nil) }
            },
            showDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            copyLastTranscript: { [weak self] in _ = self?.dictation?.controller.copyLast() },
            newAskChat: { [weak self] in self?.newAskChat(nil) },
            quickAsk: { [weak self] in self?.quickAsk?.summon() },
            stopAllAskReplies: { [weak self] in self?.stopAllAskReplies(nil) },
            askHalo: { [weak self] text in
                guard let self, canAskAboutThis else { return }
                showMainWindow()
                mainWindowController?.askHalo(text)
            },
            remember: { [weak self] in self?.memories?.remember($0) },
            chatRemoved: { [weak self] id in self?.quickAsk?.chatRemoved(id) },
            allChatsTrashed: { [weak self] count, undo in
                self?.notices?.postToast(
                    .init(
                        key: Self.chatsTrashedToast, title: "\(count) \(count == 1 ? "chat" : "chats") moved to Trash",
                        primary: .init("Undo", hint: "Puts the chats back.", perform: undo)))
            },
            allChatsUndone: { [weak self] in self?.notices?.retireToast(key: Self.chatsTrashedToast) },
            dictationsShown: { [weak self] in
                guard let self else { return }
                if let recovery { recovery.markSeen() } else { showedDictationsBeforeRecovery = true }
            },
            storeReopened: { [weak self] in
                guard let self, let store = self.localStore else { return }
                self.notices?.storeOpened(true)
                Task {
                    self.needsLibraryRecovery = false
                    await self.vaultRecovery?.refresh()
                    await self.storeDidOpen(store)
                    self.offerRecoveryOnHome()
                }
            },
            dictationsSelection: { [weak self] range in self?.dictations?.state.within(range).selection },
            eraseDictation: { [weak self] id in _ = await self?.dictations?.erase(id: id) },
            dictationsChanged: { [weak self] in
                guard let history = self?.history else { return }
                Task { await history.post(.reloaded) }
            },
            personalizationChanged: { [weak self] in
                Task { await self?.personalizationStore?.rebuild() }
            },
            teachWords: { [weak self] in self?.showWordCalibration() },
            dismissTeachWords: { [weak self] in self?.retireCalibrationOffer() })
        model.host.postToast = { [weak self] in self?.notices?.postToast($0) }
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
            copyLastTranscriptHint: inputs.copyHint, isLive: inputs.isLive,
            recordMeetingHint: meetings == nil
                ? nil : DictationShortcuts.live.lookup.menuKey(.recordMeeting).map(Self.chordDisplay))
        if meetings == nil, libraryModel.state.canRecordMeeting { libraryModel.state.canRecordMeeting = false }
        let quickAskHint = quickAskChordText()
        if libraryModel.state.quickAskHint != quickAskHint { libraryModel.state.quickAskHint = quickAskHint }
        if let rows = dictations?.libraryInputs {
            libraryModel.setDictationRows(
                fineness: rows.fineness, showFineness: rows.showFineness, rowDates: rows.rowDates)
        }
    }

    private func libraryInputs() -> (
        modelName: String?, keyName: String?, hasLast: Bool, copyHint: String?, isLive: Bool
    ) {
        let modelName = LibraryWindowModel.speechModelName(readiness: resourceCoordinator?.readiness ?? [:])
        var meetingRecording = false
        if case .recording? = meetings?.activity { meetingRecording = true }
        let isLive = LibraryWindowModel.isLive(dictation?.controller.state, meetingRecording: meetingRecording)
        guard let dictation else { return (modelName, DictationKey.fn.displayName, false, nil, isLive) }
        let hint = DictationShortcuts.live.lookup.menuKey(.copyLastTranscript).map(Self.chordDisplay)
        let key = dictation.settings.availableInstructionKey(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        return (modelName, key?.displayName, dictation.controller.lastTranscript != nil, hint, isLive)
    }

    /// The dial's Quick Ask slot (add-ask D22): only while Ask runs and Quick Ask exists, with the chord while
    /// macOS accepted it.
    private var dialQuickAsk: DialInputs.QuickAsk? {
        guard askSession != nil, quickAsk != nil else { return nil }
        return DialInputs.QuickAsk(chord: quickAskChordText())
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
            guard let index = arguments.firstIndex(of: "-HaloSeedStore"), arguments.indices.contains(index + 1)
            else { return }
            // A number adds that many short dictations, to watch background work over a larger library.
            if let count = Int(arguments[index + 1]) {
                for number in 0..<count {
                    _ = try await store.insertDictation(
                        rawText: "halo-seed-marker \(number)", cleanedText: nil, bundleID: nil, createdAt: Date())
                }
                HaloLog.store.notice("store seeded")
                return
            }
            guard arguments[index + 1] == "YES" else { return }
            let id = try await store.insertDictation(
                rawText: "halo-seed-marker", cleanedText: nil, bundleID: nil, createdAt: Date())
            _ = try await store.writeRecording(
                subject: .dictation, subjectID: id, samples: Array(repeating: 0, count: 16_000), createdAt: Date())
            HaloLog.store.notice("store seeded")
        }
    #endif

    /// Waits for Ask's replies (add-ask D57), then for note writes (add-notes-editor D7), before Halo quits. Ask goes
    /// first, so it still sees the quit's Apple event and never stalls a logout on its alert.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // An insertion's clipboard restore runs before the quit questions (add-voice-commands round 3).
        QuitAfterInsertions.reply(
            queue: dictation?.inserter.queue,
            next: { [weak self] answer in
                QuitAfterInsertions.questions(ask: self?.askQuit, notes: self?.noteTermination, answer: answer)
            },
            reply: { sender.reply(toApplicationShouldTerminate: $0) })
    }

    #if DEBUG && HALO_APP_STORE
        /// Only the store probe opens folders; Launch Services grants them to the sandbox as it delivers them.
        func application(_ application: NSApplication, open urls: [URL]) { StoreSandboxProbe.picked = urls.first }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG
            if isGraphRendererSpike { return true }
        #endif
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
            // The G0 runner owns its only editor. Reopening Halo must never create a competing library window.
            if isG0Run { return false }
            if isGraphRendererSpike {
                graphRendererSpikeWindow?.makeKeyAndOrderFront(nil)
                return true
            }
        #endif
        if let onboardingWindowController {
            onboardingWindowController.show()
        } else {
            showMainWindow()
        }
        return true
    }

    /// The onboarding window and its model; Open Halo on Complete closes it and opens the main window (D12).
    private func makeOnboarding(
        monitor: HealthMonitor, installs: OnboardingInstalls, speech: SpeechServiceClient, selfTests: ModelSelfTests,
        dictation: DictationWiring
    ) -> OnboardingWindowController {
        let guide = SettingsGuidePanel(anchorWindow: nil)
        let hub = dictation.hub
        let model = OnboardingModel(
            progress: progress, monitor: monitor,
            effects: .live(openLegal: { [weak self] id in self?.showLegal(id) }), guide: .live(guide),
            makeCapture: { hub.client() }, installs: installs,
            selfTests: selfTests, transcriber: .live(speech), dictation: .live(dictation),
            practiceNote: PracticeNote(), choice: downloadChoice,
            openAtLogin: GeneralSettingsViewState(loginItem: LoginItem.live.status()).openAtLogin)
        let controller = OnboardingWindowController(model: model)
        guide.anchorWindow = controller.window
        model.onComplete = { [weak self] in self?.finishOnboarding() }
        model.onTermsAccepted = { [weak self] in self?.dictation?.termsAcceptanceChanged() }
        model.onShowKeyboardShortcuts = { [weak self] in self?.showKeyboardShortcuts(source: "complete") }
        model.onShortcutsChanged = { [weak self] in self?.shortcutsDidChange() }
        onboardingModel = model
        onboardingWindowController = controller
        return controller
    }

    private func finishOnboarding() {
        // Only a changed checkbox on Complete touches the login item (add-startup-setting D2).
        LoginItem.live.finishSetup(choice: onboardingModel?.openAtLoginChoice)
        onboardingWindowController?.close()
        onboardingWindowController = nil
        onboardingModel = nil
        updateStatusItem()
        // Onboarding progress is stored in UserDefaults, not tracked by the health observation.
        pushNoticeHealth()
        showMainWindow()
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

    /// Help › Keyboard Shortcuts, with Command-/ (add-onboarding-shortcuts D12).
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        showKeyboardShortcuts(source: "help")
    }

    /// The Keyboard Shortcuts window, from Help, the menu bar menu, Settings › Dictation or Complete. A test host has
    /// no dictation settings, so it shows nothing.
    func showKeyboardShortcuts(source: String) {
        guard let controller = shortcutSheetController ?? makeShortcutSheet() else { return }
        shortcutSheetController = controller
        HaloLog.ui.notice("shortcut sheet open source=\(source, privacy: .public)")
        controller.show()
    }

    private func makeShortcutSheet() -> ShortcutSheetWindowController? {
        guard dictation != nil else { return nil }
        return ShortcutSheetWindowController(
            makeSheet: { [weak self] in self?.shortcutSheet() ?? Self.emptySheet },
            showSettings: { [weak self] tab in self?.showSettings(tab: tab) })
    }

    /// The one shortcut sheet (D10) for the live settings, the Globe key's action and the recorded shortcuts.
    private func shortcutSheet() -> ShortcutSheet? {
        guard let dictation else { return nil }
        let globe = healthMonitor?.report.globe ?? .doNothing
        return ShortcutSheetInputs.make(
            settings: dictation.settings, globeActs: globe.acts, lookup: DictationShortcuts.live.lookup,
            registry: .shipping, voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled,
            quickAskRegistered: quickAskShortcut?.isRegistered == true)
    }

    private static let emptySheet = ShortcutSheet(dictation: [], window: [], menuSubtitle: "")

    /// A recorder in Settings or on the Shortcuts step saved a chord. Recorded chords are not observable, so the
    /// status menu, the library's hints and the open Keyboard Shortcuts window are rebuilt here (D12).
    func shortcutsDidChange() {
        updateDictationStatus()
        applyLibraryInputs()
        island?.shortcutsChanged()
        settingsWindowController?.shortcutsChanged()
        shortcutSheetController?.shortcutsDidChange()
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
        let history = historySettingsModel
        return makeSettingsWindow(
            SettingsWindowController.Sources(
                settings: dictation.settings,
                cleanup: dictation.cleanupSettings,
                personalization: dictation.personalization,
                personalStore: { [weak self] in self?.personalizationStore },
                teachWords: { [weak self] in self?.showWordCalibration(word: $0) },
                postPaneOutcome: { [weak self] in self?.notices?.post($0.notice) },
                postTrashNotice: { [weak self] key, title, undo in
                    self?.notices?.postToast(
                        .init(
                            key: key, title: title, detail: "Halo erases them in 30 days.",
                            primary: .init("Undo", hint: "Puts them back.", perform: undo)))
                },
                retireTrashNotice: { [weak self] key in self?.notices?.retireToast(key: key) },
                reloadLibrary: { [weak self] in Task { await self?.libraryModel.reload() } },
                commonWords: dictation.commonWords,
                history: historySettingsModel,
                notes: notesSettings,
                recovery: vaultRecovery,
                verifyRecovery: { [weak self] in
                    guard let self else { return }
                    Task { await self.verifyVaultRecovery(in: self.settingsWindowController?.window) }
                },
                exportVault: { [weak self] kind in
                    self?.showVaultExport(kind, in: self?.settingsWindowController?.window)
                },
                templates: { [weak self] in
                    guard let store = self?.notesCoordinator?.store, let rows = try? await store.templates() else {
                        return []
                    }
                    return rows.map { NotesSettingsViewState.Template(id: $0.id, title: $0.title) }
                },
                openTodayRecorder: { AnyView(InAppShortcuts.recorder(.openToday)) },
                network: modelEgressSettings,
                updates: updates,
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
                speech: { speech.latest.value },
                fetchSpeech: { [weak self] in
                    await Self.refreshSpeechStatus(speech, checking: self?.selfTests?.isChecking ?? false)
                },
                readSpeech: { try? await speech.status() },
                ultraDownloading: {
                    switch coordinator?.readiness[ultra] {
                    case .downloading, .verifying: true
                    default: false
                    }
                },
                termsAccepted: { TermsAssent(defaults: .standard).acceptsCurrent },
                makeCapture: { hub.client() },
                loginItem: .live,
                recorder: { [weak self] shortcut in
                    guard let action = ShortcutAction(rawValue: shortcut.rawValue) else { return AnyView(EmptyView()) }
                    return AnyView(
                        InAppShortcuts.recorder(action) { self?.shortcutsDidChange() })
                },
                shortcuts: { DictationShortcuts.live.lookup },
                openPane: { $0.requestAndOpen() },
                requestMicrophone: { _ = await PermissionRequests.microphone() },
                showDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
                downloadModels: { [weak self] in
                    guard let self else { return }
                    // The open onboarding model also clears a removed model that is checked and arms its engine poll.
                    // After Open Halo only the installs object remains.
                    if let onboardingModel {
                        onboardingModel.downloadModels(downloadChoice.installOrder)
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
                        onboardingInstalls?.unskip(id)
                        _ = coordinator?.redownload(id)
                        return
                    }
                    onboardingInstalls?.download([id], resumesChecklist: false)
                },
                removeModels: { [weak self] ids in self?.onboardingInstalls?.remove(ids) },
                downloadChoice: downloadChoice,
                coordinator: coordinator,
                selfTests: selfTests,
                languageModels: languageModels,
                addedModels: addedModels,
                addModel: addModelSession,
                semanticLibrary: semanticLibrary,
                onboardingInstalls: onboardingInstalls,
                resetOnboarding: { [weak self] in self?.rerunSetup() },
                resetSettings: { [weak self, notes = notesSettings] in
                    self?.resetAskSettings()
                    let titles = self?.titleSettings
                    Task {
                        await Self.resetSettings(
                            dictation: dictation.settings, cleanup: dictation.cleanupSettings,
                            personalization: dictation.personalization, history: history,
                            player: self?.player, shortcuts: { DictationShortcuts.live.resetToDefaults() },
                            notes: notes, meetingPlayback: self?.meetingPlayback, titles: titles)
                        await self?.titles?.settingChanged()
                        self?.settingsDidReset(history: history)
                    }
                },
                copyReport: { [weak self] in self?.diagnosticsController()?.copyReportToPasteboard() },
                openLegal: { [weak self] id in self?.showLegal(id) },
                openBrowser: { NSWorkspace.shared.open($0) },
                apps: .live,
                lowPower: LowPowerState(),
                calendar: makeCalendarSection(),
                meetings: SettingsWindowController.MeetingsSources(
                    settings: meetingSettings, retention: meetingRetention,
                    calendarAccess: { CalendarAccess.current() },
                    requestCalendar: { [weak self] in _ = await self?.meetingCalendar.requestAccess() },
                    setUp: { [weak self] in self?.showMeetingSetup(.setUp) },
                    recorder: { [weak self] in
                        AnyView(
                            InAppShortcuts.recorder(.recordMeeting) { [weak self] in
                                self?.updateDictationStatus()
                                self?.applyLibraryInputs()
                            })
                    },
                    markRecorder: { [weak self] in
                        AnyView(
                            InAppShortcuts.recorder(.markMoment) { [weak self] in
                                self?.updateDictationStatus()
                                self?.island?.shortcutsChanged()
                            })
                    },
                    models: { [weak self] in MeetingModelRows.make(coordinator: self?.resourceCoordinator) },
                    download: { [weak self] id in _ = self?.resourceCoordinator?.install(id) },
                    summaryNote: { [weak self] in
                        self?.languageModels.flatMap {
                            MeetingSummaryMapping.settingsNote(model: $0.summaryModel, choices: $0.summaryChoices)
                        }
                    }),
                showKeyboardShortcuts: { [weak self] in self?.showKeyboardShortcuts(source: "settings") },
                titles: SettingsWindowController.TitlesSection(
                    settings: titleSettings,
                    hasModel: { [weak self] in self?.languageModels?.installedIDs.isEmpty == false },
                    set: { [weak self] on in self?.setWritesTitles(on) },
                    openModels: { [weak self] in self?.showSettings(tab: "Models") }),
                styleNotice: { [weak self] in self?.styleNotice }))
    }

    /// Reset Settings for Ask: the Quick Ask timeout, Keep chats, the model and web search. Chats stay.
    func resetAskSettings() {
        askSettings?.reset()
        askWebProviderSettings?.reset()
        if let connectedTools { Task { await connectedTools.tools.reset() } }
        _ = languageModels?.chooseAskModel(nil)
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
            lookup: { [weak askSession] in askSession?.quickAskLookup ?? .fixed() },
            deleteAll: { [libraryModel] erase, undoManager in
                try await libraryModel.deleteAllChats(erase: erase, undoManager: undoManager)
            },
            chatsExpired: { [libraryModel] in await libraryModel.chatsExpired($0) })
        askSources.webSearch = askWebProviderSettings
        askSources.connectedTools = connectedTools?.tools
        sources.ask = askSources
        return SettingsWindowController(sources: sources)
    }

    /// After Reset Settings put the recorded chords back: every surface that shows a chord refreshes, the open Keyboard
    /// Shortcuts window included, since a reset changes chords without a recorder's `onChange`. A reset that would
    /// delete dictations waits for its question, and one that cannot count them says so; Privacy shows both.
    func settingsDidReset(history: HistorySettingsModel) {
        shortcutsDidChange()
        if history.state.confirmation != nil || history.state.needsLibrary { showSettings(tab: "Privacy") }
    }

    /// Settings › Reset Settings: the dictation, shortcut, cleanup (add-dictation-cleanup D10), learning,
    /// notes (add-notes-editor D21) and dictation history defaults. History goes through its Settings model, so a reset that would delete dictations
    /// states how many and asks first (add-dictation-history D5). The dictionary and snippets are library data, not
    /// settings, and stay (add-personalization D16). The remembered playback speeds go back to 1× (add-transcript-player
    /// D2), and Write short titles goes back to its default (add-item-titles). Always-on's choices stay as they are,
    /// since a reset could lengthen what it keeps (add-always-on D4).
    static func resetSettings(
        dictation: DictationSettings, cleanup: CleanupSettings, personalization: PersonalizationSettings,
        history: HistorySettingsModel, player: TranscriptPlayer?,
        shortcuts: @MainActor () -> Void, notes: NotesSettings? = nil,
        meetingPlayback: MeetingPlaybackController? = nil, titles: TitleSettings? = nil
    ) async {
        titles?.reset()
        player?.resetSpeeds()
        meetingPlayback?.resetSpeed()
        dictation.resetDictation()
        shortcuts()
        cleanup.resetCleanup()
        personalization.reset()
        notes?.reset()
        await history.reset()
    }

    private func diagnosticsController() -> DiagnosticsWindowController? {
        guard let healthMonitor else { return nil }
        let controller =
            diagnosticsWindowController
            ?? DiagnosticsWindowController(
                monitor: healthMonitor, coordinator: resourceCoordinator, speech: speechClient,
                selfTests: selfTests, dictation: dictation)
        diagnosticsWindowController = controller
        return controller
    }

    private func rerunSetup() {
        if let onboardingModel {
            onboardingModel.restartAtWelcome()
            pushNoticeHealth()
            onboardingWindowController?.show()
            return
        }
        progress.completed = false
        progress.skipped = []
        progress.step = .welcome
        pushNoticeHealth()
        guard let healthMonitor, let onboardingInstalls, let speechClient, let selfTests, let dictation else { return }
        makeOnboarding(
            monitor: healthMonitor, installs: onboardingInstalls, speech: speechClient, selfTests: selfTests,
            dictation: dictation
        ).show()
    }

    /// A missing or older terms record asks for Agree before dictation can start. Quit leaves Halo without recording.
    private func presentTermsAssentIfNeeded() {
        guard termsSheet == nil, TermsAssent(defaults: .standard).needsAcceptance else { return }
        let parent = onboardingWindowController?.window ?? mainWindowController?.window
        guard let parent else { return }
        termsSheet = TermsAssentPresenter.present(
            on: parent,
            openTerms: { [weak self] in self?.showLegal("terms") },
            openPrivacy: { [weak self] in self?.showLegal("privacy") },
            agree: { [weak self] in self?.agreeToTerms() },
            quit: { NSApp.terminate(nil) })
    }

    /// A meeting was started before the Terms were accepted: setup comes forward, or Agree over the main window.
    private func askForTerms() {
        if let onboardingWindowController { onboardingWindowController.show() } else { showMainWindow() }
        presentTermsAssentIfNeeded()
    }

    /// Records the bundled terms version and date, then starts the hotkey listener if listening is allowed.
    private func agreeToTerms() {
        TermsAssent(defaults: .standard).record(in: .standard, at: Date())
        if let termsSheet, let parent = termsSheet.sheetParent {
            parent.endSheet(termsSheet)
        }
        termsSheet = nil
        dictation?.termsAcceptanceChanged()
        onboardingModel?.termsAcceptanceChanged()
    }

    func showLegal(_ id: String) {
        guard let document = LegalWindowController.Document(rawValue: id) else { return }
        LegalWindowController.shared.show(document)
    }

    @objc func showAbout(_ sender: Any?) {
        showSettings(tab: "About")
    }

    /// Check for Updates… (Distribution with feed settings only): asks the first-contact question if it is open.
    @objc func checkForUpdates(_ sender: Any?) {
        updates.checkNow()
    }

    @objc func showPrivacyPolicy(_ sender: Any?) {
        showLegal("privacy")
    }

    @objc func showTerms(_ sender: Any?) {
        showLegal("terms")
    }

    /// Help › Acknowledgements: Settings › About, scrolled to its Acknowledgements section.
    @objc func showAcknowledgements(_ sender: Any?) {
        settingsController()?.showAcknowledgements()
    }

    private func showSettings(tab: String, selectingModel: ModelSpec.ID? = nil) {
        settingsController()?.show(tab: tab, selectingModel: selectingModel)
    }

    /// The one Settings window's controller, made on first use; nil in a test host, which has no health monitor and
    /// no dictation.
    private func settingsController() -> SettingsWindowController? {
        guard let healthMonitor, let dictation, let speechClient else { return nil }
        let controller =
            settingsWindowController ?? makeSettings(monitor: healthMonitor, dictation: dictation, speech: speechClient)
        settingsWindowController = controller
        return controller
    }

    /// Checks health as the status item menu opens, so a grant revoked in System Settings shows at once (D11).
    private func updateStatusItem() {
        guard let healthMonitor else { return }
        healthMonitor.refresh()
        let other = needsAttention(
            report: healthMonitor.report, readiness: resourceCoordinator?.readiness ?? [:],
            skipped: progress.skipped, downloadConsent: progress.downloadConsent,
            selectedModelIDs: downloadChoice.attentionOrder, listener: dictation?.controller.listener ?? .off)
        let failed = Set(selfTests?.checks.filter { $0.value.isFailed }.map(\.key) ?? [])
        let attention = needsAttention(
            report: healthMonitor.report, readiness: resourceCoordinator?.readiness ?? [:],
            skipped: progress.skipped, downloadConsent: progress.downloadConsent,
            selectedModelIDs: downloadChoice.attentionOrder, listener: dictation?.controller.listener ?? .off,
            failedChecks: failed)
        attentionOpensModels = attention && !other
        statusItemController?.update(attention: attention, onboardingComplete: progress.completed)
        updateDictationStatus()
    }

    /// The status item's dictation menu commands, and its button and items following the controller (add-dictation
    /// D11).
    private func attachDictation(_ wiring: DictationWiring) {
        let controller = wiring.controller
        controller.onBackgroundWorkSignal = { [gate = notesGate] in gate.receive($0) }
        controller.onBackgroundInputDrained = { [gate = notesGate] in gate.inputDrained() }
        wiring.openToday = { [weak self] in self?.openToday() }
        let settings = wiring.settings
        let teach = makeTeachHalo(wiring)
        let actions = StatusItemController.Actions(
            start: { controller.startFromMenu() }, stop: { controller.stop() },
            togglePause: { controller.togglePause() }, pasteLast: { controller.pasteLast() },
            copyLast: { [weak self] in
                let accepted = controller.copyLast()
                if accepted, let session = controller.lastTranscript?.sessionID {
                    self?.island?.host.noteAcceptedCopy(session: session)
                }
                return accepted
            },
            pasteLastAsSpoken: { controller.pasteLast(asSpoken: true) },
            copyLastAsSpoken: { [weak self] in
                let accepted = controller.copyLast(asSpoken: true)
                if accepted, let session = controller.lastTranscript?.sessionID {
                    self?.island?.host.noteAcceptedCopy(session: session)
                }
                return accepted
            },
            insertNow: { controller.stop() },
            cancelDictation: { controller.cancelFromMenu() },
            teachHalo: { Self.teach(teach, unless: controller) },
            canTeach: { TeachHaloWiring.canTeach(FrontmostApp.current()) },
            openMeeting: { [weak self] in self?.openCurrentMeeting() },
            startMeeting: { [weak self] in self?.meetingCommand { await $0.start(source: .manual) } },
            stopMeeting: { [weak self] in
                // Just after a sleep stop the dial can still show Stop with no live meeting: nothing to stop.
                guard let self, let meetings, meetings.currentMeetingID != nil else { return false }
                meetingCommand { await $0.stop(reason: .owner) }
                return true
            },
            pauseMeeting: { [weak self] in self?.meetingCommand { await $0.pause() } },
            resumeMeeting: { [weak self] in self?.meetingCommand { await $0.resume() } },
            recordOfferedCall: { [weak self] pid, appName in
                self?.meetingCommand { await $0.recordOffer(pid: pid, appName: appName) }
            },
            showCaptions: { [weak self] on in self?.meetings?.showsLiveCaptions = on },
            markMoment: { [weak self] in self?.meetings?.markMoment() })
        statusItemController?.attach(actions, shortcuts: DictationShortcuts.live.lookup)
        let keeps: @MainActor () -> Bool = { [weak self] in self?.history?.isKeeping ?? false }
        let tools = makeNotchTools(wiring, actions: actions, keeps: keeps)
        notchTools = tools
        let notices = makeNotices(wiring)
        self.notices = notices
        let bar = FloatingBarController(
            dictation: controller, notices: notices,
            pauseShortcut: { IslandLiveLink.chord(DictationShortcuts.live.lookup.menuKey(.pauseDictation)) })
        let today = TodayDictation(
            settings: notesSettings, coordinator: { [weak self] in self?.notesCoordinator }, keepsDictations: keeps)
        self.today = today
        floatingBar = bar
        notices.bar = bar
        notices.toast = notificationToasts
        notices.status = statusItemController
        // The Language menus, once a choice can say what it changed (add-writing-styles-and-languages D7).
        let languages = LanguageSwitch(
            LanguageSwitch.Dependencies(
                settings: settings, front: { [weak wiring] in wiring?.dictationApp },
                ownBundleID: Bundle.main.bundleIdentifier, dictating: { Self.isDictating(controller.state) },
                post: { [weak notices] toast in _ = notices?.postToast(toast) },
                openLanguages: { [weak self] in
                    self?.settingsController()?.showDictation(section: DictationSettingsViewState.languageSectionID)
                }))
        tools.languageSwitch = languages
        wiring.switchLanguage = { languages.next() }
        styleNotice = StyleNotice(
            StyleNotice.Dependencies(
                cleanup: wiring.cleanupSettings, store: { [weak self] in self?.personalizationStore },
                post: { [weak notices] toast in _ = notices?.postToast(toast) },
                retire: { [weak notices] in notices?.retireToast(key: $0) },
                show: { [weak self] kind in
                    self?.settingsController()?.showDictation(section: WritingStyleRowsState.sectionID, style: kind)
                }))
        // Writing says why after a macOS update while the usual engine recompiles (add-model-self-test D16).
        let gettingReady: @MainActor () -> Bool = { [weak self] in
            self?.selfTests?.gettingReadyAfterUpdate(pin: settings.speechPin) ?? false
        }
        bar.gettingReady = gettingReady
        let status = statusItemController
        let island = IslandLiveLink(
            IslandLiveLink.Sources(
                controller: controller, settings: settings, bar: bar, status: status,
                speech: { [weak self] in self?.speechStatus }, keepsDictations: keeps,
                shortcuts: DictationShortcuts.live.lookup,
                perform: { action in tools.perform(action) }, notices: notices,
                openRow: { [weak self] id in self?.openDictations(selecting: id) },
                copyRow: { [weak self] id, isEligible in
                    Task { await self?.dictations?.copyFromShelf(id: id, isEligible: isEligible) }
                },
                readiness: { [weak self] in self?.resourceCoordinator?.readiness ?? [:] },
                hasRetryAudio: { [weak self] session in await self?.history?.hasRetryAudio(session: session) ?? false },
                hasCommittedTranscript: { [weak self] session in
                    await self?.history?.hasCommittedTranscript(session: session) ?? false
                },
                saveResult: { [weak self] session in
                    await self?.history?.saveResult(session: session) ?? .failed(reported: false)
                },
                showNotSaved: { [weak self] session in
                    guard let self else { return }
                    showNotSaved(id: DictationHistory.key(session), outOfSpace: localStore?.isLowOnSpace ?? false)
                },
                quickAsk: { [weak self] in self?.dialQuickAsk },
                gettingReady: gettingReady,
                savesToToday: { today.destinations().contains(.today) }
            ))
        controller.onRecordMeeting = { [weak self] in self?.recordMeetingShortcut() }
        self.island = island
        today.destinationsChanged = { [weak island] in island?.noFieldDestinationsChanged() }
        tools.host = island.host
        // Quick Ask in the dial (add-ask D22): the slot shows only while Ask runs and Quick Ask exists.
        tools.openQuickAsk = { [weak self] in self?.quickAsk?.summon() }
        let recent = RecentDictationsCache(lastSession: { controller.lastTranscript?.sessionID })
        recent.onRows = { [weak island] rows in island?.host.setShelf(rows) }
        recent.onLastDeleted = { [weak island] session in island?.host.lastDictationDeleted(session) }
        recentDictations = recent
        installNotchShortcuts(controller: controller, island: island, tools: tools)
        attachStatusTools(wiring, island: island, tools: tools)
        askRing.openChats = { [weak self] in self?.performLibrary(.section(.ask)) }
        askRing.attach(island.host)
        bar.start()
        island.start()
        // A no-field dictation goes into Today after its published outcome (D17).
        Task {
            await today.follow(controller.signals()) { id in
                controller.lastTranscript?.sessionID == id ? controller.lastTranscript?.text : nil
            }
        }
        observeDictation()
        observeNoticeHealth()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak notices] _ in
            MainActor.assumeIsolated { notices?.wake() }
        }
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in
                self?.shortcutsDidChange()
            }
        }
    }

    /// The notch's four shortcuts (improve-notch-island D20), each running its status menu item's action.
    private func installNotchShortcuts(controller: DictationController, island: IslandLiveLink, tools: NotchTools) {
        let shortcuts = DictationShortcuts.live
        shortcuts.handlers.showHaloControls = { [weak island] in island?.host.showControls() }
        shortcuts.handlers.hideWhilePresenting = {
            controller.setHideState(controller.hideState == .hiddenWhilePresenting ? .shown : .hiddenWhilePresenting)
        }
        shortcuts.handlers.undoAIEdit = { [weak tools] in tools?.undoAIEditFromShortcut() }
        shortcuts.handlers.openDictations = { [weak self] in self?.openDictations(selecting: nil) }
    }

    /// The status menu's share of the notch's tools (improve-notch-island D21): the same submenus, toggles and
    /// actions as More and the dial, so each row reads and does the same thing in both places.
    private func attachStatusTools(_ wiring: DictationWiring, island: IslandLiveLink, tools: NotchTools) {
        let controller = wiring.controller
        let cleanup = wiring.cleanupSettings
        let host = island.host
        statusItemController?.attach(
            tools: StatusItemController.Tools(
                microphone: { tools.microphoneMenuForDial() },
                language: { tools.languageMenu() },
                listeningMode: { tools.listeningMenu() },
                cleanUp: { cleanup.enabled },
                toggleCleanUp: { cleanup.enabled.toggle() },
                aiEdit: { tools.aiEditCommand },
                toggleAIEdit: tools.requestAIEdit,
                openDictations: { [weak self] in self?.openDictations(selecting: nil) },
                showControlsAvailable: { host.environment.notchShowsCapture },
                showControls: { host.showControls() },
                hideState: { controller.hideState },
                setHideState: { controller.setHideState($0) }))
    }

    /// The dial's controls and menus over the status item's actions (improve-notch-island D12, D13).
    private func makeNotchTools(
        _ wiring: DictationWiring, actions: StatusItemController.Actions, keeps: @escaping @MainActor () -> Bool
    ) -> NotchTools {
        let controller = wiring.controller
        let tools = NotchTools(
            NotchTools.Dependencies(
                actions: actions, settings: wiring.settings, cleanup: wiring.cleanupSettings,
                lastTranscript: { controller.lastTranscript }, historyOn: keeps,
                capturing: { IslandHost.capturing(controller.state) }, hideState: { controller.hideState },
                setHideState: { controller.setHideState($0) },
                toggleAIEdit: { [weak self] id in await self?.dictations?.toggleAIEdit(id: id) },
                openDictations: { [weak self] id in self?.openDictations(selecting: id) },
                openHalo: { [weak self] in self?.showMainWindow() },
                openSettings: { [weak self] in self?.showSettings(nil) },
                devices: { InputDevice.all() },
                statusItemHidden: { StatusItemPlacement.current.hidden },
                statusMenu: { [weak self] in self?.statusItemController?.preparedMenu() },
                shortcuts: { DictationShortcuts.live.lookup }))
        return tools
    }

    /// The microphone menu (D12) at the pointer, for B2's Choose a microphone.
    private func showMicrophoneMenu() {
        guard let dictation else { return }
        MicrophoneMenu(
            settings: dictation.settings, devices: InputDevice.all(),
            capturing: IslandHost.capturing(dictation.controller.state)
        ).popUp(at: NSEvent.mouseLocation)
    }

    /// `NoticeCenter` with every notice action's effect (improve-notch-island D16, task 9.2). Only Open Models, Open
    /// in Dictations and Open Dictations activate Halo; Open Privacy & Security brings System Settings forward.
    private func makeNotices(_ wiring: DictationWiring) -> NoticeCenter {
        let controller = wiring.controller
        var effects = NoticeCenter.Effects()
        effects.openPane = { $0.requestAndOpen() }
        effects.openModels = { [weak self] in self?.showSettings(tab: "Models") }
        effects.openDictations = { [weak self] id in self?.openDictations(selecting: id) }
        effects.openToday = { [weak self] in self?.openDictatedToday() }
        effects.openMainWindow = { [weak self] in self?.showMainWindow() }
        effects.restartSpeech = { [weak self] in self?.restartSpeech() }
        effects.downloadModel = { [weak self] id in self?.resourceCoordinator?.install(id) }
        effects.quitAndReopen = { Relaunch.quitAndReopen() }
        effects.chooseMicrophone = { [weak self] in self?.showMicrophoneMenu() }
        effects.pasteLast = { session in
            guard controller.lastTranscript?.sessionID == session else { return }
            controller.pasteLast()
        }
        effects.showHalo = { controller.setHideState(.shown) }
        effects.retry = { [weak self] session in await self?.retryInPlace(session) }
        effects.canFinishRetry = { controller.canFinishRetry(sessionID: $0) }
        effects.adopt = { [weak self] result in
            guard controller.adoptRetriedTranscript(result.words) else { return false }
            self?.island?.adoptRetryHallmark(result)
            return true
        }
        effects.frontmostApp = {
            guard let app = NSWorkspace.shared.frontmostApplication,
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return nil }
            return app.localizedName
        }
        var deps = NoticeCenter.Dependencies()
        // Through the dictation announcer, so a notice spoken just before a key-down is interrupted (D18).
        deps.announce = { announcement in
            controller.announcer.post(
                .init(announcement.text, priority: announcement.priority == .high ? .high : .medium))
        }
        deps.shownByHaloWindow = { [weak self] in self?.noticeKeysShownByWindows() ?? [] }
        deps.liveModelReadiness = { [weak self] id in self?.resourceCoordinator?.readiness[id] }
        // T1 names the bound Show Halo Controls chord; it waits while that shortcut is unbound (D16).
        deps.tipChord = { IslandLiveLink.chord(DictationShortcuts.live.lookup.menuKey(.showHaloControls)) }
        deps.effects = effects
        return NoticeCenter(deps)
    }

    /// D10's in-place Retry: the history pass on the failed dictation, without activating Halo; the retried words
    /// as the last transcript on success.
    private func retryInPlace(_ session: UUID) async -> NoticeCenter.RetryResult? {
        guard let dictations, let record = await dictations.retryInPlace(id: DictationHistory.key(session)) else {
            return nil
        }
        return NoticeCenter.RetryResult(committed: record, session: session)
    }

    /// B5's Try again: asks the speech service to start and load its models again.
    private func restartSpeech() {
        guard let speechClient else { return }
        Task { _ = try? await speechClient.prepare() }
    }

    /// The notice keys a visible Halo window already shows (D16): the model ledger and the library's state.
    private func noticeKeysShownByWindows() -> Set<String> {
        var keys: Set<String> = []
        let models = Set(ModelRegistry.all.map { NoticeCatalog.modelKey($0.id) } + [NoticeCatalog.m6(count: 2).key])
        let onboarding = NSApp.windows.contains {
            $0.identifier == OnboardingWindowController.identifier && $0.isVisible
        }
        if onboarding || settingsWindowController?.showsTab("Models") == true {
            keys.formUnion(models)
            // Their rows show the damage and the failed check too (add-model-self-test D11, D17).
            keys.formUnion(
                [DamagedModels.toastKey, FailedChecks.toastKey].map { NoticeCatalog.featureKeyPrefix + $0 })
        }
        keys.formUnion(
            DamagedModels.quietNoticeKeys(
                readiness: resourceCoordinator?.readiness ?? [:], atLaunch: damagedAtLaunch))
        if let window = mainWindowController?.window, window.isVisible,
            libraryModel.state.destination == .section(.dictations)
        {
            keys.insert(NoticeCatalog.h5().key)
        }
        return keys
    }

    /// Health and readiness changes become H1 to H4 and M2 to M6 (D16); H rows only once onboarding is complete and
    /// "Halo Needs Attention" would show.
    private func observeNoticeHealth() {
        withObservationTracking {
            pushNoticeHealth()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeNoticeHealth() }
        }
    }

    private func pushNoticeHealth() {
        guard let healthMonitor, let notices, let dictation else { return }
        let report = healthMonitor.report
        let readiness = resourceCoordinator?.readiness ?? [:]
        let attention =
            progress.completed
            && needsAttention(
                report: report, readiness: readiness, skipped: progress.skipped,
                downloadConsent: progress.downloadConsent, selectedModelIDs: downloadChoice.attentionOrder)
        notices.health(
            NoticeMapping.Health(report: report, listener: dictation.controller.listener, skipped: progress.skipped),
            needsAttention: attention)
        if let damaged = damagedAtLaunch, !damaged.isEmpty {
            let still = damaged.filter { DamagedModels.isDamaged(readiness[$0]) }
            damagedAtLaunch = still
            if still.isEmpty { notices.retireToast(key: DamagedModels.toastKey) }
        }
        notices.readiness(readiness)
        island?.downloadReadinessChanged(readiness)
    }

    /// Teach Halo over the live AX client, the shortcut's action and the Add to Halo Dictionary Service (D13).
    private func makeTeachHalo(_ wiring: DictationWiring) -> TeachHaloWiring {
        let controller = wiring.controller
        let settings = wiring.settings
        let teach = TeachHaloWiring(
            environment: TeachHaloWiring.live(
                accessibility: wiring.accessibility, spelling: wiring.commonWords, language: { settings.mainLanguage },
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
        let key = dictation.settings.availableInstructionKey(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        statusItemController?.menu.chord = key?.displayName
        statusItemController?.menu.subtitle = shortcutSheet()?.menuSubtitle
        let controller = dictation.controller
        statusItemController?.update(
            dictation: StatusItemController.Dictation(
                state: controller.state, isCommand: controller.isCommand, transcript: controller.lastTranscript,
                engine: selfTests?.speechRoute(pin: dictation.settings.speechPin).engine,
                recoveredID: recovery?.hasUnseenRecovered == true ? recovery?.newestRecoveredID : nil),
            meeting: meetings.map {
                StatusItemController.Meeting(
                    activity: $0.activity, elapsedMilliseconds: $0.elapsedMilliseconds, offerAppName: $0.offer?.name,
                    offerPID: $0.offer?.pid, captionsOn: $0.showsLiveCaptions)
            })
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
        Task { _ = try? await speech.prepare() }
    }

    static func isReady(_ readiness: ModelReadiness?) -> Bool {
        if case .ready = readiness { true } else { false }
    }

    /// Only a change to ready after the first observation asks the service to prepare; a model already ready at
    /// launch (`wasReady` nil) and a ready that stays ready do not.
    static func cleanupModelBecameReady(wasReady: Bool?, isReady: Bool) -> Bool {
        isReady && wasReady == false
    }

    /// `prepare` starts a load not running yet, and starts a failed one again. While a model check waits for its
    /// engine, only the check may do that, so Settings and the status menu read `status` instead and a failed load
    /// stays visible to the check (add-model-self-test D2 step 2).
    static func refreshSpeechStatus(
        _ speech: any SpeechStatusSource, checking: Bool
    ) async -> SpeechServiceStatus? {
        checking ? try? await speech.status() : try? await speech.prepare()
    }

    /// When the status has no engine for the dictation language, or a speech engine is still loading, asks the service
    /// again as the menu opens, so the engine line catches up. Nothing is asked before the launch `prepare` answered.
    /// Only a missing engine asks `prepare`, which starts a load again; a load in progress is only read.
    private func refreshSpeechStatusIfNotReady() {
        guard let speechClient, let dictation, let speechStatus,
            Self.speechStatusIsSettling(speechStatus, language: dictation.settings.language)
        else { return }
        let missing = speechStatus.engine(for: dictation.settings.language) == nil
        Task {
            let checking = !missing || selfTests?.isChecking == true
            _ = await Self.refreshSpeechStatus(speechClient, checking: checking)
        }
    }

    func makeMainWindowController() -> MainWindowController {
        let calendar = makeCalendarSection()
        if vaultGraphSources == nil, let localStore, vaultImports != nil {
            let graphSources = VaultGraphSources(
                store: localStore, calendar: calendar.model.service, gate: notesGate,
                verifyRecovery: { [weak self] in await self?.verifyVaultRecovery() == true },
                civilCalendar: { [weak self] in self?.libraryModel.state.calendar ?? .autoupdatingCurrent })
            vaultGraphSources = graphSources
            Task { await graphSources.open() }
        }
        let sources: (@MainActor () -> AnyView?)?
        if vaultImports != nil {
            sources = { @MainActor [weak self] in self?.vaultSourcesView() }
        } else {
            sources = nil
        }
        return MainWindowController(
            model: libraryModel, dictations: dictations, calendar: calendar, ask: askSession,
            memory: { [weak self] in self?.memories },
            notes: { [weak self] in self?.noteViews }, sources: sources, graphStore: localStore,
            graphAdmission: resourceCoordinator.map {
                GraphCanvasAdmission(gate: notesGate, resources: $0, shouldPause: $0.shouldPause)
            },
            calendarSource: { [weak self] in self?.vaultGraphSources?.calendarReadAccess },
            contactsSource: { [weak self] in self?.vaultGraphSources?.contactsReadAccess },
            homeShown: { [weak self] in self?.offerRecoveryOnHome() },
            needsRecovery: { [weak self] in self?.needsLibraryRecovery == true },
            enterRecovery: { [weak self] in Task { await self?.verifyVaultRecovery() } },
            savesWindowFrame: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil)
    }

    /// Every new status, whoever read it, reaches the notch here; the status menu follows through `observeDictation`.
    private func observeSpeechStatus() {
        withObservationTracking {
            _ = speechStatus
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSpeechStatus() }
        }
        island?.speechStatusChanged()
        followSpeechLoads()
    }

    /// While a speech engine loads, reads the service's status once a second, so every reader follows Parakeet as it
    /// becomes ready (QA DIAG-5). Apple Speech can serve the language while Parakeet loads, so a missing engine alone
    /// does not cover this. It reads with `status()`, never `prepare()`: `prepare` marks a model that is not installed
    /// or failed loading again, so the loop would never end and would restart a failed load every second.
    private func followSpeechLoads() {
        guard speechFollow == nil, let speechClient, let speechStatus, speechStatus.isLoading else { return }
        speechFollow = Task { [weak self] in
            await speechClient.followLoads(from: speechStatus)
            self?.speechFollow = nil
        }
    }

    /// The status may still change: no engine serves `language` yet, or a speech engine is loading.
    static func speechStatusIsSettling(_ status: SpeechServiceStatus, language: DictationLanguage) -> Bool {
        status.engine(for: language) == nil || status.isLoading
    }

    /// The main window is created when first shown, so a launch into onboarding does not build it (D12).
    /// `show` orders the window front; Open Dictations navigates first (`MainWindowController.showDictations`).
    private func showMainWindow(_ show: @MainActor (MainWindowController) -> Void = { $0.show() }) {
        let controller = mainWindowController ?? makeMainWindowController()
        mainWindowController = controller
        show(controller)
        NSApp.activate()
        Task { await libraryModel.reload() }
    }

    /// The Calendar section (add-calendar-views D2): EventKit behind the store, Halo's calendar settings, the
    /// library window's clock, the default router (unrouted actions hidden) and the system date picker. Made with the
    /// main window or Settings, so a launch into onboarding never touches EventKit.
    private func makeCalendarSection() -> CalendarSection {
        if let calendarSection { return calendarSection }
        let section = Self.makeCalendarSection(
            library: libraryModel, service: CalendarService(store: CalendarStore(backend: EventKitBackend())),
            settingsStore: CalendarSettingsStore(defaults: .standard),
            clock: LibraryCalendarClock(library: libraryModel),
            baseCalendar: .autoupdatingCurrent, localStore: localStore, history: history,
            dictationState: { [weak self] in self?.dictation?.controller.state ?? .idle })
        calendarSection = section
        return section
    }

    static func makeCalendarSection(
        library: LibraryWindowModel, service: CalendarService, settingsStore: CalendarSettingsStore,
        clock: any CalendarClock, baseCalendar: Calendar, localStore: LocalStore?, history: DictationHistory?,
        dictationState: @escaping @MainActor () -> HaloPlatform.DictationState = { .idle },
        popover: NSPopover = NSPopover()
    ) -> CalendarSection {
        let settings = settingsStore.load()
        let calendar = settings.calendar(base: baseCalendar)
        let dictationSource = localStore.map { DictationCalendarSource(store: $0, history: history) }
        let dictationText: CalendarDictationTextReader?
        if let localStore {
            dictationText = { id in
                let texts = try await localStore.dictationTexts(ids: [id])
                return texts[id]
            }
        } else {
            dictationText = nil
        }
        let model = CalendarModel(
            service: service,
            period: CalendarSection.period(.week, containing: clock.now, settings: settings, calendar: calendar),
            haloSources: dictationSource.map { [$0] } ?? [])
        model.readEventLinks = localStore.map(CalendarEventLinks.reader)
        let section = CalendarSection(
            model: model, settingsStore: settingsStore, clock: clock,
            router: CalendarDefaultRouter(workspace: SystemCalendarWorkspace(), library: library),
            datePicker: SharedCalendarDatePickerProvider(calendar: calendar, now: clock.now),
            calendar: baseCalendar, dictationState: dictationState,
            popover: popover, dictationText: dictationText)
        library.host.calendarCommand = { [weak section] command in section?.perform(command) }
        section.onSubtitle = { [weak library] subtitle in library?.state.ownerSubtitles[.calendar] = subtitle }
        section.onSearchSubtitle = { [weak library] subtitle in
            library?.state.ownerSearchSubtitles[.calendar] = subtitle
        }
        section.showNotice = { [weak library] notice in library?.state.notice = notice }
        section.commandTIsFree = CalendarChordTip.commandTIsFree(registry: library.state.registry)
        return section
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
        guard mainWindowController?.hasKeyCalendarPopover != true else { return }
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

    /// File › Move to Trash and Delete Immediately… act only on what the key main window shows or selects
    /// (add-trash-everywhere D15): `MainWindowController` answers them there. With the main window closed or another
    /// window key they are disabled, so this fallback does nothing.
    @objc func moveLibraryItemsToTrash(_ sender: Any?) {}

    // MARK: Note commands (add-notes-editor D7, D16)

    /// File › New Note (⌘N): "Untitled" in the folder the window shows, if any, opened with its title selected.
    @objc func newNote(_ sender: Any?) {
        guard noteViews != nil else { return }
        showMainWindow()
        libraryModel.newNote()
    }

    /// File › Today (⌘T).
    @objc func openTodayNote(_ sender: Any?) {
        openToday()
    }

    /// File › New Note from Template…: a new note in the window's folder, started from the chosen template.
    @objc func newNoteFromTemplate(_ sender: Any?) {
        guard let context = noteViews else { return }
        showMainWindow()
        let folderID: String? =
            if case .folder(let id) = libraryModel.state.destination { id } else { nil }
        mainWindowController?.presentTemplates(.newNote) { templateID in
            Task {
                do {
                    let id = try await context.coordinator.newNote(folderID: folderID)
                    try await context.coordinator.insertTemplate(templateID, into: id, at: 0)
                    context.openNote(id)
                } catch {
                    HaloLog.notes.notice(
                        "notes template failed reason=\(DictationHistory.reason(error), privacy: .public)")
                }
            }
        }
    }

    /// File › Templates…
    @objc func showNoteTemplates(_ sender: Any?) {
        guard noteViews != nil else { return }
        showMainWindow()
        mainWindowController?.presentTemplates(.manage)
    }

    /// The app menu's Record Meeting or Stop Recording Meeting (add-meeting-capture D18), as its title showed it.
    @objc func toggleMeetingRecording(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return recordMeetingShortcut() }
        recordOrStopMeeting(stop: item.title == Self.stopRecordingMeetingTitle)
    }

    private static let stopRecordingMeetingTitle = "Stop Recording Meeting"

    @objc func deleteLibraryItemsImmediately(_ sender: Any?) {}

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
        if menuItem.action == #selector(toggleMeetingRecording(_:)) {
            menuItem.title = meetings?.activity.isOpen == true ? Self.stopRecordingMeetingTitle : "Record Meeting"
            return meetings != nil
        }
        if menuItem.action == #selector(askAboutThis(_:)) { return canAskAboutThis }
        if menuItem.action == #selector(newAskChat(_:)) { return canNewAskChat }
        if menuItem.action == #selector(stopAllAskReplies(_:)) { return canStopAllAskReplies }
        if menuItem.action == #selector(libraryBack(_:)), mainWindowController?.hasKeyCalendarPopover == true {
            return false
        }
        switch menuItem.action {
        case #selector(newNote(_:)), #selector(openTodayNote(_:)), #selector(newNoteFromTemplate(_:)),
            #selector(showNoteTemplates(_:)):
            return noteViews != nil
        case #selector(correctDictation(_:)):
            return mainWindowController?.correctableDictation != nil
        case #selector(moveLibraryItemsToTrash(_:)), #selector(deleteLibraryItemsImmediately(_:)):
            // Never the main window's item from another window, such as a Settings table row (D15).
            return mainWindowController?.validateMenuItem(menuItem) == true
        case #selector(checkForUpdates(_:)):
            return updates.policy.canCheckNow
        default:
            return libraryModel.validate(menuItem, editingText: NSApp.keyWindow?.firstResponder is NSText)
        }
    }
}
