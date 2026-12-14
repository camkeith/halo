import Foundation
import HaloCore
import Testing

@Suite struct TimingWindowsTests {
    private static func coversEverySample(_ windows: [TimingWindows.Window], count: Int) -> Bool {
        guard let first = windows.first, let last = windows.last else { return count == 0 }
        guard first.start == 0, last.end == count, first.ownedStart == 0, last.ownedEnd == count else { return false }
        for (a, b) in zip(windows, windows.dropFirst()) where b.start > a.end || a.ownedEnd != b.ownedStart {
            return false
        }
        return windows.allSatisfy {
            $0.count <= TimingWindows.maxSamples && $0.ownedStart >= $0.start && $0.ownedEnd <= $0.end
        }
    }

    @Test(arguments: [9_600, 240_000, 248_000, 640_000, 9_600_000])
    func plansCoverEverySample(count: Int) {
        let windows = TimingWindows.plan(sampleCount: count)
        #expect(Self.coversEverySample(windows, count: count))
    }

    @Test func shortRecordingsArePaddedToOneSecond() {
        let windows = TimingWindows.plan(sampleCount: 9_600)
        #expect(windows.count == 1)
        #expect(windows[0].padding == 6_400)
        #expect(TimingWindows.plan(sampleCount: 240_000).count == 1)
        #expect(TimingWindows.plan(sampleCount: 0).isEmpty)
    }

    @Test func fifteenAndAHalfSecondsAreTwoWindowsOwnedAtTheOverlapMidpoint() {
        let windows = TimingWindows.plan(sampleCount: 248_000)
        #expect(windows.count == 2)
        #expect(windows[1].start == 224_000)
        #expect(windows[0].ownedEnd == 232_000)
        #expect(windows[1].ownedStart == 232_000)
    }

    @Test func tenMinutesAreAtLeastFortyWindows() {
        #expect(TimingWindows.plan(sampleCount: 9_600_000).count >= 40)
    }

    @Test func aWordInAnOverlapIsKeptOnceAndStartsNeverDecrease() {
        let windows = TimingWindows.plan(sampleCount: 640_000)  // 40 s
        // The same word seen by windows 0 and 1 in their overlap (14.2 s), and one at the midpoint (14.5 s).
        let overlapWord = TranscriptWord(text: "seam", startMilliseconds: 14_200, endMilliseconds: 14_400)
        let midpoint = TranscriptWord(text: "middle", startMilliseconds: 14_500, endMilliseconds: 14_700)
        let results: [(window: TimingWindows.Window, words: [TranscriptWord])] = [
            (
                windows[0],
                [TranscriptWord(text: "a", startMilliseconds: 100, endMilliseconds: 300), overlapWord, midpoint]
            ),
            (
                windows[1],
                [overlapWord, midpoint, TranscriptWord(text: "b", startMilliseconds: 20_000, endMilliseconds: 20_200)]
            ),
            (windows[2], [TranscriptWord(text: "c", startMilliseconds: 39_000, endMilliseconds: 39_500)]),
        ]
        let stitched = TimingWindows.stitch(results)
        #expect(stitched.map(\.text) == ["a", "seam", "middle", "b", "c"])
        #expect(stitched.filter { $0.text == "seam" }.count == 1)
        for (a, b) in zip(stitched, stitched.dropFirst()) { #expect(a.startMilliseconds <= b.startMilliseconds) }
    }

    @Test func ownershipAtTheMidpointGoesToTheLaterWindow() {
        let windows = TimingWindows.plan(sampleCount: 248_000)
        let word = TranscriptWord(text: "edge", startMilliseconds: 14_500, endMilliseconds: 14_800)
        let fromFirst = TimingWindows.stitch([(windows[0], [word]), (windows[1], [])])
        let fromSecond = TimingWindows.stitch([(windows[0], []), (windows[1], [word])])
        #expect(fromFirst.isEmpty)
        #expect(fromSecond == [word])
    }

    @Test func monotonicClampsStartsAndEnds() {
        let words = [
            TranscriptWord(text: "a", startMilliseconds: 500, endMilliseconds: 400),
            TranscriptWord(text: "b", startMilliseconds: 300, endMilliseconds: 600),
        ]
        let fixed = TimingWindows.monotonic(words)
        #expect(fixed[0].endMilliseconds == 500)
        #expect(fixed[1].startMilliseconds == 500)
        #expect(fixed[1].endMilliseconds == 600)
    }
}
