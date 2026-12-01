import AppKit
import HaloCore

/// The menu bar item: the template Halo image with Open Halo and Quit Halo (design.md D4).
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let openWindow: () -> Void

    init(openWindow: @escaping () -> Void) {
        self.openWindow = openWindow
        super.init()

        if let button = statusItem.button {
            // No explicit size: the 1x and 2x files at 72 dpi make an 18 pt image.
            if let image = Bundle.main.image(forResource: "halo-menubar-18") {
                image.isTemplate = true
                button.image = image
            } else {
                HaloLog.ui.error("menu bar image halo-menubar-18 is missing; showing a text title")
                statusItem.length = NSStatusItem.variableLength
                button.title = "Halo"
            }
            button.setAccessibilityLabel("Halo")
        }

        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Halo", action: #selector(openHalo), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func openHalo() {
        openWindow()
    }
}
