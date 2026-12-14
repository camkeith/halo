import AVFoundation
import Testing

@testable import Halo

/// The position formula against the real player node, time pitch and mixer, rendered offline with no device
/// (add-transcript-player D8): the node counts recording frames before the time pitch, so the reported position is
/// rate times the rendered output, less the latency on the way to the ear, at any rate, after a seek and after a live
/// rate change. The bound is one 256-frame render quantum, so a formula that counts output frames or forgets the
/// latency fails.
@Suite @MainActor struct PlayerPositionRenderTests {
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    static let quantum = Double(EngineAudioOutput.offlineQuantum)

    /// A tone, silent before `silentFrames`.
    static func audio(silentFrames: Int = 0) -> DecryptedAudio {
        DecryptedAudio(
            copying: (0..<(16_000 * 30)).map { $0 < silentFrames ? 0 : Float(sin(Double($0) / 5)) * 0.5 })
    }

    func output(rate: Float, audio: DecryptedAudio) throws -> EngineAudioOutput {
        let output = EngineAudioOutput(offlineFormat: Self.format)
        output.rate = rate
        try output.play(try #require(audio.buffer(from: 0)), startFrame: 0) {}
        return output
    }

    /// `pulled` recording frames went into the time pitch by the last render; the position is that less the latency.
    func expectPosition(_ output: EngineAudioOutput, pulled: Double, rate: Float) throws {
        let played = Double(try #require(output.playedFrames))
        let expected = pulled - output.latency * 16_000 * Double(rate)
        #expect(
            abs(played - expected) <= Self.quantum * Double(rate) + 1,
            "played \(played) expected \(expected) latency \(output.latency)")
    }

    @Test(arguments: [Float(0.5), 1, 2, 3])
    func positionIsRateTimesRenderedFramesLessTheLatency(rate: Float) throws {
        let audio = Self.audio()
        let output = try output(rate: rate, audio: audio)
        #expect(output.latency > 0)
        try output.renderOffline(frames: 32_000)
        try expectPosition(output, pulled: Double(rate) * 32_000, rate: rate)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    @Test func afterASeekTheCountRestartsFromTheNewSegment() throws {
        let audio = Self.audio()
        let output = try output(rate: 1, audio: audio)
        try output.renderOffline(frames: 16_000)
        try output.play(try #require(audio.buffer(from: 80_000)), startFrame: 80_000) {}
        try output.renderOffline(frames: 16_000)
        try expectPosition(output, pulled: 16_000, rate: 1)
        output.stop()
    }

    @Test func aLiveRateChangeCountsBothParts() throws {
        let audio = Self.audio()
        let output = try output(rate: 1, audio: audio)
        try output.renderOffline(frames: 16_000)
        output.rate = 2
        try output.renderOffline(frames: 16_000)
        try expectPosition(output, pulled: 48_000, rate: 2)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    /// No position until the first frame is heard, so the playhead waits instead of running ahead and stepping back.
    @Test func nothingIsReportedBeforeTheFirstFrameIsHeard() throws {
        let audio = Self.audio()
        let output = try output(rate: 1, audio: audio)
        try output.renderOffline(frames: Int(Self.quantum))
        #expect(output.playedFrames == nil)
        output.stop()
        withExtendedLifetime(audio) {}
    }

    /// The latency is the real one: when the tone that starts 1 s into the recording comes out, the position is 1 s.
    @Test(arguments: [Float(0.5), 1, 2, 3])
    func thePositionIsWhereTheSoundIs(rate: Float) throws {
        let audio = Self.audio(silentFrames: 16_000)
        let output = try output(rate: rate, audio: audio)
        var heardAt: Int?
        try output.renderOffline(frames: 48_000) { buffer in
            guard heardAt == nil, let samples = buffer.floatChannelData?[0] else { return }
            let peak = (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
            if peak > 0.1 { heardAt = output.playedFrames }
        }
        let heard = Double(try #require(heardAt))
        // 40 ms of what is heard, well under a word.
        #expect(abs(heard - 16_000) <= 0.04 * 16_000 * Double(rate), "heard at \(heard) latency \(output.latency)")
        print("ONSET rate=\(rate) heard=\(heard) latency=\(output.latency)")
        output.stop()
        withExtendedLifetime(audio) {}
    }
}
