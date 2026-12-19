import Foundation
import Testing

@testable import HaloUI

@MainActor struct RailPositionTests {
    @Test(arguments: [0, 1]) func cancelledOpeningDoesNotScrollAgain(scrollsBeforeCancellation: Int) async {
        let opening = Task { @MainActor in
            var scrolls = 0
            if scrollsBeforeCancellation == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            await LibraryTimelineView.applyOpeningScroll {
                scrolls += 1
                if scrolls == scrollsBeforeCancellation { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return scrolls
        }
        #expect(await opening.value == scrollsBeforeCancellation)
    }

    @Test func uninterruptedOpeningScrollsTwiceToSettleRowHeights() async {
        var scrolls = 0
        await LibraryTimelineView.applyOpeningScroll { scrolls += 1 }
        #expect(scrolls == 2)
    }

    @Test(arguments: [0, 1]) func cancelledPagingStopsMovingTheClip(correctionsBeforeCancellation: Int) async {
        let viewport = RailViewport()
        let paging = Task { @MainActor in
            var offsets: [CGFloat] = []
            await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
                offsets.isEmpty ? 500 : 520
            } measured: {
                true
            } scrollBy: { delta in
                offsets.append(delta)
                if offsets.count == correctionsBeforeCancellation { viewport.cancelPaging() }
            }
            #expect(offsets == (correctionsBeforeCancellation == 0 ? [] : [400]))
        }
        viewport.pagingTask = paging
        if correctionsBeforeCancellation == 0 { viewport.cancelPaging() }
        await paging.value
        #expect(!viewport.paging)
    }

    @Test func uninterruptedPagingCorrectsOnlyTheAnchorMovement() async {
        var offsets: [CGFloat] = []
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            offsets.isEmpty ? 500 : 520
        } measured: {
            true
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400, 20])
    }

    /// The rows a correction scrolls into view can be measured on a layout pass long after it (issue #219, the Xcode 27
    /// canary): the row is not still while they are unmeasured, so their move is corrected however late it comes.
    @Test func pagingFollowsRowsMeasuredLate() async {
        var reads = 0
        var offsets: [CGFloat] = []
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            reads += 1
            return reads < 40 ? 500 : 548
        } measured: {
            reads >= 40
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400, 48])
    }

    /// A busy main thread lays out the table as late as it polls it, so the time it was busy is not patience spent.
    /// Each read here comes 300 ms after the last, the page takes 40 reads and its rows 20 more.
    @Test func pagingOutlastsABusyMainThread() async {
        var time = ContinuousClock.now
        var reads = 0
        var offsets: [CGFloat] = []
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            time
        } measure: {
            time += .milliseconds(300)
            reads += 1
            return reads < 40 ? nil : reads < 60 ? 500 : 548
        } measured: {
            reads >= 60
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400, 48])
    }

    /// A page that reaches the table later than the patience (the canary's VM takes about 2 s) is still followed
    /// through both of its corrections.
    @Test func pagingWaitsForASlowPage() async {
        let clock = ContinuousClock()
        let arrives = clock.now + LibraryTimelineView.pagingPatience + .milliseconds(300)
        var offsets: [CGFloat] = []
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            clock.now < arrives ? nil : offsets.isEmpty ? 500 : 548
        } measured: {
            true
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400, 48])
    }

    /// A move the correction itself causes (rows measured during the scroll) is followed at once, before the frame
    /// draws: the loop does not suspend between the scroll and the next read.
    @Test func pagingFollowsAMoveDuringTheCorrection() async {
        var offsets: [CGFloat] = []
        var top: CGFloat = 500
        var suspended = false
        var suspendedBeforeSecond: Bool?
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            top
        } measured: {
            true
        } scrollBy: {
            offsets.append($0)
            if offsets.count == 1 {
                top = 548
                // Runs only if the loop gives up the main actor before its next read.
                Task { @MainActor in suspended = true }
            }
            if offsets.count == 2 { suspendedBeforeSecond = suspended }
        }
        #expect(offsets == [400, 48])
        #expect(suspendedBeforeSecond == false)
    }

    /// A list that never measures its rows (a window that does not draw) still ends paging, after the patience.
    @Test func pagingEndsWhenRowsAreNeverMeasured() async {
        let clock = ContinuousClock()
        let start = clock.now
        var offsets: [CGFloat] = []
        await LibraryTimelineView.keepPagingAnchor(rowTop: 100) {
            500
        } measured: {
            false
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400])
        #expect(start.duration(to: clock.now) >= LibraryTimelineView.pagingPatience)
    }
}
