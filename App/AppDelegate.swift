import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?
    private var speechClient: SpeechServiceClient?
    private var healthMonitor: HealthMonitor?
    private var diagnosticsWindowController: DiagnosticsWindowController?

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
            // Launch gating (task 7.4) routes here to onboarding; until then onboarding counts as complete.
            openOnboarding: { [weak self] in self?.showMainWindow() },
            openDiagnostics: { [weak self] in self?.showDiagnostics(nil) },
            menuWillShow: { [weak self] in self?.updateStatusItem() }
        )
        mainWindowController = MainWindowController()
        showMainWindow()

        // Launch diagnostic: a failed ping is logged and contained (design.md D6).
        Task {
            _ = await ServicePingCheck.run([.embedded(.speech), .embedded(.llm)])
        }

        // A test host never touches the real model store (add-model-store design.md D3, D11).
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // The OS version and signature are read once per process; the monitor re-runs only the probes (D11).
        let monitor = HealthMonitor(probes: .live, facts: SystemFacts.read())
        healthMonitor = monitor
        HaloLog.app.notice("\(monitor.report.logLine, privacy: .public)")
        let coordinator = ResourceCoordinator(store: .live())
        resourceCoordinator = coordinator
        // Created after the test-host guard, so a test host never makes the service load a model (D3, D11).
        let speech = SpeechServiceClient.embedded()
        speechClient = speech
        Task {
            await coordinator.refresh()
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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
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
        // Skips and download consent are stored by onboarding (task 7.4 passes them); none are stored yet.
        let attention = needsAttention(
            report: healthMonitor.report, readiness: resourceCoordinator?.readiness ?? [:], skipped: [],
            downloadConsent: false)
        statusItemController?.update(attention: attention, onboardingComplete: true)
    }

    private func showMainWindow() {
        mainWindowController?.show()
        NSApp.activate()
    }
}
