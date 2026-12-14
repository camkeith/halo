import AVFoundation
import Testing

@testable import Halo

/// The position formula against the real player node, time pitch and mixer, rendered offline with no device
/// (add-transcript-player D8): the node counts recording frames before the time pitch, so the reported position is
/// rate times the rendered output, less the unit's latency, at any rate, after a seek and after a live rate change.
@Suite @MainActor struct PlayerPositionRenderTests {
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    static let quantum = 4_096

    func output(rate: Float, startFrame: Int = 0) throws -> (EngineAudioOutput, DecryptedAudio) {
        let output = EngineAudioOutput(offlineFormat: Self.format)
        output.rate = rate
        let audio = DecryptedAudio(copying: (0..<(16_000 * 30)).map { Float(sin(Double($0) / 20)) * 0.3 })
        let buffer = try #require(audio.buffer(from: startFrame))
        try output.play(buffer, startFrame: startFrame) {}
        return (output, audio)
    }

    func expectNear(_ played: Int?, _ expected: Double, rate: Float) {
        guard let played else {
            Issue.record("no position while rendering")
            return
        }
        // One render quantum of output, at the rate, plus the latency the formula already subtracts.
        let tolerance = Double(Self.quantum) * Double(rate) + 16_000 * 0.2
        #expect(abs(Double(played) - expected) <= tolerance, "played \(played) expected \(expected)")
    }

    @Test(arguments: [Float(0.5), 2, 3])
    func positionIsRateTimesRenderedFrames(rate: Float) throws {
        let (output, audio) = try output(rate: rate)
        try output.renderOffline(frames: 32_000)
        expectNear(output.playedFrames, Double(rate) * 32_000, rate: rate)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    @Test func afterASeekTheCountRestartsFromTheNewSegment() throws {
        let (output, audio) = try output(rate: 1)
        try output.renderOffline(frames: 16_000)
        let buffer = try #require(audio.buffer(from: 80_000))
        try output.play(buffer, startFrame: 80_000) {}
        try output.renderOffline(frames: 16_000)
        expectNear(output.playedFrames, 16_000, rate: 1)
        output.stop()
    }

    @Test func aLiveRateChangeCountsBothParts() throws {
        let (output, audio) = try output(rate: 1)
        try output.renderOffline(frames: 16_000)
        output.rate = 2
        try output.renderOffline(frames: 16_000)
        expectNear(output.playedFrames, 48_000, rate: 2)
        output.stop()
        withExtendedLifetime(audio) {}
    }
}
