import AppKit
import Testing

@testable import HaloUI

@MainActor @Suite struct LedgerSelectionCornersTests {
    private static let top: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    private static let bottom: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]

    /// A run of selected rows is one block: round at its two ends, square where rows meet.
    @Test func aRunIsRoundOnlyAtItsEnds() {
        #expect(
            LedgerSelectionPainter.corners(joinsAbove: false, joinsBelow: false) == LedgerSelectionPainter.allCorners)
        #expect(LedgerSelectionPainter.corners(joinsAbove: false, joinsBelow: true) == Self.top)
        #expect(LedgerSelectionPainter.corners(joinsAbove: true, joinsBelow: true) == [])
        #expect(LedgerSelectionPainter.corners(joinsAbove: true, joinsBelow: false) == Self.bottom)
    }
}
