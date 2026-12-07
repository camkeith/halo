import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?
    /// The onboarding model installs; outlives the onboarding window (design.md D8).
    private var onboardingInstalls: OnboardingInstalls?
    private var speechClient: SpeechServiceClient?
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
    private lazy var downloadChoice = DownloadChoice(progress: progress, memoryBytes: HardwareMemory.bytes)
    private var localStore: LocalStore?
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
    private var historyChanges: Task<Void, Never>?
    /// The main window's section, shared by the sidebar, the status item and the bar's Open (D10).
    private let navigation = MainWindowNavigation()
    /// Lets the launch's recovered notice show once (D4).
    private var recoveredNotice = OnceGate()
    /// The Dictations section's model; nil for a test host and a snapshot run.
    private var dictations: DictationsModel?
    /// The dictionary and snippets over the open library (add-personalization D3); nil until it opens.
    private var personalizationStore: PersonalizationStore?
    /// Teach Halo's shortcut, menu item and Service (add-personalization D13); created with dictation.
    private var teachHalo: TeachHaloWiring?
    private var teachHaloService: TeachHaloService?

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
        let coordinator = ResourceCoordinator(store: .live())
        resourceCoordinator = coordinator
        let installs = OnboardingInstalls(installer: coordinator, progress: progress)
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

        // Onboarding replaces the main window until it is complete, at the saved step (D12).
        let launch = LaunchRoute.decide(progress: progress)
        switch launch.route {
        case .mainWindow:
            showMainWindow()
        case .onboarding:
            let onboarding = makeOnboarding(monitor: monitor, installs: installs, speech: speech, dictation: wiring)
            onboarding.show()
        }
        updateStatusItem()

        Task {
            await coordinator.refresh()
            // Consent was given in an earlier run, before or after Open Halo: the models not ready install again,
            // resuming from the bytes kept in staging (D8). A model the user removed stays out.
            if launch.resumeInstalls { installs.start(downloadChoice.installOrder) }
            #if DEBUG
                // Debug trigger: launch arguments only, so a persisted default never starts a download.
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-HaloInstallOnboardingModels"),
                    arguments.indices.contains(index + 1), arguments[index + 1] == "YES"
                {
                    // One at a time, in order, so each install's disk space check sees the one before it.
                    for spec in ModelRegistry.onboarding { await coordinator.install(spec.id)?.value }
                }
                if let index = arguments.firstIndex(of: "-HaloInstallModel"), arguments.indices.contains(index + 1) {
                    let id = arguments[index + 1]
                    if ModelRegistry.all.contains(where: { $0.id == id }) {
                        await coordinator.install(id)?.value
                    } else {
                        HaloLog.models.notice("install failed: unknown model id \(id, privacy: .public)")
                    }
                }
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
                await SpeechDebugTrigger.runIfRequested(client: speech, dictation: wiring)
            #endif
        }

        // The store opens off the main actor. A test host returned above and does not create one (add-local-store D10).
        Task {
            await self.openStore()
        }
    }

    private func openStore() async {
        let identifier = Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo"
        let store = LocalStore(
            root: StoreLocation.defaultRoot(), keys: LoginKeychainStore(bundleIdentifier: identifier))
        localStore = store
        do {
            try await store.open()
            #if DEBUG
                try await seedStoreIfRequested(store)
            #endif
            await refreshLibrary()
        } catch {
            // LocalStore.open logs the case name. History drops its events and says so (R3); Dictations shows the
            // locked state.
            await dictations?.attach(nil)
            return
        }
        startHistory(store)
        startPersonalization(store)
        historySettingsModel.store = store
        await dictations?.attach(store)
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
                chord: { [weak monitor] in
                    DictationsModel.chordName(key: settings.key, globeFree: monitor?.report.globe == .doNothing)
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
        navigation.selectDictation = { [weak model] id in Task { await model?.select(id: id) } }
        // Showing Dictations by any path clears the recovered flag (D4).
        navigation.dictationsShown = { [weak self] in self?.recovery?.markSeen() }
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
        navigation.showDictations(selecting: id)
        showMainWindow()
    }

    /// Hands the open library to dictation history, then starts the retention sweeps and launch recovery
    /// (add-dictation-history D4, D5). The library list follows the history's changes.
    private func startHistory(_ store: LocalStore) {
        guard let history, let retry else { return }
        historyChanges = Task { [weak self] in
            await history.attach(store)
            for await change in await history.changes() {
                switch change {
                case .changed, .removed, .reloaded: await self?.refreshLibrary()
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
        self.recovery = recovery
        Task { await recovery.run() }
    }

    /// Loads the library list when a store is open. A test host and a snapshot run have no store, so the window
    /// keeps the empty snapshot and the real library is never opened.
    private func refreshLibrary() async {
        guard let store = localStore else { return }
        let snapshot: LibrarySnapshot
        do {
            snapshot = LibrarySnapshot(
                meetings: try await Self.libraryItems(store, .meeting),
                notes: try await Self.libraryItems(store, .note),
                dictations: try await Self.dictationItems(store)
            )
        } catch StoreError.notOpen {
            return
        } catch {
            HaloLog.store.notice("library list failed")
            return
        }
        mainWindowController?.apply(snapshot)
    }

    /// Home's dictation rows: each one's preview (or "Audio only" before it is transcribed), so a row says what was
    /// said and opens that dictation. A dictation still recording has no summary yet and is not listed.
    private static func dictationItems(_ store: LocalStore) async throws -> [HaloUI.LibraryItem] {
        var items: [HaloUI.LibraryItem] = []
        var cursor: DictationSummary?
        while true {
            let page = try await store.dictationSummaries(before: cursor, limit: DictationsModel.pageSize)
            items += page.map { summary in
                let words = summary.preview.split(whereSeparator: \.isNewline).joined(separator: " ")
                let title = summary.state == .done && !words.isEmpty ? words : DictationsCopy.audioOnly
                return HaloUI.LibraryItem(id: summary.id, title: title, createdAt: summary.createdAt)
            }
            guard page.count == DictationsModel.pageSize, let last = page.last else { return items }
            cursor = last
        }
    }

    private static func libraryItems(_ store: LocalStore, _ scope: SearchScope) async throws -> [HaloUI.LibraryItem] {
        try await store.libraryRows(scope).map { row in
            HaloUI.LibraryItem(id: row.id, title: row.title, createdAt: row.createdAt)
        }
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
        return SettingsWindowController(
            sources: SettingsWindowController.Sources(
                settings: dictation.settings,
                cleanup: dictation.cleanupSettings,
                personalization: dictation.personalization,
                personalStore: { [weak self] in self?.personalizationStore },
                commonWords: dictation.commonWords,
                alwaysOn: alwaysOn,
                history: historySettingsModel,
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
                recorder: { shortcut in
                    guard let action = ShortcutAction(rawValue: shortcut.rawValue) else { return AnyView(EmptyView()) }
                    return AnyView(ShortcutRecorder(action) { [weak self] in self?.updateDictationStatus() })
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
                    progress.downloadConsent = true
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
                    progress.downloadConsent = true
                    onboardingInstalls?.download([id])
                },
                downloadChoice: downloadChoice,
                coordinator: coordinator,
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
                lowPower: LowPowerState()))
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
        bar.start()
        island.start()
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

    /// The main window is created when first shown, so a launch into onboarding does not build it (D12).
    private func showMainWindow() {
        let controller =
            mainWindowController ?? MainWindowController(navigation: navigation, dictations: dictations)
        mainWindowController = controller
        controller.show()
        NSApp.activate()
        Task { await refreshLibrary() }
    }
}
