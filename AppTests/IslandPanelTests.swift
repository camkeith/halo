import AppKit
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct IslandPanelTests {
    @Test func hiddenPanelKeepsItsConfiguredFloatingLevel() {
        let panel = IslandPanel(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        defer { panel.close() }

        #expect(!panel.isVisible)
        #expect(panel.isFloatingPanel)
        #expect(panel.level.rawValue == IslandPanelSpec.level)
    }
}
