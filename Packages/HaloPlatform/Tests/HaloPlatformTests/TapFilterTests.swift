import CoreGraphics
import HaloPlatform
import Testing

struct TapFilterTests {
    @Test func halosMarkerIsIgnored() {
        #expect(TapFilter.classify(type: .keyDown, userData: 0x4841_4C4F) == .ignoredOwn)
        #expect(TapFilter.classify(type: .flagsChanged, userData: TapFilter.marker) == .ignoredOwn)
    }

    @Test func otherUserDataIsAnEvent() {
        #expect(TapFilter.classify(type: .keyDown, userData: 0) == .event)
        #expect(TapFilter.classify(type: .keyUp, userData: 42) == .event)
        #expect(TapFilter.classify(type: .flagsChanged, userData: 0x4841_4C4E) == .event)
    }

    @Test func disabledEventsCarryTheirReason() {
        #expect(TapFilter.classify(type: .tapDisabledByTimeout, userData: 0) == .disabled(.timeout))
        #expect(TapFilter.classify(type: .tapDisabledByUserInput, userData: 0) == .disabled(.userInput))
        #expect(TapFilter.classify(type: .tapDisabledByTimeout, userData: TapFilter.marker) == .disabled(.timeout))
    }
}
