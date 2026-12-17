import AppKit
import QuartzCore
import Testing

@testable import HaloUI

/// The Listening fill's liquid edge (update-live-mark-surface): it laps while the level changes, settles flat within
/// 300 ms of the voice stopping, and never moves on a steady level, in room noise or in a still.
@Suite struct LiquidSurfaceTests {
    private static let bar: CGFloat = 18
    private static let plate: CGFloat = 75

    /// Drives a surface the way the app does: one raw level per audio cycle, the capture's one-pole smoother (15 ms
    /// up, 120 ms down), then one `step` per display frame.
    private struct Feed {
        var surface = LiquidSurface()
        let hz: Double
        let cycle: Double
        private var smoothed: Double
        private var nextCycle = 0.0
        private var frame = 0

        init(hz: Double, cycle: Double = 512.0 / 48_000, from level: Double) {
            self.hz = hz
            self.cycle = cycle
            smoothed = level
        }

        var time: Double { Double(frame) / hz }

        mutating func run(for seconds: Double, raw: (Double) -> Double, each: (Double, CGFloat, LiquidSurface) -> Void)
        {
            let end = time + seconds
            while time < end {
                while nextCycle <= time {
                    let target = raw(nextCycle)
                    let tau = target > smoothed ? HaloTokens.Motion.liveAttack : HaloTokens.Motion.liveRelease
                    smoothed += (target - smoothed) * (1 - exp(-cycle / tau))
                    nextCycle += cycle
                }
                let fill = FloatingBarReducer.fillFraction(smoothed)
                surface.step(fill: fill, at: time)
                each(time, fill, surface)
                frame += 1
            }
        }
    }

    private func height(_ surface: LiquidSurface, fill: CGFloat, ribbon: CGFloat = bar) -> CGFloat {
        surface.amplitude(waterline: fill * ribbon, ribbonHeight: ribbon)
    }

    // MARK: Amplitude

    @Test(arguments: [60.0, 120.0])
    func steadyLevelIsStill(hz: Double) {
        var surface = LiquidSurface()
        for frame in 0...Int(2 * hz) {
            surface.step(fill: FloatingBarReducer.fillFraction(-20), at: Double(frame) / hz)
            #expect(surface.isFlat)
            #expect(surface.phase == 0)
        }
    }

    @Test func aJumpLapsOnTheNextFrame() {
        var surface = LiquidSurface()
        surface.step(fill: 0.3, at: 0)
        #expect(surface.isFlat, "The first frame only records the fill")
        surface.step(fill: 0.6, at: 1.0 / 120)
        let first = height(surface, fill: 0.6)
        #expect(first > 0)
        #expect(first <= 1.25)
        #expect(surface.phase > 0)
    }

    /// Syllables at 4 Hz between -40 and -12 dBFS: the edge laps, and never past the maximum.
    @Test(arguments: [60.0, 120.0])
    func speechLaps(hz: Double) {
        var feed = Feed(hz: hz, from: -40)
        var tallest: CGFloat = 0
        var moving = 0
        var frames = 0
        feed.run(
            for: 2, raw: { ($0 * 4).truncatingRemainder(dividingBy: 1) < 0.5 ? -12 : -40 },
            each: { _, fill, surface in
                let drawn = height(surface, fill: fill)
                tallest = max(tallest, drawn)
                frames += 1
                if drawn > 0 { moving += 1 }
            })
        #expect(tallest > 0.8)
        #expect(tallest <= 1.25)
        #expect(Double(moving) > 0.5 * Double(frames))
    }

