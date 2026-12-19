import AppKit
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The menu bar gaps' validity rule, confirmation and cache (improve-notch-island D6), with an injected window
/// list and sleep. This Mac: housing x 771 to 956, M 34.
@MainActor @Suite struct MenuBarGapsTests {
    private static let strip = MenuBarGaps.Strip(metrics: .thisMac, primaryHeight: 1_117)

    private static func item(_ minX: CGFloat, _ maxX: CGFloat, layer: Int = 25, height: CGFloat = 34)
        -> MenuBarGaps.Window
    {
        MenuBarGaps.Window(layer: layer, frame: CGRect(x: minX, y: 0, width: maxX - minX, height: height))
    }

    @Test func emptyListIsUnknown() {
        #expect(MenuBarGaps.measureRight([], strip: Self.strip) == nil)
    }

    @Test func noStripWindowIsUnknown() {
        let windows = [
            Self.item(1_200, 1_230, layer: 0),
            Self.item(1_200, 1_230, height: 80),
            MenuBarGaps.Window(layer: 25, frame: CGRect(x: 1_200, y: 40, width: 30, height: 34)),
        ]
        #expect(MenuBarGaps.measureRight(windows, strip: Self.strip) == nil)
    }

    @Test func foreignDisplaysCannotSupplyOrVetoAGap() {
        let metrics = NotchMetrics(
            fixture: .init(
                origin: CGPoint(x: -1_728, y: 240), size: NotchMetrics.thisMac.frame.size,
                leftAuxWidth: 771, rightAuxWidth: 772, h: 32, m: 34))
        let strip = MenuBarGaps.Strip(metrics: metrics, primaryHeight: 1_117)
        let foreignWindows = [
            MenuBarGaps.Window(layer: 25, frame: CGRect(x: -1_760, y: -240, width: 30, height: 34)),
            MenuBarGaps.Window(layer: 25, frame: CGRect(x: 0, y: -240, width: 30, height: 34)),
        ]
        let above = MenuBarGaps.Window(layer: 25, frame: CGRect(x: -970, y: -700, width: 240, height: 34))
        let below = MenuBarGaps.Window(layer: 25, frame: CGRect(x: -970, y: 900, width: 240, height: 34))
        let local = MenuBarGaps.Window(layer: 25, frame: CGRect(x: -723, y: -240, width: 30, height: 34))
        #expect(MenuBarGaps.measureRight(foreignWindows, strip: strip) == nil)
        #expect(MenuBarGaps.measureRight(foreignWindows + [above, below, local], strip: strip) == 49)
    }

    @Test func windowSpanningHousingIsUnknown() {
        let windows = [Self.item(700, 1_000), Self.item(1_200, 1_230)]
        #expect(MenuBarGaps.measureRight(windows, strip: Self.strip) == nil)
    }

    @Test func controlCenterSetIsValidByTheStripRule() {
        // Control Center's items only; no window belongs to Halo, and none is needed.
        let windows = [Self.item(1_250, 1_280), Self.item(1_290, 1_320), Self.item(1_330, 1_400)]
        #expect(MenuBarGaps.measureRight(windows, strip: Self.strip) == 294)
    }

    @Test func halosItemInsideHousingIsUnknown() {
        let windows = [Self.item(905, 943), Self.item(1_250, 1_280)]
        #expect(MenuBarGaps.measureRight(windows, strip: Self.strip) == nil)
    }

    @Test func disagreeingReadsAreUnknown() async {
        let reads = Reads([[Self.item(1_250, 1_280)], [Self.item(1_100, 1_130)]])
        let gaps = MenuBarGaps(
            reader: reads.next, sleep: { _ in }, primaryHeight: { NotchMetrics.thisMac.frame.height })
        gaps.refresh(metrics: .thisMac)
        await Self.settle { reads.count == 2 }
        await NotchRig.turn()
        #expect(gaps.right == nil)
        #expect(gaps.left == nil)
        #expect(MenuBarGaps.confirm(294, 144) == nil)
        #expect(MenuBarGaps.confirm(294, 294) == 294)
    }

