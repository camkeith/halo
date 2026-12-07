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
    /// Meetings (add-meeting-capture D19): created once the library opens, so a test host and a snapshot run have
    /// none, and nothing records before the store can journal it.
    private var meetings: MeetingCoordinator?
    private lazy var meetingSettings = MeetingSettings(defaults: .standard)
    private var meetingRecovery: MeetingRecovery?
    private var callDetector: CallDetector?
    private var outputRoute: OutputRouteObserver?
    private var meetingTasks: [Task<Void, Never>] = []
    /// One window per meeting while `add-library-views`' seam is not on the branch (D16).
    private var meetingWindows: MeetingWindows?
    /// The first-use window, or Set Up Meetings... from Settings (D14).
    private var meetingSetup: MeetingAudioStepWindowController?
    private lazy var meetingCalendar = CalendarLink()
    /// Keep meeting audio and Delete All Meeting Audio (D17); its store is set when the library opens.
    private lazy var meetingRetention = MeetingRetentionModel(settings: meetingSettings)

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
        // The meeting models are verified and installed like the others but never listed by onboarding or
        // Settings › Models (add-meeting-capture D17).
        let coordinator = ResourceCoordinator(store: .live(), models: ModelRegistry.all + ModelRegistry.meetings)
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
                    if (ModelRegistry.all + ModelRegistry.meetings).contains(where: { $0.id == id }) {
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
                HaloLog.speech.notice(
                    "speech status \(engines.joined(separator: " "), privacy: .public) apple=\(apple, privacy: .public)"
                )
            } catch {
                HaloLog.speech.notice("speech prepare failed: \(String(describing: error), privacy: .public)")
            }
            #if DEBUG
                await SpeechDebugTrigger.runIfRequested(client: speech, dictation: dictation)
            #endif
        }

        // The store opens off the main actor. A test host returned above and does not create one (add-local-store D10).
        Task {
            await self.openStore()
        }
    }

    private func openStore() async {
        let identifier = Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo"
        let root = StoreLocation.defaultRoot()
        let store = LocalStore(root: root, keys: LoginKeychainStore(bundleIdentifier: identifier))
        localStore = store
        do {
            try await store.open()
            #if DEBUG
                try await seedStoreIfRequested(store)
            #endif
            startMeetings(store, root: root)
            await refreshLibrary()
        } catch {
            // LocalStore.open logs the case name. History drops its events and says so (R3); Dictations shows the
            // locked state.
            await dictations?.attach(nil)
            return
        }
        startHistory(store)
        historySettingsModel.store = store
        await dictations?.attach(store)
    }

    /// The one meeting coordinator over the live seams (add-meeting-capture D2, D3, D5, D12, D13): the Me track is a
    /// `.standard` client of the dictation hub, the Others track a process tap, and the call detector, the output
    /// route and the dictation signals feed it. Launch recovery then runs the waiting final passes.
    private func startMeetings(_ store: LocalStore, root: URL) {
        guard meetings == nil, let dictation, let speechClient else { return }
        let hub = dictation.hub
        let controller = dictation.controller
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
        coordinator.activate()
        floatingBar?.attach(meetings: coordinator)
        let windows = MeetingWindows(
            context: MeetingPageContext(
                store: store, coordinator: coordinator,
                languageSupport: { [weak self] language in
                    MeetingPageModel.languageSupport(language, status: self?.speechStatus)
                },
                echoModel: { [weak self] in MeetingModelRows.echo(coordinator: self?.resourceCoordinator) },
                downloadEchoModel: { [weak self] in _ = self?.resourceCoordinator?.install(ModelRegistry.localVqe.id) },
                openMeetingAudio: { [weak self] in self?.showMeetingSetup(.setUp) },
                onChanged: { [weak self] in Task { await self?.refreshLibrary() } }))
        meetingWindows = windows
        coordinator.onOpenMeeting = { [weak windows] id in windows?.show(id) }
        navigation.openMeeting = { [weak windows] id in windows?.show(id) }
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
                for await signal in controller.signals() { coordinator.dictationSignal(signal) }
            },
            Task { [weak self] in
                await recovery.run()
                await self?.refreshLibrary()
            },
        ]
        observeMeetingActivity()
        observeMeetingStatus()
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
        updateDictationStatus()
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

    /// The first-use window (a meeting waits for its Continue) or Set Up Meetings... (D14). A first use replaces an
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

    private func openCurrentMeeting() {
        guard let meetings, let id = meetings.currentMeetingID else { return }
        meetings.onOpenMeeting?(id)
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
        } onChange: { [weak self] in
            Task { @MainActor in
                await self?.refreshLibrary()
                self?.observeMeetingActivity()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        meetings?.applicationWillTerminate()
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
                }))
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
        let recovery = DictationRecovery(store: store, retry: retry, history: history, settings: historySettings)
        self.recovery = recovery
        Task { await recovery.run() }
    }

    /// Loads the library list when a store is open. A test host and a snapshot run have no store, so the window
    /// keeps the empty snapshot and the real library is never opened.
    private func refreshLibrary() async {
        guard let store = localStore else { return }
        let snapshot: LibrarySnapshot
        do {
            snapshot = try await Self.librarySnapshot(store)
        } catch StoreError.notOpen {
            return
        } catch {
            HaloLog.store.notice("library list failed")
            return
        }
        mainWindowController?.apply(snapshot)
    }

    /// The main window's lists from the store: meetings (trashed ones left out), notes and dictations.
    static func librarySnapshot(_ store: LocalStore) async throws -> LibrarySnapshot {
        LibrarySnapshot(
            meetings: try await libraryItems(store, .meeting),
            notes: try await libraryItems(store, .note),
            dictations: try await dictationItems(store)
        )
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
                downloadChoice: downloadChoice,
                coordinator: coordinator,
                resetOnboarding: { [weak self] in self?.rerunSetup() },
                resetSettings: { [weak self] in
                    Task {
                        await Self.resetSettings(dictation: dictation.settings, alwaysOn: alwaysOn, history: history)
                        // A reset that would delete dictations waits for its question, which Privacy shows.
                        if history.state.confirmation != nil { self?.showSettings(tab: "Privacy") }
                    }
                },
                copyReport: { [weak self] in self?.diagnosticsController()?.copyReportToPasteboard() },
                openLegal: { [weak self] id in self?.showLegal(id) },
                openBrowser: { NSWorkspace.shared.open($0) },
                meetings: SettingsWindowController.MeetingsSources(
                    settings: meetingSettings, retention: meetingRetention,
                    calendarAccess: { CalendarAccess.current() },
                    requestCalendar: { [weak self] in _ = await self?.meetingCalendar.requestAccess() },
                    setUp: { [weak self] in self?.showMeetingSetup(.setUp) },
                    recorder: {
                        AnyView(ShortcutRecorder(.recordMeeting) { [weak self] in self?.updateDictationStatus() })
                    },
                    models: { [weak self] in MeetingModelRows.make(coordinator: self?.resourceCoordinator) },
                    download: { [weak self] id in _ = self?.resourceCoordinator?.install(id) })))
    }

    /// Settings › Reset Settings: the dictation, Always-on and dictation history defaults. History goes through its
    /// Settings model, so a reset that would delete dictations states how many and asks first (D5).
    static func resetSettings(
        dictation: DictationSettings, alwaysOn: AlwaysOnSettings, history: HistorySettingsModel
    ) async {
        dictation.resetDictation()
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
        statusItemController?.menu.chord = Self.chordName(settings.key)
        statusItemController?.attach(
            StatusItemController.Actions(
                start: { controller.startFromMenu() }, stop: { controller.stop() },
                togglePause: { controller.togglePause() }, pasteLast: { controller.pasteLast() },
                copyLast: { controller.copyLast() },
                recordMeeting: { [weak self] in self?.toggleMeeting() },
                toggleMeetingPause: { [weak self] in self?.toggleMeetingPause() },
                openMeeting: { [weak self] in self?.openCurrentMeeting() },
                recordOffer: { [weak self] in self?.recordOfferedCall() },
                chooseListening: { settings.keyBehavior = settings.keyBehavior == .hold ? .tap : .hold },
                hideHalo: { controller.setHideState(.hiddenUntilNextLaunch) },
                insertNow: { controller.stop() },
                cancelDictation: { controller.cancelFromMenu() }),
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
                keepsDictations: history?.isKeeping ?? false),
            meeting: meetings.map {
                StatusItemController.Meeting(
                    activity: $0.activity, elapsedMilliseconds: $0.elapsedMilliseconds, offerAppName: $0.offer?.name)
            })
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
