import AVFoundation
import HaloCore
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct MeetingAudioRenderTests {
    // Opposite signals cancel only when the two nodes render the same samples at the same instant. The
    // unmuted-track control also proves the mixer is reaching the render output.
    @Test(arguments: [Float(0.5), 1, 3])
    func mixedTracksStayAlignedAfterAnUnalignedSeek(rate: Float) throws {
        let sampleRate = SpeechAudioFormat.sampleRate
        let device = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        let output = MeetingEngineAudioOutput(offlineFormat: device)
        let samples: [Float] = (0..<(4 * sampleRate)).map { index in
            let phase = Double(index)
            let first = sin(phase / 5) * 0.2
            let second = cos(phase / 11) * 0.1
            return Float(first + second)
        }
        let me = DecryptedAudio(copying: samples)
        let others = DecryptedAudio(copying: samples.map { -$0 })
        let seek = 1_231
        let meBuffer = try #require(me.buffer(from: seek))
        let othersBuffer = try #require(others.buffer(from: seek))
        defer { output.stop() }
        output.rate = rate
        try output.schedule(me: meBuffer, others: othersBuffer) { _ in }
        try output.start()
        var mixedPeak: Float = 0
        try output.renderOffline(frames: 48_000) { mixedPeak = max(mixedPeak, self.peak($0)) }
        #expect(mixedPeak < 0.001)
        let played = try #require(output.playedFrames)
        #expect(abs(Double(played) - Double(rate) * Double(sampleRate)) <= 750)

        output.stop()
        output.setVolume(0, for: .others)
        try output.schedule(me: meBuffer, others: othersBuffer) { _ in }
        try output.start()
        var audiblePeak: Float = 0
        try output.renderOffline(frames: 48_000) { audiblePeak = max(audiblePeak, self.peak($0)) }
        #expect(audiblePeak > 0.05)
    }

    @Test func appendingAPartialPairWhilePlayingKeepsTheNodesInStep() throws {
        let sampleRate = SpeechAudioFormat.sampleRate
        let device = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        let output = MeetingEngineAudioOutput(offlineFormat: device)
        let tone = (0..<sampleRate).map { Float(sin(Double($0) / 5)) * 0.25 }
        let me = DecryptedAudio(copying: tone)
        let them = DecryptedAudio(copying: tone.map { -$0 })
        let finalCount = sampleRate / 4
        let finalMe = DecryptedAudio(copying: Array(repeating: 0, count: finalCount))
        let finalThem = DecryptedAudio(copying: Array(tone.prefix(finalCount)))
        defer { output.stop() }

        try output.schedule(me: #require(me.buffer(from: 0)), others: #require(them.buffer(from: 0))) { _ in }
        try output.start()
        var firstPeak: Float = 0
        try output.renderOffline(frames: 24_000) { firstPeak = max(firstPeak, self.peak($0)) }

        try output.schedule(
            me: #require(finalMe.buffer(from: 0)), others: #require(finalThem.buffer(from: 0))
        ) { _ in }
        try output.renderOffline(frames: 19_200) { firstPeak = max(firstPeak, self.peak($0)) }
        #expect(firstPeak < 0.001)
        var tailPeak: Float = 0
        try output.renderOffline(frames: 9_600) { tailPeak = max(tailPeak, self.peak($0)) }
        #expect(tailPeak > 0.05)
    }

    private func peak(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        return (0..<Int(buffer.frameLength)).map { abs(channel[$0]) }.max() ?? 0
    }
}
