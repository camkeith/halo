import Testing

@testable import HaloPlatform

/// Synthetic instants every 10 ms; no clock is waited on.
@Suite struct MicrophoneLevelTrackerTests {
    private let start = ContinuousClock.now

    /// Feeds `level` every 10 ms from `from` through `through` seconds (inclusive) and returns the last verdict.
    private func run(
        _ tracker: inout MicrophoneLevelTracker, level: Double, from: Double = 0, through seconds: Double
    ) -> MicrophoneLevelVerdict? {
        var verdict: MicrophoneLevelVerdict?
        for step in Int((from * 100).rounded())...Int((seconds * 100).rounded()) {
            verdict = tracker.update(level: level, at: start + .milliseconds(step * 10))
        }
        return verdict
    }

    @Test func silenceHasNoVerdict() {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: -80, through: 5) == nil)
    }

    @Test func bands() {
        for (level, expected) in [
            (-45.0, MicrophoneLevelVerdict.tooQuiet), (-24, .good), (-8, .tooLoud), (-40, .good), (-12, .good),
        ] {
            var tracker = MicrophoneLevelTracker()
            #expect(run(&tracker, level: level, through: 0.5) == expected, "level \(level)")
        }
    }

    @Test func quietMicrophoneAfterThreeSeconds() {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: -55, through: 4) == .tooQuiet)
    }

    @Test func quietMicrophoneNotBeforeThreeSeconds() {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: -55, through: 2) == nil)
    }

    @Test func silenceKeepsTheLastVerdict() {
        var tracker = MicrophoneLevelTracker()
        _ = run(&tracker, level: -24, through: 0.5)
        #expect(run(&tracker, level: -80, from: 0.51, through: 3.51) == .good)
    }

    @Test(arguments: [-24.0, -45.0])
    func silenceKeepsTheLoudVerdictAfterASofterTail(tail: Double) {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: -8, through: 0.4) == .tooLoud)
        #expect(run(&tracker, level: tail, from: 0.41, through: 0.45) == .tooLoud)
        #expect(run(&tracker, level: -80, from: 0.46, through: 1.41) == .tooLoud)
        #expect(tracker.update(level: -24, at: start + .milliseconds(1_600)) == .good)
    }

    @Test func loudBurstLeavesTheWindow() {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: -8, through: 0.1) == .tooLoud)
        #expect(run(&tracker, level: -24, from: 0.11, through: 1.21) == .good)
    }

    @Test func nonFiniteIsSilence() {
        var tracker = MicrophoneLevelTracker()
        #expect(run(&tracker, level: .nan, through: 4) == nil)
        #expect(run(&tracker, level: .infinity, from: 4.01, through: 8) == nil)
    }

    @Test func resetClearsTheVerdict() {
        var tracker = MicrophoneLevelTracker()
        _ = run(&tracker, level: -8, through: 0.5)
        tracker.reset()
        #expect(tracker.update(level: -80, at: start + .seconds(1)) == nil)
    }

    @Test func quietEdgeIsTheHeardLevel() {
        #expect(MicrophoneLevelTracker.quietBelow == MicrophoneCheck.heardLevel)
    }
}
