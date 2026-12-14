import HaloUI
import Testing

@testable import Halo

/// Halo's own frontmost window is read from AppKit, never through AX on the reader's thread (add-dictation D20).
@Suite @MainActor struct IslandOwnFullScreenTests {
    @Test func halosOwnKeyWindowGivesTheFactWithoutAnAXRead() {
        #expect(IslandFullScreenProbe.ownFact(keyWindowIsFullScreen: true) == .attributeTrue)
        #expect(IslandFullScreenProbe.ownFact(keyWindowIsFullScreen: false) == .normalWindow)
        #expect(IslandFullScreenProbe.ownFact(keyWindowIsFullScreen: nil) == .timeout)
    }
}
