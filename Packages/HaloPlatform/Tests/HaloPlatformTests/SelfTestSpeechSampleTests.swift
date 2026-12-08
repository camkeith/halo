import AVFoundation
import Foundation
import HaloCore
import HaloPlatform
import Testing
import os

/// The speech self-test's synthesized sample (add-model-self-test D3, D14) against a fake synthesizer; one real
/// synthesis test is opt-in and never runs in CI.
@MainActor
struct SelfTestSpeechSampleTests {
    nonisolated private static let sourceRate = 22_050.0
    private static let padSamples = 4_800

    /// A 22,050 Hz mono Float32 buffer of `frames` frames of a tone; zero frames is the end of the stream.
    nonisolated private static func buffer(frames: Int) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sourceRate, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1)))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames {
            buffer.floatChannelData![0][index] = Float(sin(Double(index) * 0.05)) * 0.5
        }
        return buffer
    }

    /// Delivers `chunks` buffers of `frames` frames, then each of `ends` zero-length buffers, from a background
    /// queue; records whether any callback ran on the main thread.
    private static func fake(
        chunks: Int, frames: Int = 4_410, ends: Int = 1, onMain: OSAllocatedUnfairLock<Bool>? = nil
    ) -> SelfTestSpeechSample.Synthesize {
        SelfTestSpeechSample.Synthesize { _, deliver in
            DispatchQueue.global().async {
                for _ in 0..<chunks {
                    onMain?.withLock { $0 = $0 || Thread.isMainThread }
                    deliver(buffer(frames: frames))
                }
                for _ in 0..<ends {
                    onMain?.withLock { $0 = $0 || Thread.isMainThread }
                    deliver(buffer(frames: 0))
                }
            }
            return NSObject()
        }
    }

    @Test("converts to 16 kHz with padding at both ends")
    func convertsAndPads() async throws {
        let chunks = 15
        let frames = 4_410
        let samples = try await SelfTestSpeechSample.make(synthesize: Self.fake(chunks: chunks, frames: frames))
        let expected = Double(chunks * frames) * 16_000 / Self.sourceRate + Double(2 * Self.padSamples)
        #expect(abs(Double(samples.count) - expected) <= expected * 0.01)
        #expect(samples.prefix(Self.padSamples).allSatisfy { $0 == 0 })
        #expect(samples.suffix(Self.padSamples).allSatisfy { $0 == 0 })
        let speech = samples.dropFirst(Self.padSamples).dropLast(Self.padSamples)
        #expect(speech.contains { abs($0) > 0.1 })
    }

    @Test("callback off the main thread resumes once")
    func callbackOffTheMainThreadResumesOnce() async throws {
        let onMain = OSAllocatedUnfairLock(initialState: false)
        let samples = try await SelfTestSpeechSample.make(synthesize: Self.fake(chunks: 5, ends: 2, onMain: onMain))
        #expect(onMain.withLock { $0 } == false)
        #expect(samples.count > 2 * Self.padSamples)
        // The second end-of-stream buffer arrives after the resume; a double resume would trap here.
        try await Task.sleep(for: .milliseconds(100))
    }

    @Test("noVoice surfaces as an error")
    func noVoice() async {
        let synthesize = SelfTestSpeechSample.Synthesize { _, _ in throw SelfTestSampleError.noVoice }
        await #expect(throws: SelfTestSampleError.noVoice) {
            try await SelfTestSpeechSample.make(synthesize: synthesize)
        }
    }

    @Test("no frames surfaces as empty")
    func empty() async {
        await #expect(throws: SelfTestSampleError.empty) {
            try await SelfTestSpeechSample.make(synthesize: Self.fake(chunks: 0))
        }
    }

    @Test("no end of stream surfaces as timedOut")
    func timedOut() async {
        let silent = SelfTestSpeechSample.Synthesize { _, _ in NSObject() }
        await #expect(throws: SelfTestSampleError.timedOut) {
            try await SelfTestSpeechSample.make(synthesize: silent, ceiling: .milliseconds(50))
        }
    }

    @Test(
        "system sample is 2.5 to 7 s at 16 kHz",
        .enabled(
            if: ProcessInfo.processInfo.environment["HALO_SYNTH_TESTS"] == "1"
                || ProcessInfo.processInfo.environment["TEST_RUNNER_HALO_SYNTH_TESTS"] == "1"))
    func systemSample() async throws {
        let samples = try await SelfTestSpeechSample.make()
        let seconds = Double(samples.count) / Double(SpeechAudioFormat.sampleRate)
        // The duration only, for the change's Records (task 10.3); never the audio.
        print("selfTest sample seconds=\(String(format: "%.2f", seconds))")
        #expect((2.5...7).contains(seconds))
        let rms = (samples.reduce(0) { $0 + Double($1 * $1) } / Double(samples.count)).squareRoot()
        #expect(rms > 0.01)
    }
}
