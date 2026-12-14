import AppKit
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Hide Halo hides the notch, not the dictation: Show Halo draws where the dictation is now (review of #179).
@MainActor @Suite struct NotchHideShowTests {
    @Test func showHaloAfterTheDictationEndedWhileHiddenDrawsNoCapture() {
        let rig = NotchRig()
        defer { rig.host.setScreenSuppressed(true) }
        let session = UUID()
        rig.update { $0.state = .listening(.handsFree, sessionID: session) }
        #expect(rig.host.capture == .listening)
        rig.update { $0.hide = .hiddenUntilNextLaunch }
        #expect(rig.host.capture == .hidden)
        rig.update { $0.state = .finalizing(sessionID: session) }
        rig.update { $0.state = .inserted(.verified, appName: "Notes") }
        rig.update { $0.state = .idle }
        #expect(rig.host.capture == .hidden)
        rig.update { $0.hide = .shown }
        #expect(rig.host.capture == .rest)
    }

    @Test func showHaloAfterACancelWhileHiddenDrawsNoCapture() {
        let rig = NotchRig()
        defer { rig.host.setScreenSuppressed(true) }
        rig.update { $0.state = .listening(.handsFree, sessionID: UUID()) }
        rig.update { $0.hide = .hiddenForOneHour }
        rig.update { $0.state = .idle }
        rig.update { $0.hide = .shown }
        #expect(rig.host.capture == .rest)
    }

    @Test func showHaloDuringADictationPausedWhileHiddenShowsPaused() {
        let rig = NotchRig()
        defer { rig.host.setScreenSuppressed(true) }
        let session = UUID()
        rig.update { $0.state = .listening(.toggle, sessionID: session) }
        rig.update { $0.hide = .hiddenUntilNextLaunch }
        rig.update { $0.state = .paused(.toggle, sessionID: session) }
        rig.update { $0.hide = .shown }
        #expect(rig.host.capture == .paused)
    }
}
