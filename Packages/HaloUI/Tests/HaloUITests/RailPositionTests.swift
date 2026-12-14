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
        } scrollBy: {
            offsets.append($0)
        }
        #expect(offsets == [400, 20])
    }
}
