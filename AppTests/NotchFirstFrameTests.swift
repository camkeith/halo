import AppKit
import HaloPlatform
import HaloUI
import QuartzCore
import Testing

@testable import Halo

/// The hotkey's first frame (improve-notch-island D11, D23), part 2. Part 1, zero window-list reads on the hotkey
/// path, is `MenuBarGapsTests.hotkeyPathMakesZeroReads`. A 500 ms main-thread stall starts right after the handler
/// flushes; what the render server has by then is the first frame.
@MainActor @Suite struct NotchFirstFrameTests {
    /// The production content view as the renderer's canvas, never ordered in.
    @MainActor final class ContentCanvas: NotchCanvas {
        let content: NotchPanelContent
        var lastContent: NotchContentState?
        var lastTarget: NotchShape?
        var isShown = false
        var sensorActive = false
        var ignoresMouseEvents = true
        var acceptsBodyClicks = false

        /// Never ordered in; AppKit builds the content's layer tree only in a window.
        private var window: NSWindow?

        init(metrics: NotchMetrics) {
            content = NotchPanelContent(metrics: metrics, level: { -12 }, actions: NotchContentActions())
            window = CARenderedView.offscreenWindow(for: content)
        }

        func update(metrics: NotchMetrics) { content.update(metrics: metrics) }

        func commit(_ state: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval) {
            content.show(state, target: target, spring: spring, at: time)
            lastContent = state
            lastTarget = target
            isShown = true
        }

        func settle() {}
        func orderOut() {
            isShown = false
            content.clearContent()
        }
    }

    /// What the stall saw, right after the flush.
    struct FirstFrame {
        var elapsed: Duration
        var shape: NotchShapeState?
        var leading: NotchContentState.Leading?
        var hullPath: CGPath?
        var markDrawn: Bool
    }

    /// The stall's record, shared with the flush closure.
    @MainActor final class Probe {
        var frame: FirstFrame?
        var armed = true
        var start = ContinuousClock.now
    }

    private let metrics = NotchMetrics.thisMac
    /// Two display frames at 120 Hz.
    private static let twoFrames = Duration.microseconds(16_667)

    private func makeHost(_ canvas: ContentCanvas, stall: @escaping @MainActor () -> Void) -> IslandHost {
        let pointer = NotchTestPointer()
        pointer.location = CGPoint(x: metrics.cx + 500, y: metrics.top - 400)
        var center = NoticeCenter.Dependencies()
        center.announce = { _ in }
        center.defaults = NotchRig.scratchDefaults()
        var deps = IslandHost.Dependencies(
            makeCanvas: { _, _ in canvas }, bar: nil, status: nil, notices: NoticeCenter(center))
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.popUpMenuOnScreen = { false }
        deps.flush = {
            CATransaction.flush()
            stall()
        }
        let host = IslandHost(deps)
        var snapshot = IslandHost.Snapshot()
        snapshot.surface = .island
        snapshot.metrics = metrics
        host.update(snapshot)
        return host
    }

    /// The leading wing's mark in the committed tree, with the hull's animation run to its end.
    private func markDrawn(_ canvas: ContentCanvas) -> Bool {
        guard let target = canvas.lastTarget,
            let bitmap = try? CARenderedView.render(canvas.content, prepare: false, time: CACurrentMediaTime() + 2)
        else { return false }
        let scale = bitmap.scale
        let pw = canvas.content.bounds.width
        let left = Int(((pw / 2 - target.w) * scale).rounded(.up))
        let right = Int(((pw / 2 - metrics.n / 2) * scale).rounded(.down))
        for y in 0..<Int(metrics.h * scale) {
            for x in left..<max(left, right) {
                let peak = max(bitmap.red(x: x, y: y), bitmap.green(x: x, y: y), bitmap.blue(x: x, y: y))
                if bitmap.drawn(x: x, y: y) && peak > 60 { return true }
            }
        }
        return false
    }

    private func observe(_ canvas: ContentCanvas, from start: ContinuousClock.Instant) -> FirstFrame {
        FirstFrame(
            elapsed: start.duration(to: .now), shape: canvas.lastContent?.shape, leading: canvas.lastContent?.leading,
            hullPath: canvas.content.hull.hull.path, markDrawn: markDrawn(canvas))
    }

    @Test func fromRestTheFirstWingFrameIsCommittedBeforeTheStall() throws {
        let canvas = ContentCanvas(metrics: metrics)
        let probe = Probe()
        let host = makeHost(canvas) {
            guard probe.frame == nil else { return }
            probe.frame = observe(canvas, from: probe.start)
            Thread.sleep(forTimeInterval: 0.5)
        }
        probe.start = .now
        host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        let first = try #require(probe.frame)
        #expect(first.elapsed <= timingBudget(Self.twoFrames), "first frame after \(first.elapsed)")
        #expect(first.shape == .compactCapture(hovered: false))
        if case .live(let model)? = first.leading {
            #expect(model.kind == .listening(labeled: false))
        } else {
            Issue.record("the leading wing is not the live mark: \(String(describing: first.leading))")
        }
        let expected = NotchHullLayer.path(
            NotchLayout.target(.compactCapture(hovered: false), metrics: metrics), metrics: metrics,
            panelSize: canvas.content.bounds.size)
        #expect(first.hullPath == expected)
        #expect(first.markDrawn, "the SwiftUI-hosted mark was not in the committed tree before the stall")
    }

