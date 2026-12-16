import AppKit
import HaloPlatform
@_spi(NotchDiagnostics) import HaloUI
import QuartzCore
import Synchronization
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

        init(metrics: NotchMetrics, level: Double = -12) {
            content = NotchPanelContent(metrics: metrics, level: { level }, actions: NotchContentActions())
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
        func playToastCue(highContrast: Bool) { content.hull.playCue(highContrast: highContrast) }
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

    @MainActor final class AnimationClock {
        let start = CACurrentMediaTime()
        var offset: TimeInterval = 0
        var now: TimeInterval { start + offset }
    }

    private let metrics = NotchMetrics.thisMac
    /// Two display frames at 120 Hz.
    private static let twoFrames = Duration.microseconds(16_667)

    private func makeHost(
        _ canvas: ContentCanvas, clock: @escaping @MainActor () -> TimeInterval = { CACurrentMediaTime() },
        surface: HaloSurface = .island, signpost: (@MainActor (StaticString) -> (@MainActor () -> Void))? = nil,
        stall: @escaping @MainActor () -> Void
    ) -> IslandHost {
        let pointer = NotchTestPointer()
        pointer.location = CGPoint(x: metrics.cx + 500, y: metrics.top - 400)
        var center = NoticeCenter.Dependencies()
        center.announce = { _ in }
        center.defaults = NotchRig.scratchDefaults()
        var deps = IslandHost.Dependencies(
            makeCanvas: { _, _ in canvas }, bar: nil, status: nil, notices: NoticeCenter(center))
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.clock = clock
        deps.popUpMenuOnScreen = { false }
        if let signpost { deps.signpost = signpost }
        deps.flush = {
            CATransaction.flush()
            stall()
        }
        let host = IslandHost(deps)
        var snapshot = IslandHost.Snapshot()
        snapshot.surface = surface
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

    @Test func hotkeySignpostEndsAfterTheFirstWingFrameFlushes() {
        let canvas = ContentCanvas(metrics: metrics)
        var events: [String] = []
        let host = makeHost(
            canvas,
            signpost: { name in
                events.append("begin \(name)")
                #expect(!canvas.isShown)
                return { events.append("end \(name)") }
            },
            stall: {
                #expect(canvas.lastContent?.shape == .compactCapture(hovered: false))
                events.append("flush")
            })

        host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")

        #expect(events == ["begin notchFirstFrame", "flush", "end notchFirstFrame"])
    }

    @Test(arguments: ["floating bar", "no metrics", "locked", "presenting", "user hidden", "microphone blocked"])
    func hotkeyWithoutAWingFrameEmitsNoSignpost(reason: String) {
        let canvas = ContentCanvas(metrics: metrics)
        var names: [String] = []
        let host = makeHost(
            canvas, surface: reason == "floating bar" ? .floatingBar : .island,
            signpost: { name in
                names.append("\(name)")
                return {}
            }, stall: {})
        var snapshot = host.snapshot
        switch reason {
        case "no metrics": snapshot.metrics = nil
        case "locked": snapshot.locked = true
        case "presenting": snapshot.hide = .hiddenWhilePresenting
        case "user hidden": snapshot.hide = .hiddenUntilNextLaunch
        default: break
        }
        host.update(snapshot)

        host.hotkey(modelCold: false, microphoneReady: reason != "microphone blocked", appName: "Notes")

        #expect(names.isEmpty)
    }

    @Test func dialAndRecentSignpostsEndAtTheirFirstFlushedFrames() throws {
        let canvas = ContentCanvas(metrics: metrics)
        var events: [String] = []
        let host = makeHost(
            canvas,
            signpost: { name in
                events.append("begin \(name)")
                return {
                    events.append("end \(name)")
                    if case .dial(let body)? = canvas.lastContent?.body {
                        #expect(body.shelf.map(\.id) == ("\(name)" == "notchHubOpen" ? ["earlier"] : []))
                    } else {
                        Issue.record("missing committed dial at the end of \(name)")
                    }
                }
            },
            stall: { events.append("flush") })
        var snapshot = host.snapshot
        snapshot.settings.showRecentDictations = true
        host.update(snapshot)
        host.setShelf([
            NotchShelfRow(
                id: "earlier", time: "13:41", app: "Notes", duration: 4, preview: "Earlier", outcome: .inserted)
        ])

        let housing = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        guard case .dial(let dial)? = canvas.lastContent?.body else {
            Issue.record("housing click did not open the dial")
            return
        }
        let recent = try #require(dial.slots[4])
        try #require(recent.id == .recent)
        host.perform(recent.action)
        try #require(canvas.lastContent?.shape == .hub(rows: 1, withText: false))
        host.perform(recent.action)
        #expect(canvas.lastContent?.shape == .dial(withText: false))

        #expect(
            events == ["begin notchOpen", "flush", "end notchOpen", "begin notchHubOpen", "flush", "end notchHubOpen"])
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

    @Test func closingMidOpenToCaptureKeepsTheFadeLeadAndSpringMomentum() async throws {
        let canvas = ContentCanvas(metrics: metrics)
        let clock = AnimationClock()
        let host = makeHost(canvas, clock: { clock.now }, stall: {})
        var snapshot = host.snapshot
        snapshot.state = .listening(.toggle, sessionID: UUID())
        host.update(snapshot)

        let housing = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        let open = try #require(canvas.lastContent)
        try #require(open.shape == .capturingDial)
        let hull = canvas.content.hull.hull
        let opening = try #require(hull.animation(forKey: "path") as? CAKeyframeAnimation)
        let openingPaths = try #require(opening.values as? [CGPath])
        let path = try #require(hull.path)

        clock.offset = 2.0 / 120
        let outside = CGPoint(x: metrics.cx + 500, y: metrics.top - 400)
        host.pointer(.leftDown, NotchPointer(location: outside, buttons: 1))

        #expect(canvas.lastContent?.body == open.body, "the capturing controls must fade, not vanish")
        #expect(canvas.lastContent?.contentShown == false)
        #expect(hull.path == path, "only the outgoing body changes before the retract lead elapses")
        #expect(!canvas.acceptsBodyClicks)
        #expect(canvas.ignoresMouseEvents)

        // At the end of the lead the opening hull is still expanding. Sample the installed CA paths
        // at that reversal and compare their one-frame displacement, allowing for pixel snapping.
        let reversalFrame = 7
        clock.offset = Double(reversalFrame) / 120
        let compact = NotchLayout.target(.compactCapture(hovered: false), metrics: metrics)
        try await waitUntil(timeout: timingBudget(.seconds(2))) { canvas.lastTarget == compact }
        let closing = try #require(hull.animation(forKey: "path") as? CAKeyframeAnimation)
        let closingPaths = try #require(closing.values as? [CGPath])
        try #require(openingPaths.count > reversalFrame && closingPaths.count > 1)
        let before = openingPaths[reversalFrame].boundingBoxOfPath.width
        let prior = openingPaths[reversalFrame - 1].boundingBoxOfPath.width
        let after = closingPaths[1].boundingBoxOfPath.width
        #expect(closingPaths[0] == openingPaths[reversalFrame], "the retract must start at the in-flight path")
        #expect(after > before, "the first retract frame must keep the opening momentum")
        #expect(abs((before - prior) - (after - before)) <= 3)
        #expect(closingPaths.last == hull.path)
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

    @Test func coldCaptureDrawsFromTheWaistBeforeListeningFillsFromTheBottom() throws {
        try NotchWingMark.withSystemReduceMotionOverride(false) {
            // A 40 percent listening fill reaches the bottom band but not the waist.
            let canvas = ContentCanvas(metrics: metrics, level: -36)
            let markX = canvas.content.bounds.midX - metrics.n / 2 - 6 - 9
            let markY = metrics.h / 2
            func ink(in bitmap: CARenderedView.Bitmap, rows: Range<Int>) -> UInt8 {
                let scale = Int(bitmap.scale)
                let x = Int(markX * bitmap.scale)
                let y = Int(markY * bitmap.scale)
                return rows.reduce(0) { peak, row in
                    ((x - 8 * scale)..<(x + 8 * scale)).reduce(peak) {
                        max($0, bitmap.red(x: $1, y: y + row))
                    }
                }
            }

            let clock = AnimationClock()
            let host = makeHost(canvas, clock: { clock.now }, stall: {})
            host.hotkey(modelCold: true, microphoneReady: true, appName: "Notes")
            let warmStart = clock.start
            let warming = try CARenderedView.render(canvas.content, time: warmStart + 0.07)
            let warmed = try CARenderedView.render(canvas.content, time: warmStart + 0.25)
            let waist = -2..<2
            let top = -17 ..< -13
            let bottom = 13..<17
            #expect(ink(in: warming, rows: waist) > ink(in: warming, rows: bottom))
            #expect(ink(in: warming, rows: waist) > ink(in: warming, rows: top))
            #expect(ink(in: warmed, rows: bottom) > ink(in: warming, rows: bottom))
            #expect(ink(in: warmed, rows: top) > ink(in: warming, rows: top))

            var snapshot = host.snapshot
            snapshot.state = .listening(.toggle, sessionID: UUID())
            host.update(snapshot)
            let listening = try CARenderedView.render(canvas.content)
            #expect(ink(in: listening, rows: bottom) > ink(in: listening, rows: waist))
            #expect(ink(in: listening, rows: waist) < ink(in: warming, rows: waist))
            #expect(ink(in: listening, rows: top) == ink(in: warming, rows: top))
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

    /// add-notch-membrane task 4.4 and 6.2: from a drawn swell, the hotkey's first wing frame comes before any
    /// window-list read and before any approach-window call; the approach window leaves on the next main-queue turn,
    /// still without a read, and a sample that arrives after the wings never reaches the hull.
    @Test func hotkeyFromADrawnSwellMakesNoReadAndNoApproachCallBeforeTheWings() async throws {
        let reads = Atomic<Int>(0)
        let gaps = MenuBarGaps(
            reader: {
                reads.add(1, ordering: .sequentiallyConsistent)
                return []
            }, sleep: { try? await Task.sleep(for: $0) }, primaryHeight: { NotchMetrics.thisMac.frame.height })
        defer { gaps.setPeriodic(false) }
        let clock = NotchMembraneTests.Clock()
        let rig = NotchRig(gaps: gaps, clock: { clock.now }, membranePopUpRead: { false })
        rig.update { $0.reduceMotion = false }
        for (y, advance) in [(metrics.h + 60, 0.1), (metrics.h + 37, 0.1), (metrics.h + 36, 0.01)] {
            clock.now += advance
            rig.pointer.location = rig.global(x: 0, y: y)
            rig.host.membraneSample(NotchPointer(location: rig.global(x: 0, y: y), buttons: 0))
        }
        try await waitUntil(timeout: timingBudget(.seconds(2))) { rig.host.membraneDrawn }
        let readsBefore = reads.load(ordering: .sequentiallyConsistent)
        let approachChanges = rig.canvas.approachChanges
        var atWings: (reads: Int, approachChanges: Int)?
        rig.canvas.afterCommit = {
            if atWings == nil {
                atWings = (reads.load(ordering: .sequentiallyConsistent), rig.canvas.approachChanges)
            }
        }

        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")

        let first = try #require(atWings)
        #expect(rig.canvas.commits.last?.target.swell == 0, "the wings replace the swell")
        #expect(first.reads == readsBefore, "no window-list read before the first wing frame")
        #expect(first.approachChanges == approachChanges, "no approach-window call before the first wing frame")
        let wings = rig.canvas.commits.count
        clock.now += 0.02
        rig.host.membraneSample(NotchPointer(location: rig.global(x: 10, y: metrics.h + 20), buttons: 0))
        #expect(rig.canvas.commits.count == wings, "a sample after the wings never reaches the hull")
        await NotchRig.turn()
        #expect(!rig.canvas.approachActive, "the approach window leaves on the next turn")
        #expect(reads.load(ordering: .sequentiallyConsistent) == readsBefore)
    }
}