    /// Loudest to quietest, at both display rates and at both common audio cycle sizes.
    @Test(arguments: [60.0, 120.0], [512.0 / 48_000, 1_024.0 / 48_000])
    func silenceSettlesFlatWithin300Milliseconds(hz: Double, cycle: Double) {
        for voice in [0.0, -10, -20, -30] {
            for quiet in [-50.0, -60, -65, -70, -100] {
                var feed = Feed(hz: hz, cycle: cycle, from: voice)
                feed.run(for: 0.5, raw: { _ in voice }, each: { _, _, _ in })
                let stopped = feed.time
                var lastWave = stopped
                feed.run(
                    for: 1, raw: { _ in quiet }, each: { time, _, surface in if !surface.isFlat { lastWave = time } })
                #expect(lastWave - stopped <= 0.3, "\(voice) to \(quiet): \(lastWave - stopped)")
            }
        }
    }

    /// Room noise around -50 dBFS whose level varies by 3 dB (one standard deviation) from one audio cycle to the next.
    @Test(arguments: [60.0, 120.0])
    func roomNoiseStaysFlat(hz: Double) {
        var random = SeededGenerator(state: 7)
        var feed = Feed(hz: hz, from: -50)
        var waves = 0
        feed.run(
            for: 20,
            raw: { _ in
                // Twelve uniforms make a good enough normal.
                let sum = (0..<12).reduce(0.0) { total, _ in total + Double.random(in: 0...1, using: &random) }
                return -50 + 3 * (sum - 6)
            }, each: { _, _, surface in if !surface.isFlat { waves += 1 } })
        #expect(waves == 0)
    }

    @Test func frameTimeIsClamped() {
        func stepped(after dt: Double) -> LiquidSurface {
            var surface = LiquidSurface()
            surface.step(fill: 0.3, at: 10)
            surface.step(fill: 0.6, at: 10 + dt)
            return surface
        }
        func swell(_ surface: LiquidSurface) -> CGFloat { height(surface, fill: 0.5) }
        #expect(abs(swell(stepped(after: 5)) - swell(stepped(after: 1.0 / 30))) < 0.000_1)
        #expect(abs(swell(stepped(after: 0)) - swell(stepped(after: 1.0 / 240))) < 0.000_1)
        #expect(abs(swell(stepped(after: -1)) - swell(stepped(after: 1.0 / 240))) < 0.000_1)
    }

    @Test func theWaveStaysInsideTheRibbon() {
        var surface = LiquidSurface()
        surface.step(fill: 0.2, at: 0)
        for frame in 1...6 { surface.step(fill: 0.9, at: Double(frame) / 120) }
        #expect(height(surface, fill: 0.5) > 0.3)
        #expect(height(surface, fill: 0) == 0)
        #expect(height(surface, fill: 1) == 0)
        #expect(abs(height(surface, fill: 0.01) - 0.18) < 0.001)
        #expect(abs(height(surface, fill: 0.99) - 0.18) < 0.001)
    }

    @Test func theWaveScalesWithTheRibbon() {
        var surface = LiquidSurface()
        surface.step(fill: 0.2, at: 0)
        var tallest: CGFloat = 0
        for frame in 1...60 {
            surface.step(fill: frame < 30 ? 0.2 + CGFloat(frame) * 0.02 : 0.8, at: Double(frame) / 120)
            let bar = height(surface, fill: 0.5)
            let plate = height(surface, fill: 0.5, ribbon: Self.plate)
            #expect(abs(plate - bar * 75 / 18) < 0.000_1)
            tallest = max(tallest, plate)
        }
        #expect(tallest > 1)
        #expect(tallest <= 1.25 * 75 / 18)
    }

    // MARK: Path

