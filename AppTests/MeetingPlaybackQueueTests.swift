import AVFoundation
import HaloCore
import HaloData
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct MeetingPlaybackQueueTests {
    private actor Source: MeetingPlaybackReading {
        let sampleCount: Int
        private let heldAt: Int?
        private var release: CheckedContinuation<Void, Never>?
        private var latest: DecryptedSamples?
        private(set) var reads: [MeetingTrack: [Range<Int>]] = [:]
        private var _isWaiting = false

        init(sampleCount: Int, holdAt: Int? = nil) {
            self.sampleCount = sampleCount
            heldAt = holdAt
        }

        var isWaiting: Bool { _isWaiting }
        var lastRead: DecryptedSamples? { latest }

        func read(track: MeetingTrack, at start: Int, count: Int) async throws -> DecryptedSamples {
            if track == .others, start == heldAt {
                _isWaiting = true
                await withCheckedContinuation { release = $0 }
                _isWaiting = false
            }
            reads[track, default: []].append(start..<(start + count))
            let signal: Float = track == .me ? 0.5 : -0.5
            let samples = DecryptedSamples(copying: Array(repeating: signal, count: count))
            latest = samples
            return samples
        }

        func resumeRead() {
            release?.resume()
            release = nil
        }
    }

    private final class Output: MeetingAudioOutput {
        struct Scheduled {
            let me: AVAudioPCMBuffer
            let others: AVAudioPCMBuffer
            let finish: @MainActor @Sendable (MeetingTrack) -> Void

            var holdsAudio: Bool {
                (me.floatChannelData?[0][0] ?? 0) != 0 || (others.floatChannelData?[0][0] ?? 0) != 0
            }
        }

        var rate: Float = 1
        var playedFrames: Int?
        var onInterruption: (@MainActor () -> Void)?
        private(set) var scheduled: [Scheduled] = []
        private(set) var playCalls = 0
        var beforeStop: (() -> Void)?
        var failSchedule = false

        func setVolume(_ volume: Float, for track: MeetingTrack) {}

        func schedule(
            me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
            finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
        ) throws {
            scheduled.append(Scheduled(me: me, others: others, finish: finished))
            if failSchedule { throw MeetingPlaybackError.invalidBuffer }
        }

        func start() throws { playCalls += 1 }

        func stop() {
            beforeStop?()
            scheduled.removeAll()
            playedFrames = nil
        }
    }

    private func wait(_ condition: () async -> Bool) async throws {
        let until = ContinuousClock.now + waitLimit(.seconds(4))
        while !(await condition()), ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
        let satisfied = await condition()
        try #require(satisfied)
    }

    @Test func silencesUseUnionOfSpeechAndKeepBothEdges() {
        let hz = SpeechAudioFormat.sampleRate
        let plan = MeetingSilences(
            speech: [4 * hz..<6 * hz, 2 * hz..<5 * hz, (8 * hz - 1)..<9 * hz], sampleCount: 11 * hz)
        #expect(plan.gaps == [hz / 2..<3 * hz / 2, 19 * hz / 2..<21 * hz / 2])
        #expect(plan.label == "Skip Silences · saves under 1 min")
        #expect(MeetingSilences(speech: [], sampleCount: hz * 40).gaps.isEmpty)
        #expect(MeetingSilences(speech: [hz * 4..<hz * 6], sampleCount: hz * 3).gaps.isEmpty)
        let long = MeetingSilences(speech: [hz * 331..<hz * 400], sampleCount: hz * 332)
        #expect(long.label == "Skip Silences · saves 6 min")
    }

    @Test(arguments: [Float(0.5), 1, 3])
    func pairedReadsAndPlayheadJumpTogether(rate: Float) async throws {
        let hz = SpeechAudioFormat.sampleRate
        let source = Source(sampleCount: hz * 6)
        let plan = MeetingSilences(speech: [hz * 2..<hz * 3], sampleCount: source.sampleCount)
        let output = Output()
        let player = MeetingPlaybackQueue(output: output)
        defer { player.stop() }
        player.rate = rate
        player.play(source, from: 0, skipping: plan)
        try await wait { output.scheduled.count == 4 }
        let ranges: [Range<Int>] = [0..<hz / 2, 3 * hz / 2..<5 * hz / 2, 5 * hz / 2..<7 * hz / 2, 11 * hz / 2..<6 * hz]
        let reads = await source.reads
        #expect(reads[.me] == ranges)
        #expect(reads[.others] == ranges)
        output.playedFrames = hz / 2 - 1
        #expect(player.playhead == hz / 2 - 1)
        output.playedFrames = hz / 2
        #expect(player.playhead == 3 * hz / 2)
        output.playedFrames = 5 * hz / 2
        #expect(player.playhead == 11 * hz / 2)
        let old = output.scheduled
        player.play(source, from: hz, skipping: plan)
        #expect(old.allSatisfy { !$0.holdsAudio })
        try await wait { output.scheduled.count == 3 }
        output.playedFrames = 0
        #expect(player.playhead == 3 * hz / 2)
        output.playedFrames = 2 * hz
        #expect(player.playhead == 11 * hz / 2)
        player.play(source, from: hz)
        try await wait { output.scheduled.count == 5 }
        output.playedFrames = 0
        #expect(player.playhead == hz)
    }

    @Test func tenPairsWaitForBothLanesAndStopBeforeWiping() async throws {
        let sampleRate = SpeechAudioFormat.sampleRate
        let output = Output()
        let player = MeetingPlaybackQueue(output: output)
        defer { player.stop() }
        player.play(Source(sampleCount: sampleRate * 15), from: 0)
        try await wait { output.scheduled.count == 10 }
        #expect(output.playCalls == 1)

        let first = try #require(output.scheduled.first)
        first.finish(.me)
        first.finish(.me)
        #expect(first.holdsAudio)
        #expect(output.scheduled.count == 10)
        first.finish(.others)
        #expect(!first.holdsAudio)
        try await wait { output.scheduled.count == 11 }

        let outstanding = Array(output.scheduled.dropFirst())
        output.beforeStop = { #expect(outstanding.allSatisfy { $0.holdsAudio }) }
        player.stop()
        output.beforeStop = nil
        #expect(outstanding.allSatisfy { !$0.holdsAudio })
        outstanding.last?.finish(.others)
        outstanding.last?.finish(.me)
        #expect(output.scheduled.isEmpty)
    }

    @Test func seekingWipesTheReadInProgressAndDiscardsItsLateResult() async throws {
        let sampleRate = SpeechAudioFormat.sampleRate
        let output = Output()
        let player = MeetingPlaybackQueue(output: output)
        let source = Source(sampleCount: sampleRate * 8, holdAt: 0)
        player.play(source, from: 0)
        try await wait { await source.isWaiting }
        let staleMe = try #require(await source.lastRead)
        player.play(source, from: 1_234)
        #expect(staleMe.isUnloaded)
        #expect(output.scheduled.isEmpty)
        await source.resumeRead()
        defer { player.stop() }
        try await wait { output.scheduled.count == 8 }
        #expect(output.playCalls == 1)
        #expect(output.scheduled.last?.me.frameLength == AVAudioFrameCount(sampleRate - 1_234))
        output.playedFrames = 800
        #expect(player.playhead == 2_034)
    }

    @Test func interruptionReportsThePositionAfterReleasingQueuedAudio() async throws {
        let sampleRate = SpeechAudioFormat.sampleRate
        let output = Output()
        let player = MeetingPlaybackQueue(output: output)
        player.play(Source(sampleCount: sampleRate * 3), from: 300)
        try await wait { output.scheduled.count == 3 }
        let first = try #require(output.scheduled.first)
        output.playedFrames = 600

        var interruptedAt: Int?
        player.onInterruption = { frame in
            #expect(output.scheduled.isEmpty)
            #expect(!first.holdsAudio)
            interruptedAt = frame
        }
        output.onInterruption?()
        #expect(interruptedAt == 900)
        #expect(player.playhead == nil)
    }

    @Test func scheduleFailureStopsBeforeWipingAndReportsOnce() async throws {
        let output = Output()
        let player = MeetingPlaybackQueue(output: output)
        output.failSchedule = true
        var failures = 0
        var captured: [Output.Scheduled] = []
        player.onFailure = { failures += 1 }
        output.beforeStop = {
            captured += output.scheduled
            #expect(output.scheduled.allSatisfy { $0.holdsAudio })
        }
        player.play(Source(sampleCount: 8), from: 0)
        try await wait { failures == 1 }
        #expect(captured.count == 1)
        #expect(captured.allSatisfy { !$0.holdsAudio })
        #expect(output.playCalls == 0)
        output.beforeStop = nil
    }
}
