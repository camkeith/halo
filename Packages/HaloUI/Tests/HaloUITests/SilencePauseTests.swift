import HaloUI
import Testing

@Suite struct SilencePauseTests {
    @Test func pausesAfterThreeHundredMillisecondsOfClosedGate() {
        var pause = SilencePause()
        pause.update(gateOpen: false, gateOpened: false, now: 0)
        #expect(!pause.isPaused)
        pause.update(gateOpen: false, gateOpened: false, now: 0.299)
        #expect(!pause.isPaused)
        pause.update(gateOpen: false, gateOpened: false, now: 0.300)
        #expect(pause.isPaused)
    }

    @Test func gateOpenEdgeClearsPauseImmediately() {
        var pause = SilencePause()
        pause.update(gateOpen: false, gateOpened: false, now: 0)
        pause.update(gateOpen: false, gateOpened: false, now: 0.4)
        #expect(pause.isPaused)
        pause.update(gateOpen: true, gateOpened: true, now: 0.401)
        #expect(!pause.isPaused)
    }

    @Test func openGateNeverPauses() {
        var pause = SilencePause()
        pause.update(gateOpen: true, gateOpened: false, now: 0)
        pause.update(gateOpen: true, gateOpened: false, now: 1.0)
        #expect(!pause.isPaused)
    }

    @Test func reopenResetsSilenceClock() {
        var pause = SilencePause()
        pause.update(gateOpen: false, gateOpened: false, now: 0)
        pause.update(gateOpen: false, gateOpened: false, now: 0.2)
        pause.update(gateOpen: true, gateOpened: true, now: 0.25)
        pause.update(gateOpen: false, gateOpened: false, now: 0.26)
        pause.update(gateOpen: false, gateOpened: false, now: 0.55)
        #expect(!pause.isPaused)
        pause.update(gateOpen: false, gateOpened: false, now: 0.56)
        #expect(pause.isPaused)
    }
}
