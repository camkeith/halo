import AppKit
import HaloCore

/// The menu bar item: the template Halo image with Open Halo, Diagnostics and Quit Halo (design.md D4). Until
/// onboarding is complete "Finish Setting Up Halo…" takes Open Halo's place, because onboarding replaces the main
/// window (D12); after it, "Halo Needs Attention" leads while a check needs the user and stands in for
/// Diagnostics…, which it opens, so Open Halo stays (add-permissions-onboarding D11). The image never changes.
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Which items the menu shows, above the separator and Quit Halo.
    struct Layout: Equatable {
        /// "Finish Setting Up Halo…" or "Halo Needs Attention", nil when neither applies.
        var lead: String?
        var showsOpenHalo: Bool
        var showsDiagnostics: Bool

        static func make(attention: Bool, onboardingComplete: Bool) -> Layout {
            if !onboardingComplete {
                return Layout(lead: "Finish Setting Up Halo…", showsOpenHalo: false, showsDiagnostics: true)
            }
            if attention {
                return Layout(lead: "Halo Needs Attention", showsOpenHalo: true, showsDiagnostics: false)
            }
            return Layout(lead: nil, showsOpenHalo: true, showsDiagnostics: true)
        }
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let leadItem = NSMenuItem(title: "", action: #selector(openLead), keyEquivalent: "")
    private let openItem = NSMenuItem(title: "Open Halo", action: #selector(openMain), keyEquivalent: "")
    private let diagnosticsItem = NSMenuItem(
        title: "Diagnostics…", action: #selector(showDiagnostics), keyEquivalent: "")
    private let openWindow: () -> Void
    private let openOnboarding: () -> Void
    private let openDiagnostics: () -> Void
    private let menuWillShow: () -> Void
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
        for item in [leadItem, openItem, diagnosticsItem] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        update(attention: false, onboardingComplete: true)
    }

    func update(attention: Bool, onboardingComplete: Bool) {
        self.onboardingComplete = onboardingComplete
        let layout = Layout.make(attention: attention, onboardingComplete: onboardingComplete)
        leadItem.title = layout.lead ?? ""
        leadItem.isHidden = layout.lead == nil
        openItem.isHidden = !layout.showsOpenHalo
        diagnosticsItem.isHidden = !layout.showsDiagnostics
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menuWillShow()
    }

    /// Finish Setting Up Halo… opens onboarding; Halo Needs Attention opens Diagnostics.
    @objc private func openLead() {
        onboardingComplete ? openDiagnostics() : openOnboarding()
    }

    @objc private func openMain() {
        openWindow()
    }

    @objc private func showDiagnostics() {
        openDiagnostics()
    }
}
