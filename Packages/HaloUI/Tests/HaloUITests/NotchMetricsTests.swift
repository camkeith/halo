import CoreGraphics
import HaloUI
import Testing

@Suite struct NotchMetricsTests {
    @Test func thisMac() {
        let metrics = NotchMetrics.thisMac
        #expect(metrics.n == 185)
        #expect(metrics.cx == 863.5)
        #expect(metrics.top == 1117)
        #expect(metrics.h == 32)
        #expect(metrics.m == 34)
        #expect(metrics.t == 34)
        #expect(metrics.dcap == 279)
        #expect(metrics.scale == 2)
        #expect(metrics.housing == CGRect(x: 771, y: 1085, width: 185, height: 32))
        #expect(metrics.allowsIsland)
    }

    /// The width formula away from this Mac's numbers, at the 16 inch's More Space scaling (2056 × 1329).
    @Test func formulaFixtureMoreSpace() {
        let metrics = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 2056, height: 1329), leftAuxWidth: 950, rightAuxWidth: 950, h: 27, m: 29))
        #expect(metrics.n == 156)
        #expect(metrics.cx == 1028)
        #expect(metrics.t == 29)
        #expect(metrics.dcap == 280)
        #expect(metrics.allowsIsland)
    }

    @Test func menuBarHiddenGivesTEqualToH() {
        let metrics = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771, rightAuxWidth: 772, h: 32, m: 0))
        #expect(metrics.m == 0)
        #expect(metrics.t == 32)
        #expect(metrics.allowsIsland)
    }

    @Test func missingAuxiliaryAreasGiveNil() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 1085, width: 771, height: 32)
        let right = CGRect(x: 956, y: 1085, width: 772, height: 32)
        #expect(
            NotchMetrics.make(
                frame: frame, visibleFrame: visible, safeTop: 32, scale: 2, auxiliaryTopLeft: nil,
                auxiliaryTopRight: right) == nil)
        #expect(
            NotchMetrics.make(
                frame: frame, visibleFrame: visible, safeTop: 32, scale: 2, auxiliaryTopLeft: left,
                auxiliaryTopRight: nil) == nil)
        let both = NotchMetrics.make(
            frame: frame, visibleFrame: visible, safeTop: 32, scale: 2, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
        #expect(both == NotchMetrics.thisMac)
    }

    @Test func shortNotchIsNotAllowed() {
        let metrics = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771, rightAuxWidth: 772, h: 19, m: 24))
        #expect(!metrics.allowsIsland)
    }

    @Test func heightThatDisagreesWithAuxiliaryHeightIsNotAllowed() {
        let metrics = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771, rightAuxWidth: 772, h: 32, auxHeight: 33,
                m: 34))
        #expect(!metrics.allowsIsland)
    }

    /// The built-in screen left of an external main display: the axis follows the global frame.
    @Test func screenLeftOfMainDisplay() {
        let metrics = NotchMetrics(
            fixture: .init(
                origin: CGPoint(x: -1728, y: 0), size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771,
                rightAuxWidth: 772, h: 32, m: 34))
        #expect(metrics.n == 185)
        #expect(metrics.cx == -864.5)
        #expect(metrics.housing.minX == -957)
    }

    @Test func screenAboveMainDisplay() {
        let metrics = NotchMetrics(
            fixture: .init(
                origin: CGPoint(x: 0, y: 1117), size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771,
                rightAuxWidth: 772, h: 32, m: 34))
        #expect(metrics.top == 2234)
        #expect(metrics.m == 34)
        #expect(metrics.housing.minY == 2202)
    }

    /// A 13 inch Air at its default 1470 × 956 (auxiliary widths are a fixture, not a measurement).
    @Test func airDepthCap() {
        let metrics = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 1470, height: 956), leftAuxWidth: 657, rightAuxWidth: 657, h: 32, m: 34))
        #expect(metrics.dcap == 239)
        #expect(metrics.n == 156)
    }
}