    private func points(_ path: CGPath) -> [CGPoint] {
        var found: [CGPoint] = []
        path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint || element.pointee.type == .addLineToPoint {
                found.append(element.pointee.points[0])
            }
        }
        return found
    }

    @Test func flatPathIsTheRectangleUpToTheWaterline() {
        var samples = LiquidSurface.sampleBuffer()
        let path = LiquidSurface.path(side: 18, waterline: 7.5, amplitude: 0, phase: 1, samples: &samples)
        #expect(path.isRect(nil))
        #expect(path.boundingBoxOfPath == CGRect(x: -1, y: -1, width: 20, height: 8.5))
        let empty = LiquidSurface.path(side: 18, waterline: 0, amplitude: 0, phase: 0, samples: &samples)
        #expect(empty.boundingBoxOfPath.isEmpty)
    }

    @Test func wavyPathIsOneSineAcrossTheBox() {
        var samples = LiquidSurface.sampleBuffer()
        let path = LiquidSurface.path(side: 18, waterline: 9, amplitude: 1.25, phase: 0, samples: &samples)
        let edge = points(path).filter { $0.y > 0 && $0.x >= 0 && $0.x <= 18 }
        #expect(edge.count == 33)
        #expect(edge.first?.x == 0)
        #expect(edge.last?.x == 18)
        #expect(edge.allSatisfy { abs($0.y - 9) <= 1.25 + 0.000_1 })
        #expect((edge.map(\.y).max() ?? 0) > 9 + 1.25 * 0.99)
        // 1.5 cycles: two crests and one trough at phase 0.
        let crests = (1..<32).filter { edge[$0].y > edge[$0 - 1].y && edge[$0].y >= edge[$0 + 1].y }
        #expect(crests.count == 2)
        #expect(samples.count == LiquidSurface.segments + 5)
    }

    @Test func crestsDriftRightward() {
        var samples = LiquidSurface.sampleBuffer()
        func crest(_ phase: CGFloat) -> CGFloat {
            let path = LiquidSurface.path(side: 18, waterline: 9, amplitude: 1, phase: phase, samples: &samples)
            let edge = points(path).filter { $0.y > 0 && $0.x >= 0 && $0.x < 9 }
            return edge.max { $0.y < $1.y }?.x ?? 0
        }
        #expect(crest(0.8) > crest(0))
    }
}

