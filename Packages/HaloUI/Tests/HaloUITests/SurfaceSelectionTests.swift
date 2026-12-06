import CoreGraphics
import HaloUI
import Testing

@Suite struct SurfaceSelectionTests {
    @Test func automaticOnNotchedBuiltInUsesIsland() throws {
        let geometry = try #require(NotchGeometry.make(Self.pro16))
        let selector = SurfaceSelector(preference: .automatic, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: geometry, builtInGeometry: geometry, pointerIsBuiltIn: true,
                clamshell: false) == .island)
    }

    @Test func externalDisplayUsesFloatingBar() throws {
        let builtIn = try #require(NotchGeometry.make(Self.pro16))
        let external = try #require(NotchGeometry.make(Self.externalNoNotch))
        let selector = SurfaceSelector(preference: .automatic, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: external, builtInGeometry: builtIn, pointerIsBuiltIn: false,
                clamshell: false) == .floatingBar)
    }

    @Test func notchPreferenceKeepsIslandWhilePointerOnExternal() throws {
        let builtIn = try #require(NotchGeometry.make(Self.pro16))
        let external = try #require(NotchGeometry.make(Self.externalNoNotch))
        let selector = SurfaceSelector(preference: .notch, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: external, builtInGeometry: builtIn, pointerIsBuiltIn: false,
                clamshell: false) == .island)
    }

    @Test func floatingBarPreferenceAlwaysBar() throws {
        let geometry = try #require(NotchGeometry.make(Self.pro16))
        let selector = SurfaceSelector(preference: .floatingBar, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: geometry, builtInGeometry: geometry, pointerIsBuiltIn: true,
                clamshell: false) == .floatingBar)
    }

    @Test func clamshellUsesFloatingBar() throws {
        let selector = SurfaceSelector(preference: .automatic, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: nil, builtInGeometry: nil, pointerIsBuiltIn: false,
                clamshell: true) == .floatingBar)
    }

    @Test func shortNotchFallsBackToBar() throws {
        let geometry = try #require(NotchGeometry.make(Self.shortH19))
        let selector = SurfaceSelector(preference: .automatic, modelIdentifier: "Mac16,5")
        #expect(
            selector.surface(
                pointerGeometry: geometry, builtInGeometry: geometry, pointerIsBuiltIn: true,
                clamshell: false) == .floatingBar)
    }

    @Test func unknownModelWithNotchLikeInsetUsesFloatingBar() throws {
        let geometry = try #require(NotchGeometry.make(Self.pro16))
        #expect(geometry.allowsIsland)
        let selector = SurfaceSelector(preference: .automatic, modelIdentifier: "Mac99,99")
        #expect(
            selector.surface(
                pointerGeometry: geometry, builtInGeometry: geometry, pointerIsBuiltIn: true,
                clamshell: false) == .floatingBar)
    }

    @Test func longRunningCaptureForcesFloatingBar() throws {
        let geometry = try #require(NotchGeometry.make(Self.pro16))
        let selector = SurfaceSelector(
            preference: .automatic, modelIdentifier: "Mac16,5", longRunningCaptureActive: true)
        #expect(
            selector.surface(
                pointerGeometry: geometry, builtInGeometry: geometry, pointerIsBuiltIn: true,
                clamshell: false) == .floatingBar)
    }

    @Test func allowlistIncludesThisMac() {
        #expect(SurfaceSelector.notchedModelAllowlist.contains("Mac16,5"))
    }

    // MARK: Fixtures

    private static var pro16: NotchScreenMetrics {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        return NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
    }

    private static var shortH19: NotchScreenMetrics {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 19)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 19)
        return NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 19, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
    }

    /// External display: H 0 so `allowsIsland` is false (no real notch).
    private static var externalNoNotch: NotchScreenMetrics {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let left = CGRect(x: 0, y: 0, width: 900, height: 0)
        let right = CGRect(x: 1020, y: 0, width: 900, height: 0)
        return NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 0, auxiliaryTopLeft: left,
            auxiliaryTopRight: right)
    }
}
