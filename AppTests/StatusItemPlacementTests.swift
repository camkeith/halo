import AppKit
import HaloUI
import Testing

@testable import Halo

/// Halo's status item behind the housing (improve-notch-island D7): an injected item frame, never occlusion.
@MainActor @Suite struct StatusItemPlacementTests {
    private let metrics = NotchMetrics.thisMac

    /// An item frame in the menu bar strip, in global AppKit coordinates.
    private func item(x: CGFloat, width: CGFloat = 38) -> CGRect {
        CGRect(x: x, y: metrics.top - metrics.m, width: width, height: metrics.m)
    }

    @Test func insideHousingGrownByOnePointIsHidden() {
        // Halo's item at x 905 to 943 sits under the camera (housing 771 to 956).
        #expect(StatusItemPlacement.isHidden(itemFrame: item(x: 905), metrics: metrics))
        // One point clear of the housing's right edge still touches the grown housing.
        #expect(StatusItemPlacement.isHidden(itemFrame: item(x: metrics.housing.maxX + 0.5), metrics: metrics))
    }

    @Test func clearOfHousingInTheStripIsVisible() {
        #expect(!StatusItemPlacement.isHidden(itemFrame: item(x: 1_300), metrics: metrics))
        #expect(!StatusItemPlacement.isHidden(itemFrame: item(x: metrics.housing.maxX + 2), metrics: metrics))
    }

    @Test func outsideTheMenuBarStripIsHidden() {
        let below = CGRect(x: 1_300, y: metrics.top - metrics.m - 60, width: 38, height: metrics.m)
        #expect(StatusItemPlacement.isHidden(itemFrame: below, metrics: metrics))
        let offScreen = CGRect(x: metrics.frame.maxX + 10, y: metrics.top - metrics.m, width: 38, height: metrics.m)
        #expect(StatusItemPlacement.isHidden(itemFrame: offScreen, metrics: metrics))
    }

    @Test func noFrameOrNoNotchIsVisible() {
        #expect(!StatusItemPlacement.isHidden(itemFrame: nil, metrics: metrics))
        #expect(!StatusItemPlacement.isHidden(itemFrame: item(x: 905), metrics: nil))
    }

    @Test func homesFallBackOnlyWhileHidden() {
        let d1 = NoticeCatalog.d1(app: "Notes")
        let h1 = NoticeCatalog.h1()
        #expect(StatusItemPlacement.fallback(for: d1, statusItemHidden: true) == .dictations)
        #expect(StatusItemPlacement.fallback(for: h1, statusItemHidden: true) == .mainWindow)
        #expect(StatusItemPlacement.fallback(for: d1, statusItemHidden: false) == nil)
        #expect(
            StatusItemPlacement.fallback(
                for: NoticeCatalog.m3(modelID: "x", modelName: "X", failureSentence: "No."), statusItemHidden: true)
                == nil)
    }
}
