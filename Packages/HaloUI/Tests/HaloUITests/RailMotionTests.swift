import Foundation
import Testing

@testable import HaloUI

/// The rail's motion schedule and live arrivals (improve-timeline D8, D13).
@Suite struct RailMotionTests {
    private let tolerance = 1e-9

    @Test func arrivalExtendsThenMarksThenFadesTextIn370Milliseconds() {
        let steps = RailMotion.arrival(reduceMotion: false)
        #expect(steps.map(\.phase) == [.extend, .mark, .text])
        #expect(abs(steps[0].start) < tolerance)
        #expect(abs(steps[0].duration - HaloTokens.Motion.quick) < tolerance)
        #expect(abs(steps[1].start - steps[0].end) < tolerance)
        #expect(abs(steps[1].duration - HaloTokens.Motion.stamp) < tolerance)
        #expect(abs(steps[2].start - steps[1].end) < tolerance)
        #expect(abs(steps[2].duration - HaloTokens.Motion.quick) < tolerance)
        #expect(abs(steps[0].end - 0.14) < tolerance)
        #expect(abs(steps[1].end - 0.23) < tolerance)
        #expect(abs(steps[2].end - 0.37) < tolerance)
        #expect(steps[2].end < RailMotion.bound)
    }

    @Test func reduceMotionArrivalIsOneFade() {
        let steps = RailMotion.arrival(reduceMotion: true)
        #expect(steps.count == 1)
        #expect(steps[0].phase == .fade)
        #expect(abs(steps[0].start) < tolerance)
        #expect(abs(steps[0].duration - HaloTokens.Motion.reduceMotionFade) < tolerance)
        #expect(abs(steps[0].end - 0.12) < tolerance)
    }

    @Test(arguments: [1, 13, 40])
    func drawInEndsBy400Milliseconds(visibleCount: Int) {
        let delays = RailMotion.drawInDelays(visibleCount: visibleCount, reduceMotion: false)
        #expect(delays.count == visibleCount)
        #expect(abs(delays[0]) < tolerance)
        for (index, delay) in delays.enumerated() {
            #expect(delay + HaloTokens.Motion.quick <= RailMotion.bound + tolerance)
            if index > 0 { #expect(delay >= delays[index - 1]) }
        }
        if visibleCount > 1 { #expect(abs(delays[1] - 0.02) < tolerance) }
    }

    @Test func drawInStaggersAtMostThirteenRowsThenHoldsTheLastDelay() {
        let delays = RailMotion.drawInDelays(visibleCount: 40, reduceMotion: false)
        #expect(Set(delays.map { ($0 * 1000).rounded() }).count == 14)
        #expect(abs(delays[13] - 0.26) < tolerance)
        #expect(delays[14...].allSatisfy { abs($0 - delays[13]) < tolerance })
    }

    @Test func drawInWithReduceMotionIsAllAtOnce() {
        #expect(RailMotion.drawInDelays(visibleCount: 13, reduceMotion: true) == Array(repeating: 0, count: 13))
        #expect(RailMotion.drawInDelays(visibleCount: 0, reduceMotion: false).isEmpty)
    }

    @Test func drawsInOnFirstVisitAndOnlyNewerRowsAfter() {
        let seen = LibraryTestSupport.now
        #expect(RailMotion.drawsIn(createdAt: seen, seenThrough: nil))
        #expect(!RailMotion.drawsIn(createdAt: seen.addingTimeInterval(-60), seenThrough: seen))
        #expect(!RailMotion.drawsIn(createdAt: seen, seenThrough: seen))
        #expect(RailMotion.drawsIn(createdAt: seen.addingTimeInterval(1), seenThrough: seen))
    }

    @Test func visitDrawsVisibleItemsOnBothSidesOfNowInTimeDistanceOrder() {
        let now = LibraryTestSupport.now
        let view = LibraryViewState(
            section: .home,
            snapshot: LibrarySnapshot(dictations: [
                item("offscreen-past", minutesAgo: 30),
                item("past", minutesAgo: 2),
                item("next", minutesAgo: -1),
                item("later", minutesAgo: -4),
                item("offscreen-future", minutesAgo: -40),
            ]))
        let rail = view.rail(
            lens: .allTime, kinds: [.dictation], calendar: LibraryTestSupport.calendar("America/Los_Angeles"), now: now)
        let visible = Set(["dictation:past", RailEntry.nowID, "dictation:next", "dictation:later"])
        let entries = rail.entries.filter { visible.contains($0.id) }

        let rows = RailMotion.visitRows(in: entries[...], now: now)
        #expect(rows.map(\.id) == ["dictation:next", "dictation:past", "dictation:later"])
    }

    @Test func aNewDictationArrives() {
        let current = [item("a", minutesAgo: 10), item("b", minutesAgo: 0)]
        #expect(RailArrivals.detect(previous: ["a"], current: current) == ["b"])
    }

    @Test func aNewRecoveredDictationDoesNotArrive() {
        let current = [item("a", minutesAgo: 10), item("b", minutesAgo: 0, recovered: true)]
        #expect(RailArrivals.detect(previous: ["a"], current: current).isEmpty)
    }

    @Test func aLongHandsFreeDictationStillArrives() {
        let current = [item("a", minutesAgo: 30), item("long", minutesAgo: 5)]
        #expect(RailArrivals.detect(previous: ["a"], current: current) == ["long"])
    }

    @Test func aFirstLoadHasNoArrivals() {
        #expect(RailArrivals.detect(previous: nil, current: [item("a", minutesAgo: 0)]).isEmpty)
    }

    @Test func anUnchangedReloadHasNoArrivals() {
        let current = [item("a", minutesAgo: 10), item("b", minutesAgo: 0)]
        #expect(RailArrivals.detect(previous: ["a", "b"], current: current).isEmpty)
    }

    @Test func onlyDictationsArrive() {
        let note = LibraryItem(id: "n", title: "Note", createdAt: LibraryTestSupport.now, kind: .note)
        #expect(RailArrivals.detect(previous: [], current: [note]).isEmpty)
    }

    private func item(_ id: String, minutesAgo: Double, recovered: Bool = false) -> LibraryItem {
        LibraryItem(
            id: id, title: id, createdAt: LibraryTestSupport.now.addingTimeInterval(-minutesAgo * 60),
            kind: .dictation, recovered: recovered)
    }
}
