import CoreGraphics
import HaloUI
import Testing

@Suite struct SurfaceSelectorTests {
    private let thisMac = NotchMetrics.thisMac
    private let shortNotch = NotchMetrics(
        fixture: .init(size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771, rightAuxWidth: 772, h: 19, m: 24))

    private func surface(
        _ preference: HaloSurfacePreference = .automatic, model: String = "Mac16,5", pointer: NotchMetrics?,
        builtIn: NotchMetrics?, clamshell: Bool = false, longRunning: Bool = false
    ) -> HaloSurface {
        SurfaceSelector(preference: preference, modelIdentifier: model, longRunningCaptureActive: longRunning)
            .surface(pointerMetrics: pointer, builtInMetrics: builtIn, clamshell: clamshell)
    }

    @Test func thisMacUsesTheIsland() {
        #expect(surface(pointer: thisMac, builtIn: thisMac) == .island)
    }

    /// No allowlist: a notched model Halo has never named gets the island on Automatic.
    @Test func unknownNotchedModelUsesTheIsland() {
        #expect(surface(model: "Mac19,1", pointer: thisMac, builtIn: thisMac) == .island)
    }

    @Test func systemIslandMacUsesTheBarEvenOnNotch() {
        #expect(surface(model: "Mac17,12", pointer: thisMac, builtIn: thisMac) == .floatingBar)
        #expect(surface(.notch, model: "Mac17,12", pointer: thisMac, builtIn: thisMac) == .floatingBar)
        for model in SurfaceSelector.systemIslandModels {
            #expect(surface(.notch, model: model, pointer: thisMac, builtIn: thisMac) == .floatingBar)
        }
    }

    @Test func floatingBarPreferenceWins() {
        #expect(surface(.floatingBar, pointer: thisMac, builtIn: thisMac) == .floatingBar)
    }

    @Test func externalPointerDisplay() {
        #expect(surface(pointer: nil, builtIn: thisMac) == .floatingBar)
        #expect(surface(.notch, pointer: nil, builtIn: thisMac) == .island)
    }

    @Test func clamshellUsesTheBar() {
        #expect(surface(pointer: nil, builtIn: nil, clamshell: true) == .floatingBar)
        #expect(surface(.notch, pointer: thisMac, builtIn: thisMac, clamshell: true) == .floatingBar)
    }

    /// Mirroring reports nil auxiliary areas, so there are no metrics.
    @Test func nilAuxiliaryAreasUseTheBar() {
        #expect(surface(pointer: nil, builtIn: nil) == .floatingBar)
        #expect(surface(.notch, pointer: nil, builtIn: nil) == .floatingBar)
    }

    @Test func shortNotchUsesTheBar() {
        #expect(surface(pointer: shortNotch, builtIn: shortNotch) == .floatingBar)
        #expect(surface(.notch, pointer: shortNotch, builtIn: shortNotch) == .floatingBar)
    }

    @Test func longRunningCaptureForcesTheBar() {
        #expect(surface(pointer: thisMac, builtIn: thisMac, longRunning: true) == .floatingBar)
    }
}
