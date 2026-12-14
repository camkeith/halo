import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// QA round 1 F3: the island host sent every held dictation down the "Couldn't type into, copied instead" path. A
/// dictation held for Paste Last maps to its own hold; a copy and a refused clipboard write do not.
@Suite @MainActor struct IslandHoldMappingTests {
    @Test func eachHeldDictationMapsToItsHold() {
        #expect(IslandHold(.notInserted(.focusChanged, appName: "Notes")) == .focusChanged)
        #expect(IslandHold(.notInserted(.pausedTooLong, appName: "Notes")) == .pausedTooLong)
        #expect(IslandHold(.notInserted(.interrupted, appName: nil)) == .interrupted)
        #expect(IslandHold(.notInserted(.secureField, appName: "Notes")) == .secureField)
    }

    @Test func copiesAndClipboardRefusalsAreNotHolds() {
        #expect(IslandHold(.notInserted(.pasteboardRejected, appName: "Notes")) == nil)
        #expect(IslandHold(.copiedInstead(.couldNotType, appName: "Figma")) == nil)
        #expect(IslandHold(.copiedInstead(.noTextField, appName: nil)) == nil)
        #expect(IslandHold(.nothingHeard) == nil)
    }
}
