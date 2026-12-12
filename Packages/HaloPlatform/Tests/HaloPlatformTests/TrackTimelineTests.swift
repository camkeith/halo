import HaloCore
import Testing

@testable import HaloPlatform

/// The meeting timeline (add-meeting-capture D4) under Apple Silicon's 125/3 timebase: 24,000,000 ticks per second.
@Suite struct TrackTimelineTests {
    static let timebase = MachTimebase(numer: 125, denom: 3)
    static let ticksPerSecond = 24_000_000.0
    static let start: UInt64 = 7_000_000_000

    static func time(_ seconds: Double) -> UInt64 {
        start + UInt64((seconds * ticksPerSecond).rounded())
    }

    static func chunk(at seconds: Double, count: Int, value: Float = 0.5) -> TimedChunk {
        TimedChunk(samples: Array(repeating: value, count: count), hostTime: time(seconds))
    }

    @Test func placesByHostTime() {
        let timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        #expect(timeline.index(at: Self.time(1)) == 16_000)
        #expect(timeline.index(at: Self.time(0.5)) == 8_000)
        #expect(timeline.index(at: Self.start - 24_000) == -16)
        #expect(timeline.hostTime(at: 16_000) == Self.time(1))
    }

    @Test func aFourHundredMillisecondGapPadsZerosAndStoresARebuildSpan() {
        var timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        timeline.place(Self.chunk(at: 0, count: 1_600), on: .others, reason: nil)
        // The next chunk was due at 0.1 s and arrives 400 ms later, after a rebuild.
        let gap = timeline.place(Self.chunk(at: 0.5, count: 1_600), on: .others, reason: .rebuild)
        #expect(gap == MeetingGap(track: .others, start: 1_600, end: 8_000, reason: .rebuild))
        #expect(gap?.startMs == 100 && gap?.endMs == 500)
        #expect(timeline.position(of: .others) == 9_600)
        // Me delivered the whole second; both tracks have the same length at it.
        timeline.place(Self.chunk(at: 0, count: 16_000), on: .me, reason: nil)
        let second = timeline.take(through: 16_000)
        let others = second[.others] ?? []
        #expect(others.count == 16_000 && second[.me]?.count == 16_000)
        #expect(others[1_600..<8_000].allSatisfy { $0 == 0 })
        #expect(others[0..<1_600].allSatisfy { $0 == 0.5 })
        #expect(others[8_000..<9_600].allSatisfy { $0 == 0.5 })
    }

    @Test func aOneMillisecondEarlyChunkDropsSixteenSamples() {
        var timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        timeline.place(Self.chunk(at: 0, count: 1_600, value: 0.1), on: .me, reason: nil)
        let samples = (0..<1_600).map { Float($0) }
        let gap = timeline.place(
            TimedChunk(samples: samples, hostTime: Self.time(0.099)), on: .me, reason: .rebuild)
        #expect(gap == nil)
        #expect(timeline.position(of: .me) == 3_200 - 16)
        #expect(timeline.skewCount == 0)
        timeline.place(Self.chunk(at: 0, count: 16_000), on: .others, reason: nil)
        let me = timeline.take(through: 16_000)[.me] ?? []
        #expect(me[1_600] == 16)
    }

    @Test func aLargeOverlapIsTrimmedAndCountedAsSkew() {
        var timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        timeline.place(Self.chunk(at: 0, count: 1_600), on: .me, reason: nil)
        timeline.place(Self.chunk(at: 0.05, count: 1_600), on: .me, reason: nil)
        #expect(timeline.position(of: .me) == 2_400)
        #expect(timeline.skewCount == 1)
    }

    @Test func tracksFedAtDifferentSizesHaveEqualLengthsAtEverySecond() {
        var timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        var stored: [MeetingTrack: Int] = [.me: 0, .others: 0]
        var me = 0.0
        var others = 0.0
        for second in 1...60 {
            let end = Double(second)
            while me < end {
                timeline.place(Self.chunk(at: me, count: 1_600), on: .me, reason: nil)
                me += 0.1
            }
            // Others in 512-sample chunks, with an idle tap (no buffers) from 20 s to 25 s.
            while others < end {
                if others < 20 || others >= 25 {
                    timeline.place(Self.chunk(at: others, count: 512), on: .others, reason: nil)
                }
                others += 0.032
            }
            for (track, samples) in timeline.take(through: second * 16_000) {
                stored[track, default: 0] += samples.count
            }
            #expect(stored[.me] == second * 16_000)
            #expect(stored[.others] == second * 16_000)
        }
        #expect(timeline.skewCount == 0)
    }

    @Test func aPauseSpanPadsBothTracks() {
        var timeline = TrackTimeline(startHostTime: Self.start, timebase: Self.timebase)
        timeline.place(Self.chunk(at: 0, count: 16_000), on: .me, reason: nil)
        timeline.place(Self.chunk(at: 0, count: 8_000), on: .others, reason: nil)
        let gaps = timeline.padAll(to: timeline.index(at: Self.time(3)), reason: .paused)
        #expect(
            gaps == [
                MeetingGap(track: .me, start: 16_000, end: 48_000, reason: .paused),
                MeetingGap(track: .others, start: 8_000, end: 48_000, reason: .paused),
            ])
        timeline.place(Self.chunk(at: 3, count: 16_000), on: .me, reason: nil)
        timeline.place(Self.chunk(at: 3, count: 16_000), on: .others, reason: nil)
        let taken = timeline.take(through: 64_000)
        #expect(taken[.me]?.count == 64_000 && taken[.others]?.count == 64_000)
        #expect(taken[.me]?[16_000..<48_000].allSatisfy { $0 == 0 } == true)
        #expect(timeline.takenThrough == 64_000)
    }
}