    @Test func agreeingReadsAreCachedAndLeftStaysUnknown() async {
        let reads = Reads([[Self.item(1_250, 1_280)], [Self.item(1_250, 1_280)]])
        let gaps = MenuBarGaps(
            reader: reads.next, sleep: { _ in }, primaryHeight: { NotchMetrics.thisMac.frame.height })
        var changes: [(CGFloat?, CGFloat?)] = []
        gaps.onChange = { changes.append(($0, $1)) }
        gaps.refresh(metrics: .thisMac)
        await Self.settle { changes.count == 1 }
        #expect(gaps.right == 1_250 - NotchMetrics.thisMac.housing.maxX)
        #expect(gaps.left == nil)
        #expect(changes.first?.0 == nil)
    }

    @Test func environmentRefreshMakesTheOldWingTargetClickThroughUntilConfirmed() async throws {
        let metrics = NotchMetrics.thisMac
        let edge = metrics.housing.maxX
        let oldItem = Self.item(edge + 100, edge + 130)
        let newItem = Self.item(edge + 25, edge + 55)
        let reads = Reads([[oldItem], [oldItem], [newItem], [newItem]])
        let clock = TestClock()
        let gaps = MenuBarGaps(
            reader: reads.next, sleep: { try? await clock.sleep(for: $0) },
            primaryHeight: { metrics.frame.height })
        let rig = NotchRig()
        gaps.onChange = { [weak host = rig.host] left, right in
            host?.setGaps(left: left ?? 0, right: right ?? 0)
        }
        rig.pointer.location = rig.global(x: metrics.n / 2 + 12, y: metrics.h / 2)
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(rig.canvas.ignoresMouseEvents)

        gaps.refresh(metrics: metrics)
        try #require(await eventually { reads.count == 1 && clock.sleepers == 1 })
        clock.advance(by: MenuBarGaps.confirmDelay)
        try #require(await eventually { gaps.right == 100 })
        #expect(!rig.canvas.ignoresMouseEvents)

        // A Space or app change need not change screen metrics. The old hit target is still unsafe.
        gaps.refresh(metrics: metrics)
        #expect(gaps.right == nil)
        #expect(rig.canvas.ignoresMouseEvents)
        try #require(await eventually { reads.count == 3 && clock.sleepers == 1 })
        #expect(rig.canvas.ignoresMouseEvents, "one new read must not re-enable the wing")
        clock.advance(by: MenuBarGaps.confirmDelay)
        try #require(await eventually { gaps.right == 25 })
        #expect(!rig.canvas.ignoresMouseEvents)
    }

    /// `NotchFirstFrameTests` part 1: from rest to the first wing frame the hotkey path reads no window list; the
    /// periodic read starts only after its 5 s interval.
    @Test func hotkeyPathMakesZeroReads() async {
        let reads = Reads([])
        let gaps = MenuBarGaps(
            reader: reads.next, sleep: { try? await Task.sleep(for: $0) },
            primaryHeight: { NotchMetrics.thisMac.frame.height })
        let rig = NotchRig(gaps: gaps)
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(rig.canvas.commits.count == 1)
        #expect(reads.count == 0)
        await NotchRig.turn()
        #expect(reads.count == 0)
        gaps.setPeriodic(false)
    }

    private static func settle(_ done: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !done(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// A window list that hands out the given reads in order (the last one repeats) and counts them.
private final class Reads: Sendable {
    private let state: Mutex<(reads: [[MenuBarGaps.Window]], count: Int)>

    init(_ reads: [[MenuBarGaps.Window]]) {
        state = Mutex((reads, 0))
    }

    var count: Int { state.withLock { $0.count } }

    var next: MenuBarGaps.Reader {
        { [self] in
            state.withLock { value in
                let index = min(value.count, max(0, value.reads.count - 1))
                value.count += 1
                return value.reads.isEmpty ? [] : value.reads[index]
            }
        }
    }
}
