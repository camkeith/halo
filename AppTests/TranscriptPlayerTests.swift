import AVFoundation
import AppKit
import Foundation
import HaloCore
import HaloData
import Testing

@testable import Halo

/// The transcript player (add-transcript-player D8, D9) through a recording output, so no `AVAudioEngine` starts, a
/// test clock and a private defaults suite.
@Suite @MainActor struct TranscriptPlayerTests {
    @MainActor final class FakeOutput: TranscriptAudioOutput {
        var calls: [String] = []
        var played: Int? = 0
        var startFrames: [Int] = []
        var finished: (@MainActor () -> Void)?
        var rate: Float = 1
        var onInterruption: (@MainActor () -> Void)?

        func play(_ buffer: AVAudioPCMBuffer, startFrame: Int, finished: @escaping @MainActor () -> Void) throws {
            calls.append("play")
            startFrames.append(startFrame)
            self.finished = finished
        }
        func pause() { calls.append("pause") }
        func stop() { calls.append("stop") }
        var playedFrames: Int? { played }
    }

    let clock = TestClock()
    let output = FakeOutput()
    let defaults: UserDefaults

    init() {
        let suite = "TranscriptPlayerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func makePlayer() -> TranscriptPlayer { TranscriptPlayer(output: output, clock: clock, defaults: defaults) }

    func audio(seconds: Double) -> DecryptedAudio {
        DecryptedAudio(copying: [Float](repeating: 0.25, count: Int(seconds * 16_000)))
    }

    /// Moves the clock one tick once the ticker is waiting, and waits for `position` to reach `expected`.
    func tick(_ player: TranscriptPlayer, toFrame frames: Int, expected: Double) async {
        #expect(await eventually { clock.sleepers == 1 })
        output.played = frames
        clock.advance(by: TranscriptPlayer.tick)
        #expect(await eventually { abs(player.position - expected) < 0.0001 })
    }

    @Test func aBufferIsANoCopyViewOfTheSamples() throws {
        let audio = audio(seconds: 1)
        let buffer = try #require(audio.buffer(from: 4_000))
        #expect(buffer.frameLength == 12_000)
        #expect(buffer.format.sampleRate == 16_000)
        #expect(buffer.format.channelCount == 1)
        #expect(buffer.format.commonFormat == .pcmFormatFloat32)
        let base = try #require(audio.samples.baseAddress)
        #expect(buffer.floatChannelData?[0] == base + 4_000)
        #expect(audio.buffer(from: 16_000) == nil)
        audio.unload()
        #expect(audio.buffer(from: 0) == nil)
        #expect(audio.withSamples(in: 0..<10) { Array($0) } == nil)
    }

    @Test func unloadZeroesTheSamplesAndRemembersThePosition() async {
        let player = makePlayer()
        let audio = audio(seconds: 3)
        player.load(id: "a", kind: .dictation, audio: audio)
        player.play()
        #expect(player.isPlaying && player.isEngaged && player.duration == 3)
        await tick(player, toFrame: 1_600, expected: 0.1)
        player.unload()
        #expect(audio.isUnloaded)
        #expect(player.loadedID == nil && !player.isPlaying && player.position == 0)
        #expect(output.calls.last == "stop")
        player.load(id: "a", kind: .dictation, audio: self.audio(seconds: 3))
        #expect(player.position == 0.1)
        #expect(player.isEngaged)
    }

    @Test func seekingWhilePlayingSchedulesFromTheTargetFrame() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        player.play()
        player.seek(to: 2.5)
        #expect(output.startFrames == [0, 40_000])
        #expect(player.position == 2.5)
        player.pause()
        player.seek(to: 1)
        #expect(output.startFrames.count == 2)
        #expect(player.position == 1)
        player.play()
        #expect(output.startFrames.last == 16_000)
    }

