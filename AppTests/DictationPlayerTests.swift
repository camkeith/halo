import AVFoundation
import HaloCore
import Testing

@testable import Halo

/// Replay (add-dictation-history D8) through a recording output, so no `AVAudioEngine` starts, and a test clock.
@Suite @MainActor struct DictationPlayerTests {
    @MainActor final class FakeOutput: DictationAudioOutput {
        var calls: [String] = []
        var played: Double? = 0
        var finished: (@MainActor () -> Void)?

        func play(_ buffer: AVAudioPCMBuffer, finished: @escaping @MainActor () -> Void) throws {
            calls.append("play")
            self.finished = finished
        }
        func pause() { calls.append("pause") }
        func resume() throws { calls.append("resume") }
        func stop() { calls.append("stop") }
        var playedSeconds: Double? { played }
    }

    let clock = TestClock()
    let output = FakeOutput()

    func makePlayer() -> DictationPlayer { DictationPlayer(output: output, clock: clock) }

    /// Moves the clock one tick once the ticker is waiting, and waits for `position` to reach `expected`.
    func tick(_ player: DictationPlayer, to expected: Double) async {
        #expect(await eventually { clock.sleepers == 1 })
        output.played = expected
        clock.advance(by: DictationPlayer.tick)
        #expect(await eventually { player.position == expected })
    }

    @Test func oneSecondBuildsSixteenThousandFramesOfMonoFloat() throws {
        let buffer = try #require(DictationPlayer.buffer(from: [Float](repeating: 0.25, count: 16_000)))
        #expect(buffer.frameLength == 16_000)
        #expect(buffer.format.sampleRate == 16_000)
        #expect(buffer.format.channelCount == 1)
        #expect(buffer.format.commonFormat == .pcmFormatFloat32)
        #expect(buffer.floatChannelData?[0][15_999] == 0.25)
        #expect(DictationPlayer.buffer(from: []) == nil)
    }

    @Test func stopResetsThePosition() async {
        let player = makePlayer()
        player.play(id: "a", samples: [Float](repeating: 0, count: 48_000))
        #expect(player.isPlaying && player.loadedID == "a" && player.duration == 3)
        await tick(player, to: 0.1)
        await tick(player, to: 0.2)
        player.stop()
        #expect(player.position == 0)
        #expect(player.spokenPosition == 0)
        #expect(player.loadedID == nil && !player.isPlaying)
        #expect(output.calls.last == "stop")
    }

    @Test func accessibilityValueChangesAtMostTwiceASecond() async {
        let player = makePlayer()
        player.play(id: "a", samples: [Float](repeating: 0, count: 20 * 16_000))
        var spokenChanges = 0
        var positionChanges = 0
        var spoken = player.spokenPosition
        // Worst case: the output jumps a whole second every tick, so an unthrottled value would change every tick.
        for second in 1...10 {
            let before = player.position
            await tick(player, to: Double(second))
            if player.position != before { positionChanges += 1 }
            if player.spokenPosition != spoken {
                spokenChanges += 1
                spoken = player.spokenPosition
            }
        }
        #expect(positionChanges == 10)
        #expect(spokenChanges <= 2)
        #expect(spokenChanges >= 1)
        player.stop()
    }

    @Test func theOutputSeamRecordsPlayPauseResumeAndStop() async {
        let player = makePlayer()
        player.play(id: "a", samples: [Float](repeating: 0, count: 16_000))
        player.pause()
        #expect(!player.isPlaying && player.loadedID == "a")
        player.play(id: "a", samples: [Float](repeating: 0, count: 16_000))
        #expect(player.isPlaying)
        player.play(id: "b", samples: [Float](repeating: 0, count: 16_000))
        #expect(player.loadedID == "b")
        player.stop()
        #expect(output.calls == ["play", "pause", "resume", "stop", "play", "stop"])
    }

    @Test func playingToTheEndStopsAndALateCompletionIsIgnored() async {
        let player = makePlayer()
        player.play(id: "a", samples: [Float](repeating: 0, count: 16_000))
        let first = output.finished
        player.play(id: "b", samples: [Float](repeating: 0, count: 16_000))
        first?()
        #expect(player.loadedID == "b" && player.isPlaying)
        output.finished?()
        #expect(player.loadedID == nil && !player.isPlaying && player.position == 0)
    }
}