    @Test(arguments: [false, true]) func ordinaryCloseKeepsTheOutgoingBodyAndHullForTheFadeLead(
        _ reduceMotion: Bool
    ) async throws {
        let canvas = ContentCanvas(metrics: metrics)
        let host = makeHost(canvas) {}
        var snapshot = host.snapshot
        snapshot.reduceMotion = reduceMotion
        host.update(snapshot)
        let housing = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        let open = try #require(canvas.lastContent)
        let path = try #require(canvas.content.hull.hull.path)
        try #require(open.shape.isExpanded)

        let outside = CGPoint(x: metrics.cx + 500, y: metrics.top - 400)
        host.pointer(.leftDown, NotchPointer(location: outside, buttons: 1))

        #expect(canvas.lastContent?.body == open.body, "the committed outgoing body must still be mounted")
        #expect(canvas.lastContent?.contentShown == false)
        #expect(canvas.content.hull.hull.path == path, "the hull must hold while the outgoing fade starts")
        #expect(!canvas.acceptsBodyClicks)
        #expect(canvas.ignoresMouseEvents)
        if reduceMotion {
            #expect(canvas.content.hull.hull.animation(forKey: "path") == nil)
        } else {
            try await waitUntil(timeout: timingBudget(.seconds(2))) { canvas.content.hull.hull.path != path }
            #expect(canvas.lastTarget == NotchLayout.target(.rest, metrics: metrics))
        }
        try await waitUntil(timeout: timingBudget(.seconds(2))) { !canvas.isShown && canvas.sensorActive }
    }

    @Test(arguments: [false, true]) func anExpandedBodyStartsTransparentAndThenDraws(
        _ reduceMotion: Bool
    ) async throws {
        let canvas = ContentCanvas(metrics: metrics)
        let host = makeHost(canvas) {}
        var snapshot = host.snapshot
        snapshot.reduceMotion = reduceMotion
        snapshot.frontmostApp = "Notes"
        snapshot.presentingChord = "⌃⇧⌘H"
        host.update(snapshot)
        let housing = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        try #require(canvas.lastContent?.shape.isExpanded == true)

        // Unmask the foreground so the first-frame check cannot pass just because the hull is still narrow.
        canvas.content.host.layer?.mask = nil
        func bodyBrightness() throws -> (controls: UInt8, meta: UInt8) {
            let bitmap = try CARenderedView.render(canvas.content, scale: 1)
            func peak(_ rows: Range<Int>) -> UInt8 {
                rows.reduce(0) { best, y in
                    (0..<bitmap.width).reduce(best) { max($0, bitmap.red(x: $1, y: y)) }
                }
            }
            return (peak(42..<74), peak(78..<105))
        }
        let first = try bodyBrightness()
        #expect(first.controls == 0, "newly inserted controls must start transparent")
        #expect(first.meta == 0, "newly inserted detail must start transparent")
        try await waitUntil(timeout: timingBudget(.seconds(2))) {
            let sample = try bodyBrightness()
            return sample.controls > 80 && sample.meta > 80
        }
        let outside = CGPoint(x: metrics.cx + 500, y: metrics.top - 400)
        host.pointer(.leftDown, NotchPointer(location: outside, buttons: 1))
        let closing = try bodyBrightness()
        #expect(closing.controls > 0 && closing.meta > 0, "closing must fade drawn content, not remove it")
        try await waitUntil(timeout: timingBudget(.seconds(2))) {
            let sample = try bodyBrightness()
            return sample.controls == 0 && sample.meta == 0
        }
    }

    @Test func fromAnOpenDialTheCaptureShapeAndWarmingMarkShareTheFirstFrame() throws {
        let canvas = ContentCanvas(metrics: metrics)
        let probe = Probe()
        probe.armed = false
        let host = makeHost(canvas) {
            guard probe.armed, probe.frame == nil else { return }
            probe.frame = observe(canvas, from: probe.start)
            Thread.sleep(forTimeInterval: 0.5)
        }
        // Open the dial with a click on the housing; the pointer then rests outside it.
        let housing = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        #expect(host.committed?.isExpanded == true)
        probe.armed = true
        probe.start = .now
        host.hotkey(modelCold: true, microphoneReady: true, appName: "Notes")
        let first = try #require(probe.frame)
        #expect(host.capture == .warming)
        #expect(first.elapsed <= timingBudget(Self.twoFrames), "first frame after \(first.elapsed)")
        #expect(first.shape == .compactCapture(hovered: false))
        if case .live = first.leading {
        } else {
            Issue.record("the leading wing is not the live mark: \(String(describing: first.leading))")
        }
        #expect(first.markDrawn, "the Warming mark was not in the committed tree before the stall")
    }
}
