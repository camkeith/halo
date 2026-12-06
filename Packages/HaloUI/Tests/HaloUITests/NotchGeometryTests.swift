import CoreGraphics
import HaloUI
import Testing

@Suite struct NotchGeometryTests {
    /// This Mac fixture (design.md 4.1): N 185, H 32, M 34, housing x 771…956, centre 863.5.
    @Test func thisMacFixture() throws {
        let screen = Self.pro16Default
        let geometry = try #require(NotchGeometry.make(screen))
        #expect(geometry.n == 185)
        #expect(geometry.h == 32)
        #expect(geometry.m == 34)
        #expect(geometry.mStar == 34)
        #expect(geometry.housing.minX == 771)
        #expect(geometry.housing.maxX == 956)
        #expect(geometry.centreX == 863.5)
        #expect(geometry.markSize == 18)
        #expect(geometry.allowsIsland)
        #expect(!geometry.menuBarAutoHides)
        #expect(geometry.peekDrop == 2)
    }

    /// 15 inch Air at default scale (N 156, H 32); replaced by task 13.1 when measured.
    @Test func air15DefaultScale() throws {
        let geometry = try #require(NotchGeometry.make(Self.air15Default))
        #expect(geometry.n == 156)
        #expect(geometry.h == 32)
        #expect(geometry.markSize == 18)
        #expect(geometry.allowsIsland)
    }

    @Test func moreSpaceScaleWithShortNotchIsNotAllowed() throws {
        let geometry = try #require(NotchGeometry.make(Self.moreSpaceH19))
        #expect(geometry.h == 19)
        #expect(!geometry.allowsIsland)
        #expect(geometry.markSize == 14)
    }

    @Test func autoHideWhenMLessThanHUsesClickOnlyFallback() throws {
        let geometry = try #require(NotchGeometry.make(Self.autoHideM0))
        #expect(geometry.m == 0)
        #expect(geometry.menuBarAutoHides)
        #expect(geometry.mStar == 34)  // H + 2
        #expect(geometry.peekDrop == 2)
    }

    @Test func builtInWithoutMenuBarIsTreatedAsAutoHiding() throws {
        let geometry = try #require(NotchGeometry.make(Self.secondaryBuiltInNoMenuBar))
        #expect(geometry.m == 0)
        #expect(geometry.menuBarAutoHides)
        #expect(geometry.mStar == geometry.h + 2)
    }

    @Test func missingAuxiliaryAreasYieldNil() {
        #expect(NotchGeometry.make(Self.noAuxiliary) == nil)
    }

    // MARK: Fixtures

    /// 16 inch Pro-like frame: 1728 wide logical points; housing 771…956.
    private static var pro16Default: NotchScreenMetrics {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)  // M = 34
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        return NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
    }

    private static var air15Default: NotchScreenMetrics {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 866)
        // N 156 centred: housing starts at (1440 - 156) / 2 = 642
        let left = CGRect(x: 0, y: 0, width: 642, height: 32)
        let right = CGRect(x: 798, y: 0, width: frame.width - 798, height: 32)
        return NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
    }

    private static var moreSpaceH19: NotchScreenMetrics {
        var screen = pro16Default
        screen.safeAreaTop = 19
        screen.auxiliaryTopLeft = CGRect(x: 0, y: 0, width: 771, height: 19)
        screen.auxiliaryTopRight = CGRect(x: 956, y: 0, width: screen.frame.width - 956, height: 19)
        return screen
    }

    private static var autoHideM0: NotchScreenMetrics {
        var screen = pro16Default
        screen.visibleFrame = screen.frame  // M = 0
        return screen
    }

    private static var secondaryBuiltInNoMenuBar: NotchScreenMetrics {
        autoHideM0
    }

    private static var noAuxiliary: NotchScreenMetrics {
        NotchScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055), safeAreaTop: 0,
            auxiliaryTopLeft: nil, auxiliaryTopRight: nil)
    }
}
