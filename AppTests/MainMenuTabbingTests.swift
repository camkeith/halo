import AppKit
import Testing

@testable import Halo

/// QA round 1 F5: Halo's windows never use tabs, so the main menu must not carry AppKit's tab items (Show Tab Bar,
/// Show All Tabs, Show Previous and Next Tab, Move Tab to New Window, Merge All Windows).
@Suite @MainActor struct MainMenuTabbingTests {
    @Test func buildingTheMenuTurnsOffAutomaticTabbing() {
        let tabbing = NSWindow.allowsAutomaticWindowTabbing
        defer { NSWindow.allowsAutomaticWindowTabbing = tabbing }
        NSWindow.allowsAutomaticWindowTabbing = true
        // `make` sets the app's Window and Help menus; keep the real ones for the rest of the hosted run.
        _ = withAppMenusKept { MainMenu.make() }
        #expect(NSWindow.allowsAutomaticWindowTabbing == false)
    }
}
