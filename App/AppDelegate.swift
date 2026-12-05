import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?
    /// The onboarding model installs; outlives the onboarding window (design.md D8).
    private var onboardingInstalls: OnboardingInstalls?
    private var speechClient: SpeechServiceClient?
    private var healthMonitor: HealthMonitor?
    private var diagnosticsWindowController: DiagnosticsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var onboardingModel: OnboardingModel?
    private let progress = OnboardingProgress(defaults: .standard)
    private var localStore: LocalStore?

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
        #endif
        statusItemController = StatusItemController(
            openWindow: { [weak self] in self?.showMainWindow() },
            openOnboarding: { [weak self] in self?.onboardingWindowController?.show() },
            openDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            menuWillShow: { [weak self] in self?.updateStatusItem() }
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
        let installs = OnboardingInstalls(installer: coordinator)
        onboardingInstalls = installs
        // Created after the test-host guard, so a test host never makes the service load a model (D3, D11).
        let speech = SpeechServiceClient.embedded()
        speechClient = speech

        // Onboarding replaces the main window until it is complete, at the saved step (D12).
        let launch = LaunchRoute.decide(progress: progress)
        switch launch.route {
        case .mainWindow:
            showMainWindow()
        case .onboarding:
            let onboarding = makeOnboarding(monitor: monitor, installs: installs, speech: speech)
            onboarding.show()
        }
        updateStatusItem()

        Task {
            await coordinator.refresh()
            // Consent was given in an earlier run, before or after Open Halo: the models not ready install again,
            // resuming from the bytes kept in staging (D8).
            if launch.resumeInstalls { installs.start() }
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
                await SpeechDebugTrigger.runIfRequested(client: speech)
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
        } catch {
            // LocalStore.open logs the case name.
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
        monitor: HealthMonitor, installs: OnboardingInstalls, speech: SpeechServiceClient
    ) -> OnboardingWindowController {
        let guide = SettingsGuidePanel(anchorWindow: nil)
        let model = OnboardingModel(
            progress: progress, monitor: monitor, effects: .live, guide: .live(guide),
            makeCapture: { MicrophoneCapture() }, installs: installs,
            prepare: { try await speech.prepare() }, transcriber: .live(speech))
        let controller = OnboardingWindowController(model: model)
        guide.anchorWindow = controller.window
        model.onComplete = { [weak self] in self?.finishOnboarding() }
        onboardingModel = model
        onboardingWindowController = controller
        return controller
    }

    private func finishOnboarding() {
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
        guard let healthMonitor else { return }
        let controller =
            diagnosticsWindowController
            ?? DiagnosticsWindowController(
                monitor: healthMonitor, coordinator: resourceCoordinator, speech: speechClient)
        diagnosticsWindowController = controller
        controller.show()
    }

    /// Checks health as the status item menu opens, so a grant revoked in System Settings shows at once (D11).
    private func updateStatusItem() {
        guard let healthMonitor else { return }
        healthMonitor.refresh()
        let attention = needsAttention(
            report: healthMonitor.report, readiness: resourceCoordinator?.readiness ?? [:],
            skipped: progress.skipped, downloadConsent: progress.downloadConsent)
        statusItemController?.update(attention: attention, onboardingComplete: progress.completed)
    }

    /// The main window is created when first shown, so a launch into onboarding does not build it (D12).
    private func showMainWindow() {
        let controller = mainWindowController ?? MainWindowController()
        mainWindowController = controller
        controller.show()
        NSApp.activate()
    }
}
