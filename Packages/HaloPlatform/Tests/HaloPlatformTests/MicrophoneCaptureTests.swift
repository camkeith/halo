import AVFoundation
import Foundation
import Testing

@testable import HaloPlatform

/// Pure math and conversion only: no test starts the microphone.
struct MicrophoneCaptureTests {
    private func sine(frequency: Double, sampleRate: Double, count: Int) -> [Float] {
        (0..<count).map { Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    @Test func fullScaleSineIsMinus3dBFS() {
        let samples = sine(frequency: 1_000, sampleRate: 48_000, count: 48_000)
        let level = MicrophoneCapture.dBFS(rms: MicrophoneCapture.rms(samples))
        #expect(abs(level - -3.01) < 0.1)
    }

    @Test func silenceIsTheFloor() {
        #expect(MicrophoneCapture.dBFS(rms: MicrophoneCapture.rms([Float](repeating: 0, count: 1_024))) == -100)
        #expect(MicrophoneCapture.rms([Float]()) == 0)
    }

    @Test func smoothingRisesFasterThanItFalls() {
        let rise = MicrophoneCapture.smooth(previous: -60, target: -20, dt: 0.01) - -60
        let fall = -20 - MicrophoneCapture.smooth(previous: -20, target: -60, dt: 0.01)
        #expect(rise > 0)
        #expect(fall > 0)
        #expect(rise > fall)
        #expect(MicrophoneCapture.smooth(previous: -100, target: -100, dt: 0.02) == -100)
    }

    @Test func oneSecondOf48kHzStereoBecomes16kMono() throws {
        let left = sine(frequency: 440, sampleRate: 48_000, count: 48_000)
        let right = sine(frequency: 660, sampleRate: 48_000, count: 48_000)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let converter = try #require(MicrophoneCapture.makeConverter(from: format))
        var samples: [Float] = []
        for start in stride(from: 0, to: 48_000, by: 1_024) {
            let end = min(start + 1_024, 48_000)
            let buffer = try #require(
                MicrophoneCapture.makeBuffer(
                    channels: [Array(left[start..<end]), Array(right[start..<end])], sampleRate: 48_000))
            samples += MicrophoneCapture.convert(buffer, using: converter)
        }
        samples += MicrophoneCapture.flush(converter)
        #expect(abs(samples.count - 16_000) <= 32)
        #expect(converter.outputFormat.channelCount == 1)
        #expect(converter.outputFormat.sampleRate == 16_000)
    }

    @Test func validateRejectsEmptyFormats() {
        #expect(throws: MicrophoneCaptureError.noInputDevice) {
            try MicrophoneCapture.validate(sampleRate: 0, channelCount: 1)
        }
        #expect(throws: MicrophoneCaptureError.noInputDevice) {
            try MicrophoneCapture.validate(sampleRate: 48_000, channelCount: 0)
        }
        #expect(throws: Never.self) {
            try MicrophoneCapture.validate(sampleRate: 48_000, channelCount: 1)
        }
    }
}
