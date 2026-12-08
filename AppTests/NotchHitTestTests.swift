import AppKit
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// What you see is what you hit (improve-notch-island D6): a shape that grows or shrinks under a still pointer flips
/// the panel's mouse handling with no event, a gaps refresh re-tests, and nothing is monitored at rest.
@MainActor @Suite struct NotchHitTestTests {
    @Test func noMonitorsAtRest() async {
        let rig = NotchRig()
        await NotchRig.turn()
        #expect(rig.pointer.installs == 0)
        #expect(rig.host.hitTester?.monitorsInstalled == false)
        #expect(rig.canvas.ignoresMouseEvents)
        #expect(rig.canvas.commits.isEmpty)
    }

    @Test func noticeUnfoldsUnderStillPointer() async {
        let rig = NotchRig()
        // Below the housing, where only an expanded notice reaches.
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 12)
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        await NotchRig.turn()
        #expect(rig.host.committed == .notice(width: rig.host.committed.flatMap(Self.noticeWidth) ?? 0))
        #expect(rig.pointer.installed == 1)
        #expect(rig.canvas.ignoresMouseEvents == false)
    }

    @Test func noticeRetractsAway() async {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 12)
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        await NotchRig.turn()
        #expect(rig.canvas.ignoresMouseEvents == false)
        rig.host.perform(.closeNotice)
        await NotchRig.turn()
        #expect(rig.host.committed == nil)
        #expect(rig.canvas.ignoresMouseEvents)
        #expect(rig.pointer.installed == 0)
    }

    @Test func captureWingGrowsUnderPointerAndGapsRefreshCoversIt() async {
        let rig = NotchRig()
        rig.host.setGaps(left: 120, right: 120)
        // In the right wing, beside the housing.
        rig.pointer.location = rig.global(x: rig.metrics.n / 2 + 12, y: rig.metrics.h / 2)
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        await NotchRig.turn()
        #expect(rig.host.committed == .compactCapture(hovered: false))
        #expect(rig.canvas.ignoresMouseEvents == false)
        // The gaps shrink: the wing now lies in a covered band, which is click-through.
        rig.host.setGaps(left: 0, right: 0)
        await NotchRig.turn()
        #expect(rig.canvas.ignoresMouseEvents)
    }

    @Test func dialGateOpeningRetestsStillPointer() async throws {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        // The pointer now rests in the dial's body; the gate opens 242 ms after the unfold.
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 30)
        await NotchRig.turn()
        #expect(rig.host.committed?.isExpanded == true)
        #expect(rig.canvas.acceptsBodyClicks == false)
        try await Task.sleep(for: .milliseconds(320))
        #expect(rig.canvas.acceptsBodyClicks)
        #expect(rig.canvas.ignoresMouseEvents == false)
    }

    @Test func clickOutsideClosesExpandedView() async {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        #expect(rig.host.committed?.isExpanded == true)
        let outside = rig.global(x: 400, y: 400)
        rig.pointer.location = outside
        rig.host.pointer(.leftDown, NotchPointer(location: outside, buttons: 1))
        await NotchRig.turn()
        #expect(rig.host.committed?.isExpanded != true)
        #expect(rig.canvas.ignoresMouseEvents)
    }

    private final class MenuProbe {
        var open = false
        var now = 10.0
        var track: () -> Void = {}
    }

    @Test func aMenuAppearingDuringStationaryDwellRetractsAware() {
        let menu = MenuProbe()
        let rig = NotchRig(clock: { menu.now }, popUpMenuOnScreen: { menu.open })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        menu.now = 10.06
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == .aware(notice: false))
        #expect(!rig.canvas.sensorActive)

        menu.open = true
        menu.now = 10.31
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == nil)

        menu.open = false
        rig.host.pointer(.moved, rig.pointer.provider())
        menu.now = 10.7
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == nil)

        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h + 30)
        rig.host.hoverTick(at: menu.now)
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        menu.now = 11.1
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed?.isExpanded == true)
    }

    @Test func anExternalMenuBlocksNewClickAndShortcutReveals() {
        let rig = NotchRig(popUpMenuOnScreen: { true })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        #expect(rig.host.committed == nil)
        rig.host.showControls()
        #expect(rig.host.committed == nil)
    }

    @Test func notchToolMenusKeepTheirDialAnchorWhileTracking() {
        let menu = MenuProbe()
        let rig = NotchRig(clock: { menu.now }, popUpMenuOnScreen: { menu.open }, perform: { _ in menu.track() })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.showControls()
        menu.track = {
            menu.open = true
            rig.host.pointer(.moved, rig.pointer.provider())
            rig.host.hoverTick(at: menu.now)
            #expect(rig.host.committed?.isExpanded == true)
            menu.open = false
        }
        rig.host.perform(.showMore)
        rig.host.perform(.chooseMicrophone)
        menu.track = {}
        #expect(rig.host.committed?.isExpanded == true)
    }

    private static func noticeWidth(_ shape: NotchShapeState) -> CGFloat? {
        if case .notice(let width) = shape { return width }
        return nil
    }
}
