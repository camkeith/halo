import AppKit
import HaloCore
import HaloModels
import HaloUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?
    private var resourceCoordinator: ResourceCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try HaloFonts.registerBundledFonts()
        } catch {
            HaloLog.ui.error("font registration failed: \(String(describing: error), privacy: .public)")
        }
        statusItemController = StatusItemController { [weak self] in self?.showMainWindow() }
        mainWindowController = MainWindowController()
        showMainWindow()

        // Launch diagnostic: a failed ping is logged and contained (design.md D6).
        Task {
            _ = await ServicePingCheck.run([.embedded(.speech), .embedded(.llm)])
        }

        // A test host never touches the real model store (add-model-store design.md D3, D11).
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let coordinator = ResourceCoordinator(store: .live())
        resourceCoordinator = coordinator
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

    private func showMainWindow() {
        mainWindowController?.show()
        NSApp.activate()
    }
}
