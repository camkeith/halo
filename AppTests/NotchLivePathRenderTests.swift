import AppKit
import HaloPlatform
@_spi(NotchDiagnostics) import HaloUI
import QuartzCore
import Testing

@testable import Halo

/// The production panel content, rendered by Core Animation (improve-notch-island D22): the black hull is
/// symmetric on the notch axis and spans the shape's walls at settled states and sampled transition frames.
/// Settled states also require foreground in their designed content regions. Uses `CARenderedView` from
/// `CARendererProofTests`; not behind the capture-skip flag.
@MainActor @Suite struct NotchLivePathRenderTests {
    private let metrics = NotchMetrics.thisMac

    /// The content in a window that is never ordered in, so AppKit builds its layer tree.
    private func makeContent() -> NotchPanelContent {
        let content = NotchPanelContent(metrics: metrics, level: { -42 }, actions: NotchContentActions())
        windows.append(CARenderedView.offscreenWindow(for: content))
        return content
    }

    private let windows = WindowKeeper()

    @MainActor private final class MeterFixture {
        var meter = CaptureMeter()
        var reading = CaptureMeterReading(
            lowDBFS: -100, highDBFS: -100, gateOpened: false, gateOpen: false, digitalSilence: false)

        func sample(_ samples: [Float]) {
            reading = meter.process(samples: samples, durationSeconds: 0.03)
        }
    }

    @Test func listeningMarkPausesOnTheQuietGateAndResumesOnVoice() throws {
        try NotchWingMark.withSystemReduceMotionOverride(false) {
            let meter = MeterFixture()
            let quiet = [Float](repeating: 0, count: 480)
            let voice = [Float](repeating: 0.2, count: 480)
            meter.sample(voice)
            let activity = NotchMeterActivity { meter.reading.gateOpen }
            let content = NotchPanelContent(
                metrics: metrics, level: { -42 }, actions: NotchContentActions(), meterActivity: activity)
            windows.append(CARenderedView.offscreenWindow(for: content))
            let state = try fixture("capture-listening-high")
            show(content, state, target: NotchLayout.target(state.shape, metrics: metrics))
            content.layoutSubtreeIfNeeded()
            try #require(NotchWingMark.hasRunningDisplayLink(in: content))

            // The first quiet buffer still contains the low-pass filter's decay from the voice sample.
            meter.sample(quiet)
            meter.sample(quiet)
            try #require(!meter.reading.gateOpen)
            NotchWingMark.sampleMeterFrame(in: content, at: 0)
            NotchWingMark.sampleMeterFrame(in: content, at: 0.299)
            #expect(NotchWingMark.hasRunningDisplayLink(in: content))
            NotchWingMark.sampleMeterFrame(in: content, at: 0.3)
            #expect(!NotchWingMark.hasRunningDisplayLink(in: content))
            #expect(!meter.reading.digitalSilence)

            meter.sample(voice)
            try #require(meter.reading.gateOpened)
            activity.wake()
            #expect(NotchWingMark.hasRunningDisplayLink(in: content))
            meter.sample(quiet)
            meter.sample(quiet)
            try #require(!meter.reading.gateOpen)
            NotchWingMark.sampleMeterFrame(in: content, at: 1)
            #expect(NotchWingMark.hasRunningDisplayLink(in: content), "renewed silence starts a fresh interval")

            let paused = try fixture("capture-paused")
            show(content, paused, target: NotchLayout.target(paused.shape, metrics: metrics))
            content.layoutSubtreeIfNeeded()
            activity.wake()
            #expect(!NotchWingMark.hasRunningDisplayLink(in: content), "a gate edge cannot restart paused capture")
        }
    }

