import AppKit

/// The main menu (design.md D4). Every command is nil-targeted, so it travels the responder chain.
enum MainMenu {
    static func make() -> NSMenu {
        let windowMenu = menu(
            "Window",
            [
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
            ])
        NSApp.windowsMenu = windowMenu
        // The app delegate answers this action at the end of the responder chain (add-permissions-onboarding D11).
        let helpMenu = menu(
            "Help",
            [
                item("Halo Diagnostics", #selector(AppDelegate.showDiagnostics(_:))),
                item("Privacy Policy", #selector(AppDelegate.showPrivacyPolicy(_:))),
                item("Terms of Service", #selector(AppDelegate.showTerms(_:))),
                item("Acknowledgements", #selector(AppDelegate.showAcknowledgements(_:))),
            ])
        NSApp.helpMenu = helpMenu

        let mainMenu = NSMenu()
        for submenu in [appMenu(), editMenu(), viewMenu(), windowMenu, helpMenu] {
            let holder = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            mainMenu.addItem(holder)
        }
        return mainMenu
    }

    private static func appMenu() -> NSMenu {
        menu(
            "Halo",
            [
                item("About Halo", #selector(AppDelegate.showAbout(_:))),
                .separator(),
                // Opens the Settings window (add-dictation D11).
                item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
                .separator(),
                item("Hide Halo", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Halo", #selector(NSApplication.terminate(_:)), "q"),
            ])
    }

    private static func editMenu() -> NSMenu {
        menu(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ])
    }

    private static func viewMenu() -> NSMenu {
        menu(
            "View",
            [
                item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ])
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }

    /// A nil-targeted item, so AppKit sends the action to the first responder that handles it.
    private static func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
