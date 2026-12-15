import AVFoundation
import Testing

@testable import Halo

/// The position formula against the real player node, time pitch and mixer, rendered offline with no device
/// (add-transcript-player D8): the node counts recording frames before the time pitch, which reads ahead of what it
/// plays, so the reported position must be rate times the rendered output at any rate, after a seek and after a live
/// rate change. The bounds are a render quantum or 20 ms of the recording, so a formula that counts output frames or
/// forgets the read-ahead fails.
@Suite @MainActor struct PlayerPositionRenderTests {
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    /// What a Mac's output runs at.
    static let device = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
    static let quantum = Double(EngineAudioOutput.offlineQuantum)

    /// A tone, silent before `silentFrames`.
    static func audio(silentFrames: Int = 0) -> DecryptedAudio {
        DecryptedAudio(
            copying: (0..<(16_000 * 30)).map { $0 < silentFrames ? 0 : Float(sin(Double($0) / 5)) * 0.5 })
    }

    func output(rate: Float, audio: DecryptedAudio, format: AVAudioFormat = format) throws -> EngineAudioOutput {
        let output = EngineAudioOutput(offlineFormat: format)
        output.rate = rate
        try output.play(try #require(audio.buffer(from: 0)), startFrame: 0) {}
        return output
    }

    func expectPosition(_ output: EngineAudioOutput, _ expected: Double, within bound: Double) throws {
        let played = Double(try #require(output.playedFrames))
        #expect(abs(played - expected) <= bound, "played \(played) expected \(expected)")
    }

    @Test(arguments: [Float(0.5), 1, 2, 3])
    func positionIsRateTimesRenderedFrames(rate: Float) throws {
        let audio = Self.audio()
        let output = try output(rate: rate, audio: audio)
        try output.renderOffline(frames: 32_000)
        try expectPosition(output, Double(rate) * 32_000, within: Self.quantum * Double(rate) + 1)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    @Test(arguments: [Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2, 3])
    func positionHoldsAtTheDevicesSampleRate(rate: Float) throws {
        let audio = Self.audio()
        let output = try output(rate: rate, audio: audio, format: Self.device)
        // 375 quanta are 2 s.
        try output.renderOffline(frames: 96_000)
        try expectPosition(output, Double(rate) * 32_000, within: 320)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    @Test func aLiveRateChangeCountsBothParts() throws {
        let audio = Self.audio()
        let output = try output(rate: 1, audio: audio)
        try output.renderOffline(frames: 16_000)
        output.rate = 3
        try output.renderOffline(frames: 16_000)
        try expectPosition(output, 64_000, within: Self.quantum * 3 + 1)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    /// A seek starts the count again, also after the speed changed: without the unit's reset the count is off by up to
    /// two seconds there.
    @Test(arguments: [(Float(1), Float(1)), (1, 3), (3, 1)])
    func afterASeekTheCountRestartsFromTheNewSegment(first: Float, second: Float) throws {
        let audio = Self.audio()
        let output = try output(rate: first, audio: audio, format: Self.device)
        try output.renderOffline(frames: 48_000)
        output.rate = second
        try output.renderOffline(frames: 9_600)
        try output.play(try #require(audio.buffer(from: 80_000)), startFrame: 80_000) {}
        try output.renderOffline(frames: 96_000)
        try expectPosition(output, Double(second) * 32_000, within: 320)
        output.stop()
    }

    /// No position until the first frame is heard, so the playhead waits instead of running ahead and stepping back.
    @Test func thePositionStartsAtTheFirstFrameHeard() throws {
        let audio = Self.audio()
        let output = try output(rate: 1, audio: audio)
        try output.renderOffline(frames: Int(Self.quantum))
        #expect((output.playedFrames ?? 0) <= Int(Self.quantum))
        output.stop()
        withExtendedLifetime(audio) {}
    }

    /// The read-ahead is the real one: when the tone that starts 1 s into the recording comes out, the position is 1 s.
    @Test(arguments: [Float(0.5), 1, 2, 3])
    func thePositionIsWhereTheSoundIs(rate: Float) throws {
        let audio = Self.audio(silentFrames: 16_000)
        let output = try output(rate: rate, audio: audio, format: Self.device)
        var heardAt: Int?
        try output.renderOffline(frames: 144_000) { buffer in
            guard heardAt == nil, let samples = buffer.floatChannelData?[0] else { return }
            let peak = (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
            if peak > 0.1 { heardAt = output.playedFrames }
        }
        // 30 ms of the recording, well under a word.
        #expect(abs(Double(try #require(heardAt)) - 16_000) <= 480, "heard at \(heardAt ?? -1)")
        output.stop()
        withExtendedLifetime(audio) {}
    }
}