    @Test func aLateCompletionOfAnEarlierSegmentIsIgnored() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 2))
        player.play()
        let first = output.finished
        player.seek(to: 1)
        first?()
        #expect(player.isPlaying)
        output.finished?()
        #expect(!player.isPlaying && player.position == 0 && !player.isEngaged)
        #expect(player.loadedID == "a")
    }

    @Test func aScrubResumesOnlyWhenNothingElsePausedMeanwhile() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        player.play()
        player.scrubbing(true)
        #expect(!player.isPlaying)
        player.scrubbing(false)
        #expect(player.isPlaying)

        // A dictation starts during the drag: nothing plays into the microphone when the mouse is released.
        player.scrubbing(true)
        player.pause()
        player.scrubbing(false)
        #expect(!player.isPlaying)

        player.play()
        player.scrubbing(true)
        player.load(id: "b", kind: .dictation, audio: audio(seconds: 4))
        player.scrubbing(false)
        #expect(!player.isPlaying)
    }

    /// Faster from the list, before any recording is loaded, steps from the remembered speed.
    @Test func theRememberedSpeedAppliesBeforeALoad() {
        defaults.set(PlaybackSpeed.oneAndAHalf.rate, forKey: PlaybackKind.dictation.speedDefaultsKey)
        let player = makePlayer()
        #expect(player.speed == .oneAndAHalf)
        player.faster()
        #expect(player.speed == .oneAndThreeQuarters)
    }

    @Test func theSpeedIsRememberedPerKindAndAppliesLive() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 1))
        player.setSpeed(.oneAndAHalf)
        #expect(output.rate == 1.5)
        player.faster()
        #expect(player.speed == .oneAndThreeQuarters)
        player.load(id: "b", kind: .meeting, audio: audio(seconds: 1))
        #expect(player.speed == .normal)
        player.load(id: "c", kind: .dictation, audio: audio(seconds: 1))
        #expect(player.speed == .oneAndThreeQuarters)
        #expect(output.rate == 1.75)
        defaults.set(9.0, forKey: PlaybackKind.dictation.speedDefaultsKey)
        player.load(id: "d", kind: .dictation, audio: audio(seconds: 1))
        #expect(player.speed == .normal)
    }

    @Test func positionTracksRecordingTimeAtAnyRate() async {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 10))
        player.setSpeed(.double)
        player.seek(to: 2)
        player.play()
        await tick(player, toFrame: 3_200, expected: 2.2)
    }

    @Test func aWordClickWhilePausedMovesOnlyThePlayhead() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        player.seekToWord(at: 1.5, play: false)
        #expect(!player.isPlaying && player.armedFromWord && player.position == 1.5)
        #expect(output.calls.isEmpty)
        player.play()
        #expect(output.startFrames == [24_000])
        #expect(!player.armedFromWord)
        player.seekToWord(at: 0.5, play: true)
        #expect(output.startFrames == [24_000, 8_000])
    }

    @Test func scrubbingPausesAndResumes() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        player.play()
        player.scrubbing(true)
        #expect(!player.isPlaying)
        player.seek(to: 3)
        player.scrubbing(false)
        #expect(player.isPlaying)
        #expect(output.startFrames.last == 48_000)
    }

    @Test func anOutputInterruptionPauses() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 2))
        player.play()
        output.onInterruption?()
        #expect(!player.isPlaying && player.loadedID == "a")
    }

    @Test func systemSleepPausesAndKeepsThePosition() {
        let center = NotificationCenter()
        let player = TranscriptPlayer(output: output, clock: clock, defaults: defaults, sleepCenter: center)
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        player.seek(to: 2)
        player.play()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(!player.isPlaying)
        #expect(player.position >= 2 && player.position < 2.5)
        #expect(output.calls.last == "pause")
    }

    @Test func resetSpeedsForgetsEveryKind() {
        let player = makePlayer()
        player.load(id: "a", kind: .meeting, audio: audio(seconds: 1))
        player.setSpeed(.double)
        player.load(id: "b", kind: .dictation, audio: audio(seconds: 1))
        player.setSpeed(.triple)
        player.resetSpeeds()
        #expect(player.speed == .normal && output.rate == 1)
        for kind in PlaybackKind.allCases { #expect(defaults.object(forKey: kind.speedDefaultsKey) == nil) }
    }

    /// The output's latency (Bluetooth) holds the playhead at the start of the segment until it is heard.
    @Test func thePositionWaitsUntilTheSegmentIsHeard() async {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 10))
        player.seek(to: 2)
        output.played = nil
        player.play()
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: TranscriptPlayer.tick)
        #expect(await eventually { clock.sleepers == 1 })
        #expect(player.playbackPosition == 2)
        await tick(player, toFrame: 1_600, expected: 2.1)
        #expect(player.playbackPosition >= 2.1)
    }

    /// Every word's own start finds that word: `Int(1.001 * 1000)` is 1000.
    @Test func aWordsStartFindsThatWord() throws {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 4))
        let words = (0..<300).map {
            TranscriptWord(text: "word\($0)", startMilliseconds: 1_000 + $0 * 7, endMilliseconds: 1_006 + $0 * 7)
        }
        let text = words.map(\.text).joined(separator: " ")
        player.setTimeline(WordTimeline(shownText: text, words: words, language: .en), for: "a")
        let timeline = try #require(player.timeline)
        var seconds = 0.0
        for entry in timeline.entries {
            seconds = try #require(player.wordStart(from: seconds, forward: true))
            #expect(player.wordStart(at: entry.range.location) == seconds)
            #expect(player.readingHighlight(at: seconds)?.current == entry.range)
        }
        #expect(player.wordStart(from: seconds, forward: true) == nil)
        for _ in timeline.entries.dropFirst() {
            seconds = try #require(player.wordStart(from: seconds, forward: false))
        }
        #expect(seconds == 1)
    }

    @Test func thePlaybackSourceServesTheRowAndTheText() {
        let player = makePlayer()
        player.load(id: "a", kind: .dictation, audio: audio(seconds: 2))
        #expect(player.waveformLevels(columns: 10).isEmpty)
        player.setEnvelope(WaveformEnvelope(peaks: [Float](repeating: 0.5, count: 200)), for: "a")
        #expect(player.waveformLevels(columns: 10).count == 10)
        player.setEnvelope(WaveformEnvelope(peaks: [1]), for: "other")
        #expect(player.waveformLevels(columns: 10).count == 10)
        #expect(!player.rulerTicks(width: 300).isEmpty)
        let words = [
            TranscriptWord(text: "send", startMilliseconds: 0, endMilliseconds: 400),
            TranscriptWord(text: "it", startMilliseconds: 400, endMilliseconds: 700),
        ]
        player.setTimeline(WordTimeline(shownText: "Send it.", words: words, language: .en), for: "a")
        #expect(player.wordStart(at: 5) == 0.4)
        #expect(player.readingHighlight(at: 0.5)?.current == NSRange(location: 5, length: 2))
        #expect(player.spokenWords(near: 0.2).isEmpty == false)
    }
}
