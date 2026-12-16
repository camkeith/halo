import HaloPlatform
import Testing

@Suite struct CaptureSurfaceInputsTests {
    @Test func hotkeyFocusSnapshotFields() {
        let snapshot = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
        #expect(snapshot.hasTextField)
        #expect(snapshot.appName == "Notes")
        #expect(!snapshot.isSecure)
    }

    @Test func captureHideAndDotKindsAreDistinct() {
        #expect(CaptureHideState.shown != .hiddenWhilePresenting)
        #expect(CaptureDotKind.listening != .idle)
        #expect(WarmingFraction(1.5).value == 1)
        #expect(WarmingFraction(-0.2).value == 0)
    }

    @Test func insertionTimingDefaultsEmpty() {
        let timing = InsertionTiming()
        #expect(timing.keyReleaseHostTime == nil)
        #expect(timing.pasteDispatchHostTime == nil)
        #expect(timing.insertedText.isEmpty)
    }
}
