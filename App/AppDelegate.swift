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
    /// Help › Keyboard Shortcuts (add-onboarding-shortcuts D12); created on first show.
    private var shortcutSheetController: ShortcutSheetWindowController?
    private var voiceOverObservation: NSKeyValueObservation?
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
    /// Meetings (add-meeting-capture D19): created once the library opens, so a test host and a snapshot run have
    /// none, and nothing records before the store can journal it.
    private var meetings: MeetingCoordinator?
    private lazy var meetingSettings = MeetingSettings(defaults: .standard)
    private var meetingRecovery: MeetingRecovery?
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
            // Debug Meeting audio probe: runs the tap self-probe, writes its verdict to JSON and exits (add-meeting-capture D3).
            if TapProbeLaunch.runIfRequested() { return }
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
        let identifier = Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo"
        localStore = LocalStore(
            root: StoreLocation.defaultRoot(), keys: LoginKeychainStore(bundleIdentifier: identifier))
        // The OS version and signature are read once per process; the monitor re-runs only the probes (D11).
        let monitor = HealthMonitor(probes: .live, facts: SystemFacts.read())
        healthMonitor = monitor
        HaloLog.app.notice("\(monitor.report.logLine, privacy: .public)")
        let producers = ModelDownloadProducers(settings: modelEgressSettings, defaults: .standard, progress: progress)
        let coordinator = producers.resources
        resourceCoordinator = coordinator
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
            makeDictations(wiring: wiring, history: history, retry: retry, player: player)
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
        let llmClient = LLMServiceClient.embedded()
        let llm = LanguageModelCoordinator(
            client: llmClient, installs: coordinator, catalog: LanguageModelCoordinator.bundledCatalog(),
            defaults: .standard)
        languageModels = llm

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

    /// Opens the store and reports to the library: its rows, or the unavailable state (add-library-views D20).
    private func openStore() async {
        guard let store = localStore else { return }
        do {
            try await store.open()
        } catch {
            // LocalStore.open logs the case name. History drops its events and says so (R3); Dictations shows the
            // locked state, and the library its unavailable state with Try Again (add-library-views D20).
            libraryModel.storeOpenFailed(outOfSpace: store.isLowOnSpace)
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
        startMeetings(store, root: StoreLocation.defaultRoot())
        await dictations?.attach(store)
    }

    /// The one meeting coordinator over the live seams (add-meeting-capture D2, D3, D5, D12, D13): the Me track is a
    /// `.standard` client of the dictation hub, the Others track a process tap, and the call detector, the output
    /// route and the dictation signals feed it. Launch recovery then runs the waiting final passes. Runs once: a
    /// second open report (Try Again racing the launch open) starts nothing again.
    private func startMeetings(_ store: LocalStore, root: URL) {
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
                makeSystemAudio: { SystemAudioTap() }, probe: SystemAudioTap.Probe(), calendar: calendar,
                settings: meetingSettings, language: { dictationSettings.language }, power: SystemPowerAssertion(),
                sleep: SystemSleepNotifier(), freeBytes: { freeSpace(at: root) }, route: { route.route },
                hideState: { controller.hideState }, presentingChord: { nil },
                pasteboard: PasteboardWriter(sourceBundleID: Bundle.main.bundleIdentifier ?? ""), announcer: .live,
                clock: ContinuousClock(), now: Date.init, hostNow: { mach_absolute_time() }, timebase: .live))
        meetings = coordinator
        // The palette's Record Meeting shows the recorded chord once meetings exist.
        applyLibraryInputs()
        coordinator.activate()
        floatingBar?.attach(meetings: coordinator)
        libraryModel.host.recordMeeting = { [weak coordinator] in
            guard let coordinator else { return }
            Task { await coordinator.toggle() }
        }
        libraryModel.meetingPages = MeetingPageContext(
            store: store, coordinator: coordinator,
            languageSupport: { [weak self] language in
                MeetingPageModel.languageSupport(language, status: self?.speechStatus)
            },
            echoModel: { [weak self] in MeetingModelRows.echo(coordinator: self?.resourceCoordinator) },
            downloadEchoModel: { [weak self] in _ = self?.resourceCoordinator?.install(ModelRegistry.localVqe.id) },
            openMeetingAudio: { [weak self] in self?.showMeetingSetup(.setUp) },
            onChanged: { [weak self] in Task { await self?.libraryModel.reload() } })
        coordinator.onOpenMeeting = { [weak self] id in self?.openMeeting(id) }
        coordinator.onFirstUse = { [weak self] in self?.showMeetingSetup(.firstUse) }
        coordinator.onOpenSettings = { [weak self] in self?.showSettings(tab: "Meetings") }
        meetingRetention.store = store
        let retention = meetingRetention
        Task { await retention.apply() }
        let detector = CallDetector(linkedEventInProgress: { await calendar.linkedEventInProgress() })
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
            },
        ]
        observeMeetingActivity()
        observeMeetingStatus()
        updateDictationStatus()
    }

    /// The status item's meeting header and items follow the meeting's state, timer and offer (D18).
    private func observeMeetingStatus() {
        guard let meetings else { return }
        withObservationTracking {
            _ = meetings.activity
            _ = meetings.elapsedMilliseconds
            _ = meetings.offer
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateDictationStatus()
                self?.observeMeetingStatus()
            }
        }
    }

    // MARK: Meeting commands (add-meeting-capture D18)

    /// Option-Cmd-R, Record Meeting or Stop Recording Meeting in the status menu, and the island dial.
    private func toggleMeeting() {
        guard let meetings else { return }
        Task { await meetings.toggle() }
    }

    private func toggleMeetingPause() {
        guard let meetings else { return }
        Task {
            if case .paused = meetings.activity {
                await meetings.resume()
            } else {
                await meetings.pause()
            }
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
        showMainWindow()
        libraryModel.showMeeting(id)
    }

    private func openCurrentMeeting() {
        guard let meetings, let id = meetings.currentMeetingID else { return }
        openMeeting(id)
    }

    /// "Record Zoom call": Record on the offer, as the bar's Record does.
    private func recordOfferedCall() {
        guard let meetings else { return }
        Task { await meetings.perform(.record) }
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
        meetings?.applicationWillTerminate()
    }

    /// The Dictations section's model and how the window and the status item reach it (add-dictation-history D10).
    private func makeDictations(
        wiring: DictationWiring, history: DictationHistory, retry: DictationRetry, player: DictationPlayer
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
                        key: settings.key, globeFree: (monitor?.report.globe ?? .doNothing) == .doNothing,
                        controlOption: settings.controlOption, voiceOverRunning: voiceOverRunning)
                },
                lastTranscriptID: { controller.lastTranscript?.sessionID },
                replaceLastTranscript: { controller.replaceLastTranscript(id: $0, text: $1) },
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
                glossary: { wiring.vocabulary.glossary },
                snippets: { wiring.vocabulary.snippets },
                commonWords: { wiring.commonWords.answers(for: $0, language: $1) },
                learnFromCorrections: { wiring.personalization.learn },
                personalization: { [weak self] in self?.personalizationStore }),
            cleanup: wiring.retryCleanup)
        model.start()
        dictations = model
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
                case .notSaved(_, let diskFull):
                    self?.showPersonal(PersonalNotice(.notSaved(outOfSpace: diskFull || store.isLowOnSpace)))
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
        let model = LibraryWindowModel(store: localStore)
        model.host = LibraryWindowModel.Host(
            openSettings: { [weak self] tab in
                if let tab { self?.showSettings(tab: tab) } else { self?.showSettings(nil) }
            },
            showDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            copyLastTranscript: { [weak self] in self?.dictation?.controller.copyLast() },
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
            copyLastTranscriptHint: inputs.copyHint,
            recordMeetingHint: meetings == nil
                ? nil : DictationShortcuts.live.lookup.menuKey(.recordMeeting).map(Self.chordDisplay))
        if let rows = dictations?.libraryInputs {
            libraryModel.setDictationRows(
                fineness: rows.fineness, showFineness: rows.showFineness, rowDates: rows.rowDates)
        }
    }

    private func libraryInputs() -> (modelName: String?, keyName: String?, hasLast: Bool, copyHint: String?) {
        let modelName = LibraryWindowModel.speechModelName(readiness: resourceCoordinator?.readiness ?? [:])
        guard let dictation else { return (modelName, DictationKey.fn.displayName, false, nil) }
        let hint = DictationShortcuts.live.lookup.menuKey(.copyLastTranscript).map(Self.chordDisplay)
        let key = dictation.settings.availableInstructionKey(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        return (modelName, key?.displayName, dictation.controller.lastTranscript != nil, hint)
    }

    /// A recorded shortcut as menus draw it ("⌃⌘C").
    private static func chordDisplay(_ key: MenuKeyEquivalent) -> String {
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
        model.onShowKeyboardShortcuts = { [weak self] in self?.showKeyboardShortcuts(source: "complete") }
        model.onShortcutsChanged = { [weak self] in self?.shortcutsDidChange() }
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
            settings: dictation.settings, globeActs: globe != .doNothing, lookup: DictationShortcuts.live.lookup,
            registry: .shipping, voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
    }

    private static let emptySheet = ShortcutSheet(dictation: [], window: [], menuSubtitle: "")

    /// A recorder in Settings or on the Shortcuts step saved a chord. Recorded chords are not observable, so the
    /// status menu, the library's hints and the open Keyboard Shortcuts window are rebuilt here (D12).
    func shortcutsDidChange() {
        updateDictationStatus()
        applyLibraryInputs()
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
        let alwaysOn = AlwaysOnSettings(defaults: .standard)
        let history = historySettingsModel
        return SettingsWindowController(
            sources: SettingsWindowController.Sources(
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
                        InAppShortcuts.recorder(action) { self?.shortcutsDidChange() })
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
                lowPower: LowPowerState(),
                meetings: SettingsWindowController.MeetingsSources(
                    settings: meetingSettings, retention: meetingRetention,
                    calendarAccess: { CalendarAccess.current() },
                    requestCalendar: { [weak self] in _ = await self?.meetingCalendar.requestAccess() },
                    setUp: { [weak self] in self?.showMeetingSetup(.setUp) },
                    recorder: {
                        AnyView(
                            InAppShortcuts.recorder(.recordMeeting) { [weak self] in
                                self?.updateDictationStatus()
                                self?.applyLibraryInputs()
                            })
                    },
                    models: { [weak self] in MeetingModelRows.make(coordinator: self?.resourceCoordinator) },
                    download: { [weak self] id in _ = self?.resourceCoordinator?.install(id) }),
                showKeyboardShortcuts: { [weak self] in self?.showKeyboardShortcuts(source: "settings") }))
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

    private func showSettings(tab: String) {
        guard let healthMonitor, let dictation, let speechClient else { return }
        let controller =
            settingsWindowController ?? makeSettings(monitor: healthMonitor, dictation: dictation, speech: speechClient)
        settingsWindowController = controller
        controller.show(tab: tab)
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
        statusItemController?.attach(
            StatusItemController.Actions(
                start: { controller.startFromMenu() }, stop: { controller.stop() },
                togglePause: { controller.togglePause() }, pasteLast: { controller.pasteLast() },
                copyLast: { controller.copyLast() },
                pasteLastAsSpoken: { controller.pasteLast(asSpoken: true) },
                copyLastAsSpoken: { controller.copyLast(asSpoken: true) },
                recordMeeting: { [weak self] in self?.toggleMeeting() },
                toggleMeetingPause: { [weak self] in self?.toggleMeetingPause() },
                openMeeting: { [weak self] in self?.openCurrentMeeting() },
                recordOffer: { [weak self] in self?.recordOfferedCall() },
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
        island.recordMeeting = { [weak self] in self?.toggleMeeting() }
        controller.onRecordMeeting = { [weak self] in self?.toggleMeeting() }
        self.island = island
        bar.start()
        island.start()
        observeDictation()
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in
                self?.shortcutsDidChange()
                self?.island?.refresh()
            }
        }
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
        let key = dictation.settings.availableInstructionKey(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        statusItemController?.menu.chord = key?.displayName
        statusItemController?.menu.subtitle = shortcutSheet()?.menuSubtitle
        let controller = dictation.controller
        statusItemController?.update(
            dictation: StatusItemController.Dictation(
                state: controller.state, lastOutcome: controller.lastOutcome,
                lastOutcomeDate: controller.lastOutcomeDate, transcript: controller.lastTranscript,
                speech: speechStatus, language: dictation.settings.language,
                recoveredID: recovery?.hasUnseenRecovered == true ? recovery?.newestRecoveredID : nil,
                keepsDictations: history?.isKeeping ?? false),
            meeting: meetings.map {
                StatusItemController.Meeting(
                    activity: $0.activity, elapsedMilliseconds: $0.elapsedMilliseconds, offerAppName: $0.offer?.name)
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

    /// The main window is created when first shown, so a launch into onboarding does not build it (D12).
    private func showMainWindow() {
        let controller =
            mainWindowController ?? MainWindowController(model: libraryModel, dictations: dictations)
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

    /// The app menu's Record Meeting or Stop Recording Meeting (add-meeting-capture D18).
    @objc func toggleMeetingRecording(_ sender: Any?) {
        toggleMeeting()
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
        if menuItem.action == #selector(toggleMeetingRecording(_:)) {
            menuItem.title = meetings?.currentMeetingID == nil ? "Record Meeting" : "Stop Recording Meeting"
            return meetings != nil
        }
        if menuItem.action == #selector(correctDictation(_:)) {
            return mainWindowController?.correctableDictation != nil
        }
        return libraryModel.validate(menuItem, editingText: NSApp.keyWindow?.firstResponder is NSText)
    }
}
