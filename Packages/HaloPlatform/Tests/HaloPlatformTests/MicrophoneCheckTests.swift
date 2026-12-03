import HaloPlatform
import Testing

/// Synthetic instants every 10 ms; no clock is waited on.
struct MicrophoneCheckTests {
    private let start = ContinuousClock.now

    /// Feeds `level` from 0 s through `seconds` (inclusive) and returns the last result.
    private func run(
        _ check: inout MicrophoneCheck, level: (Double) -> Double, through seconds: Double
    ) -> MicrophoneCheck.Result {
        var result = MicrophoneCheck.Result.listening
        for step in 0...Int((seconds * 100).rounded()) {
            let time = Double(step) / 100
            result = check.update(level: level(time), at: start + .milliseconds(step * 10))
        }
        return result
    }

    @Test func loudForJustUnder300msIsListening() {
        var check = MicrophoneCheck()
        #expect(run(&check, level: { _ in -30 }, through: 0.29) == .listening)
    }

    @Test func loudFor310msIsHeard() {
        var check = MicrophoneCheck()
        #expect(run(&check, level: { _ in -30 }, through: 0.31) == .heard)
    }

    @Test func heardHolds() {
        var check = MicrophoneCheck()
        _ = run(&check, level: { _ in -30 }, through: 0.31)
        #expect(check.update(level: -100, at: start + .seconds(10)) == .heard)
    }

    @Test func silenceFor5Point1sIsNoSound() {
        var check = MicrophoneCheck()
        #expect(run(&check, level: { _ in -70 }, through: 5.1) == .noSound)
    }

    @Test func oneShortSoundResetsTheSilenceButIsNotHeard() {
        var check = MicrophoneCheck()
        #expect(run(&check, level: { $0 == 2 ? -50 : -70 }, through: 5.1) == .listening)
    }
}
