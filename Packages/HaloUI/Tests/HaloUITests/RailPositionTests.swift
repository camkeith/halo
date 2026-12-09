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
}
