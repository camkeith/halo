import AppKit
import Testing

@testable import HaloUI

@Suite struct PopoverPlacementTests {
    private let wide = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    private let visible = CGRect(x: 0, y: 0, width: 800, height: 700)

    private func place(
        _ anchor: PopoverAnchor, view: CGRect = CGRect(x: 300, y: 200, width: 800, height: 700),
        screens: [CGRect]? = nil, flipped: Bool = true, visibleRect: CGRect? = nil
    ) -> PopoverPlacement {
        PopoverPlacement(
            anchor: anchor, visibleRect: visibleRect ?? visible, leadingInset: 56, topInset: 80, isFlipped: flipped,
            viewOnScreen: view, screens: screens ?? [wide], popoverWidth: 320)
    }

    private func block(_ rect: CGRect) -> PopoverAnchor { .block(segments: [rect], clicked: nil) }

    @Test func trailingWhenTheScreenHasRoom() {
        let result = place(block(CGRect(x: 100, y: 200, width: 100, height: 48)))
        #expect(result.edge == .trailing)
        #expect(result.rect == CGRect(x: 100, y: 200, width: 100, height: 48))
        // A narrow window on a wide screen: the block sits at the window's trailing edge, the screen has room.
        let narrow = place(
            block(CGRect(x: 300, y: 200, width: 90, height: 48)),
            view: CGRect(x: 300, y: 200, width: 400, height: 700),
            visibleRect: CGRect(x: 0, y: 0, width: 400, height: 700))
        #expect(narrow.edge == .trailing)
    }

    @Test func leadingAtTheScreensTrailingEdgeThenBelow() {
        let view = CGRect(x: 1760, y: 200, width: 800, height: 700)
        #expect(place(block(CGRect(x: 600, y: 200, width: 100, height: 48)), view: view).edge == .leading)
        #expect(place(.gridItem(CGRect(x: 600, y: 200, width: 100, height: 17)), view: view).edge == .leading)
        let small = CGRect(x: 0, y: 0, width: 700, height: 800)
        let neither = place(
            block(CGRect(x: 300, y: 200, width: 150, height: 48)), view: CGRect(x: 0, y: 0, width: 700, height: 700),
            screens: [small], visibleRect: CGRect(x: 0, y: 0, width: 700, height: 700))
        #expect(neither.edge == .below)
    }

    @Test func headerAnchorsOpenBelowAndAreNotClipped() {
        let title = CGRect(x: 120, y: 10, width: 180, height: 28)
        let result = place(.header(title))
        #expect(result.edge == .below)
        #expect(result.rect == title)
    }

    @Test func semanticEdgesMapToRectEdges() {
        #expect(PopoverEdge.below.rectEdge(flipped: true) == .maxY)
        #expect(PopoverEdge.below.rectEdge(flipped: false) == .minY)
        #expect(PopoverEdge.leading.rectEdge(flipped: true) == .minX)
        #expect(PopoverEdge.trailing.rectEdge(flipped: false) == .maxX)
    }

    @Test func multiDayBarsUseTheClickedOrFirstVisibleSegment() {
        let offscreen = CGRect(x: -300, y: 90, width: 200, height: 20)
        let first = CGRect(x: 100, y: 90, width: 200, height: 20)
        let second = CGRect(x: 400, y: 90, width: 200, height: 20)
        #expect(place(.block(segments: [first, second], clicked: 1)).rect == second)
        #expect(place(.block(segments: [offscreen, first, second], clicked: nil)).rect == first)
    }

    @Test func tallBlocksAnchorOnTheTopBandOfTheirVisiblePart() {
        let tall = CGRect(x: 100, y: -500, width: 100, height: 2000)
        #expect(place(block(tall)).rect == CGRect(x: 100, y: 80, width: 100, height: 44))
        // Not flipped: the top of the visible part is its maximum y.
        #expect(place(block(tall), flipped: false).rect == CGRect(x: 100, y: 576, width: 100, height: 44))
    }

    @Test func clusterMoreBlockUsesItsOwnFrame() {
        let more = CGRect(x: 300, y: 300, width: 73, height: 96)
        #expect(place(.gridItem(more)).rect == more)
    }

    @Test func clippingToTheVisibleRectMinusPinnedInsets() {
        // Under the gutter.
        #expect(place(block(CGRect(x: 20, y: 200, width: 100, height: 48))).rect.minX == 56)
        // Under the all-day strip: clamped to its lower edge.
        let underStrip = place(block(CGRect(x: 100, y: 40, width: 100, height: 160))).rect
        #expect(underStrip == CGRect(x: 100, y: 80, width: 100, height: 120))
        // Scrolled by: the visible rect moves with the clip view.
        let scrolled = place(
            block(CGRect(x: 100, y: 1000, width: 100, height: 48)),
            visibleRect: CGRect(x: 0, y: 900, width: 800, height: 700))
        #expect(scrolled.rect == CGRect(x: 100, y: 1000, width: 100, height: 48))
    }

    @Test func aFullyClippedAnchorIsNeverAnEmptyRect() {
        let above = place(block(CGRect(x: 100, y: -300, width: 100, height: 100))).rect
        #expect(above == CGRect(x: 100, y: 80, width: 100, height: 8))
        let below = place(block(CGRect(x: 100, y: 900, width: 100, height: 100))).rect
        #expect(below == CGRect(x: 100, y: 692, width: 100, height: 8))
        let right = place(block(CGRect(x: 900, y: 200, width: 100, height: 48))).rect
        #expect(right == CGRect(x: 799, y: 200, width: 1, height: 48))
        let sliver = place(block(CGRect(x: 100, y: 698, width: 100, height: 48))).rect
        #expect(sliver.height >= 8 && sliver.maxY <= 700 && !sliver.isEmpty)
    }

    @Test func theAnchorsScreenDecidesOnTwoDisplays() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 2560, height: 1415)
        let view = CGRect(x: 1000, y: 100, width: 1200, height: 700)
        let onLeft = place(
            block(CGRect(x: 100, y: 200, width: 100, height: 48)), view: view, screens: [left, right],
            visibleRect: CGRect(x: 0, y: 0, width: 1200, height: 700))
        #expect(onLeft.screen == left)
        let onRight = place(
            block(CGRect(x: 900, y: 200, width: 100, height: 48)), view: view, screens: [left, right],
            visibleRect: CGRect(x: 0, y: 0, width: 1200, height: 700))
        #expect(onRight.screen == right && onRight.edge == .trailing)
    }

    @Test func maximumHeight() {
        #expect(place(block(CGRect(x: 100, y: 200, width: 100, height: 48))).maxHeight == 640)
        let short = CGRect(x: 0, y: 0, width: 2560, height: 600)
        let result = place(
            block(CGRect(x: 100, y: 200, width: 100, height: 48)), view: CGRect(x: 300, y: 0, width: 800, height: 600),
            screens: [short], visibleRect: CGRect(x: 0, y: 0, width: 800, height: 600))
        #expect(result.maxHeight == 576)
    }
}