/// SplitMix64, so the noise is the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The mark draws the surface only in frames its display link drives.
@Suite @MainActor struct LiquidSurfaceMarkTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private final class Level {
        var value = -40.0
    }

    /// A listening mark three frames after the level jumped.
    private func lapping(
        ribbonHeight: CGFloat = 18, reduceMotion: Bool = false, activity: NotchMeterActivity? = nil
    ) -> (HourglassMarkView, Level) {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        let level = Level()
        view.ribbonHeight = ribbonHeight
        view.level = { level.value }
        view.meterActivity = activity
        view.apply(FloatingBarModel(kind: .listening(labeled: false), reduceMotion: reduceMotion, startedAt: t0))
        view.sampleMeterFrame(at: 1)
        level.value = -15
        for frame in 1...3 { view.sampleMeterFrame(at: 1 + Double(frame) / 120) }
        return (view, level)
    }

    private func isFlat(_ view: HourglassMarkView) -> Bool { view.levelMask.path?.isRect(nil) == true }

    @Test(arguments: [18.0, 24, 75])
    func aJumpDrawsAWaveInAWholeBoxMask(ribbonHeight: CGFloat) {
        let (view, _) = lapping(ribbonHeight: ribbonHeight)
        defer { view.apply(.hidden) }
        #expect(!isFlat(view))
        #expect(view.levelMask.bounds == CGRect(x: 0, y: 0, width: ribbonHeight, height: ribbonHeight))
        #expect(view.levelMask.position == CGPoint(x: ribbonHeight / 2, y: ribbonHeight / 2))
        #expect((view.levelMask.animationKeys() ?? []).isEmpty)
        #expect(abs(view.fillHeight - 0.75 * ribbonHeight) < 0.001)
    }

    @Test func everyStillIsFlat() {
        let others: [FloatingBarModel] = [
            {
                var hold = FloatingBarModel(kind: .listening(labeled: false), fill: 0.75, startedAt: t0)
                hold.finalizingSince = t0
                return hold
            }(),
            FloatingBarModel(kind: .writing(labeled: false), showStreak: true, startedAt: t0),
            FloatingBarModel(kind: .writing(labeled: false), reduceMotion: true, startedAt: t0),
            FloatingBarModel(kind: .ready(labeled: false), fill: FloatingBarMotion.lowerLobeFraction, startedAt: t0),
            FloatingBarModel(kind: .paused(labeled: false), fill: 0.75, startedAt: t0),
            FloatingBarModel(kind: .notice(NoticeCatalog.d11())),
            .hidden,
        ]
        for other in others {
            let (view, _) = lapping()
            let waterline = view.fillHeight
            view.apply(other)
            #expect(isFlat(view), "\(other.kind)")
            #expect(view.isSampling == false, "\(other.kind)")
            #expect((view.levelMask.animationKeys() ?? []).isEmpty, "\(other.kind)")
            if other.finalizingSince != nil || other.kind == .paused(labeled: false) {
                #expect(view.fillHeight == waterline, "The fill does not move when the edge goes flat")
            }
        }
    }

    @Test func reduceMotionStaysFlat() {
        let (view, _) = lapping(ribbonHeight: 75, reduceMotion: true)
        defer { view.apply(.hidden) }
        #expect(view.isSampling)
        #expect(isFlat(view))
        #expect(abs(view.fillHeight - 0.75 * 75) < 0.001)
    }

    @Test func aNewSessionStartsFlat() {
        let (view, _) = lapping()
        defer { view.apply(.hidden) }
        view.apply(FloatingBarModel(kind: .paused(labeled: false), fill: 0.75, startedAt: t0))
        view.apply(FloatingBarModel(kind: .listening(labeled: false), startedAt: t0))
        #expect(isFlat(view))
        #expect(view.surface == LiquidSurface())
    }

    /// A stopped meter holds its fill, but the wave on top still settles.
    @Test func aStoppedMeterSettlesFlat() {
        let (view, level) = lapping()
        defer { view.apply(.hidden) }
        level.value = FloatingBarMotion.stoppedLevelDBFS
        for frame in 4...40 { view.sampleMeterFrame(at: 1 + Double(frame) / 120) }
        #expect(isFlat(view))
        #expect(abs(view.fillHeight - 0.75 * 18) < 0.001)
    }

    /// The notch stops its link after 300 ms below the gate. The frame that stays on screen is flat.
    @Test func theNotchPausesOnAFlatEdge() {
        let (view, level) = lapping(activity: NotchMeterActivity { false })
        defer { view.apply(.hidden) }
        #expect(!isFlat(view))
        level.value = -55
        view.sampleMeterFrame(at: 1.5)
        #if DEBUG
            #expect(view.hasRunningDisplayLink == false)
        #endif
        #expect(isFlat(view))
        #expect(view.surface == LiquidSurface(), "Waking starts from a flat edge")
    }

    @Test func aSteadyFlatEdgeWritesNothing() {
        let (view, _) = lapping()
        defer { view.apply(.hidden) }
        for frame in 4...60 { view.sampleMeterFrame(at: 1 + Double(frame) / 120) }
        let settled = view.levelMask.path
        view.sampleMeterFrame(at: 1.6)
        #expect(isFlat(view))
        #expect(view.levelMask.path === settled)
    }

    @Test func warmupGrowsTheWholeMaskFromTheWaist() throws {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.apply(
            FloatingBarModel(kind: .listening(labeled: false), startedAt: t0), warmingSince: CACurrentMediaTime())
        let draw = try #require(view.levelMask.animation(forKey: "drawOn") as? CABasicAnimation)
        #expect(draw.keyPath == "path")
        let from = try #require(draw.fromValue).self as! CGPath
        #expect(from.boundingBoxOfPath == CGRect(x: 0, y: 7.5, width: 18, height: 3))
        view.apply(FloatingBarModel(kind: .listening(labeled: false), startedAt: t0))
        defer { view.apply(.hidden) }
        #expect(view.levelMask.animation(forKey: "drawOn") == nil)
    }
}
