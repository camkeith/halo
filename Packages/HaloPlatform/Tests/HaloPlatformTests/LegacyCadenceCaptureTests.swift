import Darwin
import Foundation
import Testing

@testable import HaloPlatform

/// The paired check's model of the old tap (add-capture-hub task 9.2), stepped: no pacing, no microphone.
@MainActor
struct LegacyCadenceCaptureTests {
    private let input = SyntheticInput(signal: { _ in 0.25 })

    @Test func tenCyclesOf480FramesHandOverOneBufferOf4800() throws {
        let capture = LegacyCadenceCapture(input: input)
        try capture.prepare()
        try capture.start()
        let base = mach_absolute_time()
        let period = SyntheticInput.ticks(seconds: 480 / 48_000)
        #expect(input.deliver(cycles: 9, samples: 480, hostTimes: { base + UInt64($0) * period }) == 9)
        #expect(capture.bufferSizes.isEmpty)
        #expect(capture.firstBufferHostTime == nil)
        #expect(input.deliver(cycles: 1, samples: 480, hostTimes: { _ in base + 9 * period }) == 1)
        #expect(capture.bufferSizes == [4_800])
        #expect(capture.firstBufferHostTime == base)
        capture.stop()
    }

    @Test func finishWaitsTheOldTailThenEndsWithEverySample() async throws {
        let capture = LegacyCadenceCapture(input: input)
        try capture.prepare()
        try capture.start()
        let recording = Recording(capture.beginRecording())
        input.deliver(cycles: 10, samples: 480)
        let begin = mach_absolute_time()
        let started = ContinuousClock.now
        await capture.finishRecording(through: begin)
        let samples = await recording.all()
        let elapsed = (try #require(recording.endedAt) - started) / .milliseconds(1)
        #expect(elapsed >= 100)
        #expect(elapsed < timingBudget(.seconds(1)) / .milliseconds(1))
        // 4,800 frames at 48 kHz are 1,600 samples at 16 kHz: a whole chunk once the converter is flushed.
        #expect(abs(samples.count - MicrophoneCapture.chunkSize) <= 2)
        #expect(samples.dropFirst(100).dropLast(100).allSatisfy { abs($0 - 0.25) < 0.01 })
        capture.stop()
    }

    @Test func stopTearsTheInputDownAndPrepareBuildsItAgain() throws {
        let capture = LegacyCadenceCapture(input: input)
        try capture.prepare()
        try capture.start()
        capture.stop()
        #expect(input.tearDowns == 1)
        #expect(!input.isRunning)
        try capture.prepare()
        #expect(input.builds.count == 2)
    }
}
