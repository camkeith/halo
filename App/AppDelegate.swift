import AppKit
import HaloCore
import HaloUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusItemController: StatusItemController?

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
