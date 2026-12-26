import HaloUI
import Testing

@testable import Halo

/// When the Settings guide closes itself (design.md D7).
@Suite @MainActor struct SettingsGuidePanelTests {
    @Test func guideDoesNotCoverSettingsWithTransparentMargins() {
        let panel = SettingsGuidePanel(anchorWindow: nil)
        defer { panel.close() }
        panel.show(pane: .typing, regime: .protectionOverride)
        #expect(panel.frame.width == HaloTokens.Layout.settingsGuideWidth)
        #expect(panel.hasShadow)
    }

    @Test func staysWhileSystemSettingsIsInFront() {
        #expect(!SettingsGuidePanel.shouldClose(event: .appActivated(bundleID: "com.apple.systempreferences")))
    }

    @Test func closesWhenAnotherAppComesForward() {
        #expect(SettingsGuidePanel.shouldClose(event: .appActivated(bundleID: "com.apple.Safari")))
        #expect(SettingsGuidePanel.shouldClose(event: .appActivated(bundleID: nil)))
    }

    @Test func closesWhenSystemSettingsQuits() {
        #expect(SettingsGuidePanel.shouldClose(event: .appTerminated(bundleID: "com.apple.systempreferences")))
        #expect(!SettingsGuidePanel.shouldClose(event: .appTerminated(bundleID: "com.apple.Safari")))
    }

    @Test func closesWhenHaloComesBack() {
        #expect(SettingsGuidePanel.shouldClose(event: .haloBecameActive))
    }
}
