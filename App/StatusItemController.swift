import AppKit
import HaloCore

/// The menu bar item: the template Halo image with Open Halo, Diagnostics and Quit Halo (design.md D4). Until
/// onboarding is complete the first item is "Finish Setting Up Halo…"; after it, "Halo Needs Attention" leads
/// while a check needs the user (add-permissions-onboarding D11). The image never changes.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let firstItem = NSMenuItem(title: "Open Halo", action: #selector(openFirst), keyEquivalent: "")
    private let openWindow: () -> Void
    private let openOnboarding: () -> Void
    private let openDiagnostics: () -> Void
    private let menuWillShow: () -> Void
    private var attention = false
    private var onboardingComplete = true

    /// `menuWillShow` runs before the menu opens, so the caller can check health and call `update`.
    init(
        openWindow: @escaping () -> Void, openOnboarding: @escaping () -> Void,
        openDiagnostics: @escaping () -> Void, menuWillShow: @escaping () -> Void
    ) {
        self.openWindow = openWindow
        self.openOnboarding = openOnboarding
        self.openDiagnostics = openDiagnostics
        self.menuWillShow = menuWillShow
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
        menu.delegate = self
        firstItem.target = self
        menu.addItem(firstItem)
        let diagnostics = NSMenuItem(title: "Diagnostics…", action: #selector(showDiagnostics), keyEquivalent: "")
        diagnostics.target = self
        menu.addItem(diagnostics)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    /// Sets the first item: Finish Setting Up Halo… (onboarding), Halo Needs Attention (Diagnostics) or Open Halo.
    func update(attention: Bool, onboardingComplete: Bool) {
        self.attention = attention
        self.onboardingComplete = onboardingComplete
        firstItem.title =
            if !onboardingComplete {
                "Finish Setting Up Halo…"
            } else if attention {
                "Halo Needs Attention"
            } else {
                "Open Halo"
            }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menuWillShow()
    }

    @objc private func openFirst() {
        if !onboardingComplete {
            openOnboarding()
        } else if attention {
            openDiagnostics()
        } else {
            openWindow()
        }
    }

    @objc private func showDiagnostics() {
        openDiagnostics()
    }
}