    /// The app's layout call, as a model value with actions off.
    private func show(_ content: NotchPanelContent, _ state: NotchContentState, target: NotchShape) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.show(state, target: target, spring: nil, at: CACurrentMediaTime())
        CATransaction.commit()
    }

    private func fixture(_ name: String) throws -> NotchContentState {
        try #require(NotchFixtures.state(name, metrics: metrics), "no fixture \(name)")
    }

    private func notice(width: CGFloat) -> NotchContentState {
        let d1 = NoticeCatalog.d1(app: "Microsoft Word")
        return NotchContentState(
            metrics: metrics, shape: .notice(width: width), leading: .still(badge: d1.role), body: .notice(d1))
    }

    @Test func deviceFixtureDoesNotRenderOrReportSyntheticMetrics() {
        var rendered = false
        let receipt = NotchFixtures.showOnDevice("capture-listening-low", liveMetrics: nil) { _ in rendered = true }
        #expect(!rendered)
        #expect(receipt == "notch fixture unavailable: no eligible built-in screen")
    }

    @Test func deviceFixtureReportsTheMetricsItRendered() throws {
        // Inject different values so the snapshot defaults cannot satisfy the positive control.
        var measured = metrics
        measured.leftAuxWidth += 2
        var content: NotchContentState?
        let receipt = NotchFixtures.showOnDevice("capture-listening-low", liveMetrics: measured) { content = $0 }
        let rendered = try #require(content)
        #expect(rendered.metrics == measured)
        #expect(rendered.shape == .compactCapture(hovered: false))
        #expect(receipt == "notch fixture source=live-built-in N=183 cx=864.5 H=32 M=34")
    }

    @Test func maskProofSelfCheck() throws {
        let content = makeContent()
        let state = try fixture("dial")
        show(content, state, target: NotchLayout.target(state.shape, metrics: metrics))
        // Swap the hull's mask for one over the left half, with the hull itself hidden: only content can draw.
        let half = CAShapeLayer()
        half.frame = content.host.bounds
        half.path = CGPath(
            rect: CGRect(x: 0, y: 0, width: content.bounds.width / 2, height: content.bounds.height), transform: nil)
        content.host.layer?.mask = half
        content.hull.root.isHidden = true
        defer {
            content.host.layer?.mask = content.hull.mask
            content.hull.root.isHidden = false
        }
        let bitmap = try CARenderedView.render(content)
        var left = 0
        var right = 0
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.drawn(x: x, y: y) {
                if x < bitmap.width / 2 { left += 1 } else { right += 1 }
            }
        }
        #expect(left > 0, "the dial drew no content at all")
        #expect(right == 0, "\(right) content pixels outside the half mask: the mask does not hold")
    }

    @Test func settledStatesAreSymmetricAndContained() throws {
        // D2, D10 and D12 to D15: test windows in notch-axis coordinates, not renderer frames.
        // Keep them inside the walls, away from the lower edge and separate from neighboring content.
        let mark = CGRect(x: -116, y: 7, width: 17, height: 18)
        let awareMark = CGRect(x: -103, y: 7, width: 5, height: 18)
        let reading = CGRect(x: 99, y: 7, width: 32, height: 18)
        let noticeTitle = CGRect(x: -145, y: metrics.t + 8, width: 125, height: 16)
        let wideNoticeTitle = noticeTitle.offsetBy(dx: -40, dy: 0)
        let controls = CGRect(x: -146, y: metrics.t + 10, width: 36, height: 24)
        let words = CGRect(x: -146, y: metrics.t + 62, width: 180, height: 36)
        let shelf = CGRect(x: -146, y: metrics.t + 146, width: 180, height: 28)
        let states: [(String, NotchContentState, [CGRect])] = [
            ("compact capture", try fixture("capture-listening-high"), [mark, reading]),
            ("compact notice", try fixture("notice-compact-warning"), [mark, reading]),
            ("aware", try fixture("aware-p2"), [awareMark]),
            ("notice 320", notice(width: 320), [mark, noticeTitle]),
            ("notice 400", notice(width: 400), [mark, wideNoticeTitle]),
            ("dial", try fixture("dial"), [mark, controls, words]),
            ("short dial", try fixture("dial-short"), [mark, controls]),
            ("hub", try fixture("hub-3"), [mark, controls, shelf]),
        ]
        for (name, state, regions) in states {
            try check(name, state, target: NotchLayout.target(state.shape, metrics: metrics), foreground: regions)
        }
    }

    @Test func transitionFramesAreSymmetricAndContained() throws {
        let capture = try fixture("capture-listening-high")
        let dial = try fixture("dial")
        let rest = NotchLayout.target(.rest, metrics: metrics)
        let aware = NotchLayout.target(.aware(notice: false), metrics: metrics)
        let transitions: [(String, IslandSpring, NotchShape, NotchContentState)] = [
            ("morph", .morph, rest, capture),
            ("unfold", .unfold, aware, dial),
            ("retract", .retract, NotchLayout.target(dial.shape, metrics: metrics), dial),
        ]
        for (name, spring, from, state) in transitions {
            let to = name == "retract" ? rest : NotchLayout.target(state.shape, metrics: metrics)
            for milliseconds in [50, 120, 250] {
                let frame = Self.sample(from: from, to: to, spring: spring, at: Double(milliseconds) / 1_000)
                try check("\(name) \(milliseconds) ms", state, target: frame)
            }
        }
    }

    /// add-notch-membrane M18: a membrane frame. The black under the swell centre reaches H + A within one device
    /// pixel, the walls sit at the leaning sides, and the membrane draws no content.
    @Test func membraneFrameReachesTheSwellUnderThePointer() throws {
        let content = makeContent()
        var state = NotchContentState(metrics: metrics, shape: .rest, contentShown: false)
        state.membraneOnly = true
        for point in [CGPoint(x: 0, y: metrics.h + 6), CGPoint(x: -40, y: 50)] {
            let target = NotchMembrane.target(pointer: point, metrics: metrics)
            show(content, state, target: target)
            let bitmap = try CARenderedView.render(content)
            let scale = bitmap.scale
            let pw = content.bounds.width
            let column = Int(((pw / 2 + target.swellX) * scale).rounded(.down))
            var depth = 0
            while depth < bitmap.height, bitmap.drawn(x: column, y: depth) { depth += 1 }
            let expected = (metrics.h + target.swell) * scale
            #expect(abs(CGFloat(depth) - expected) <= 1.5, "swell at \(point): \(depth) px, not \(expected)")
            let mid = Int((metrics.h / 2 * scale).rounded(.down))
            let run = try #require(bitmap.run(y: mid))
            let left = (pw / 2 - (target.w - target.tilt)) * scale
            let right = (pw / 2 + target.w + target.tilt) * scale
            #expect(abs(CGFloat(run.first) - left) <= 1, "left wall at \(run.first), not \(left)")
            #expect(abs(CGFloat(run.last + 1) - right) <= 1, "right wall at \(run.last + 1), not \(right)")
        }
    }

    /// At y = H/2 the black run spans [Pw/2 − w, Pw/2 + w] within one device pixel and is symmetric; at y = T + 10
    /// no content pixel lies outside the hull's run.
    private func check(
        _ name: String, _ state: NotchContentState, target: NotchShape, foreground: [CGRect] = []
    ) throws {
        let content = makeContent()
        show(content, state, target: target)
        let bitmap = try CARenderedView.render(content)
        let scale = bitmap.scale
        let pw = content.bounds.width
        let mid = Int((metrics.h / 2 * scale).rounded(.down))
        let run = try #require(bitmap.run(y: mid), "\(name): no black at y = H/2")
        let expectedFirst = (pw / 2 - target.w) * scale
        let expectedEnd = (pw / 2 + target.w) * scale
        #expect(
            abs(CGFloat(run.first) - expectedFirst) <= 1, "\(name): left wall at \(run.first), not \(expectedFirst)")
        #expect(
            abs(CGFloat(run.last + 1) - expectedEnd) <= 1, "\(name): right wall at \(run.last + 1), not \(expectedEnd)")
        let centre = CGFloat(run.first + run.last + 1) / 2
        #expect(abs(centre - pw / 2 * scale) <= 1, "\(name): run centred at \(centre), axis \(pw / 2 * scale)")

        // Keep the mask and hull unchanged for the foreground comparison.
        content.host.isHidden = true
        let hullOnly = try CARenderedView.render(content)
        content.host.isHidden = false

        for region in foreground {
            let pixels = foregroundPixels(in: region.offsetBy(dx: pw / 2, dy: 0), bitmap: bitmap, hull: hullOnly)
            #expect(pixels >= 8, "\(name): only \(pixels) foreground pixels in \(region)")
        }

        // Nothing may draw outside the hull's run at T + 10.
        let row = Int(((metrics.t + 10) * scale).rounded(.down))
        guard row < bitmap.height else { return }
        let hullRun = hullOnly.run(y: row)
        for x in 0..<bitmap.width where bitmap.drawn(x: x, y: row) {
            guard let hullRun else {
                Issue.record("\(name): content at x \(x), y = T + 10 below a hull that does not reach it")
                return
            }
            if x < hullRun.first - 1 || x > hullRun.last + 1 {
                Issue.record("\(name): content at x \(x) outside the hull's run \(hullRun.first)...\(hullRun.last)")
                return
            }
        }
    }

    /// Count visible RGB differences from the hull-only control, not opaque black or antialiasing noise.
    private func foregroundPixels(
        in region: CGRect, bitmap: CARenderedView.Bitmap, hull: CARenderedView.Bitmap
    ) -> Int {
        let scale = bitmap.scale
        var count = 0
        for y in Int((region.minY * scale).rounded(.up))..<Int((region.maxY * scale).rounded(.down)) {
            for x in Int((region.minX * scale).rounded(.up))..<Int((region.maxX * scale).rounded(.down)) {
                guard bitmap.drawn(x: x, y: y), hull.drawn(x: x, y: y) else { continue }
                let offset = (y * bitmap.width + x) * 4
                if (offset..<(offset + 3)).contains(where: { Int(bitmap.bytes[$0]) - Int(hull.bytes[$0]) > 24 }) {
                    count += 1
                }
            }
        }
        return count
    }

    /// One frame of a transition, each scalar on its own spring from the same start.
    static func sample(from: NotchShape, to: NotchShape, spring: IslandSpring, at time: Double) -> NotchShape {
        func value(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            CGFloat(IslandMovement(spring: spring, from: Double(a), to: Double(b)).value(at: time))
        }
        return NotchShape(
            w: value(from.w, to.w), d: value(from.d, to.d), e: value(from.e, to.e), r: value(from.r, to.r))
    }
}

/// Keeps the never-ordered-in windows alive for the test's duration.
@MainActor final class WindowKeeper {
    private var windows: [NSWindow] = []
    func append(_ window: NSWindow) { windows.append(window) }
}
