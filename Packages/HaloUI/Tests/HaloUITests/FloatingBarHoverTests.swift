import AppKit
import QuartzCore
import Testing

@testable import HaloUI

/// The pill under the mark and the bar's answer to the pointer (add-small-requests D5).
@Suite @MainActor struct FloatingBarHoverTests {
    @Test func theWellIsAFullPillWiderThanItIsTall() {
        let well = FloatingBarFrame.wellSize
        #expect(well.width >= 1.4 * well.height)
        // The 18 pt mark keeps at least 4 pt more beside it than above it.
        let mark = HourglassSamples.canvas
        #expect((well.width - mark) / 2 >= (well.height - mark) / 2 + 4)
        #expect(well.height + 2 * HaloTokens.Spacing.xs == FloatingBarFrame.barHeight)
    }

    @Test func theTraceWaitsForThePointerToStayAwayASecond() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var trace = HoverTrace()
        trace.enter(at: start, plays: true)
        trace.enter(at: start, plays: true)
        #expect(trace.count == 1)
        trace.leave(at: start.addingTimeInterval(0.2))
        trace.enter(at: start.addingTimeInterval(1.1), plays: true)
        #expect(trace.count == 1)
        trace.leave(at: start.addingTimeInterval(1.2))
        trace.enter(at: start.addingTimeInterval(2.2), plays: true)
        #expect(trace.count == 2)
    }

    @Test func aLiveMarkOrReduceMotionNeverTraces() {
        var trace = HoverTrace()
        trace.enter(at: .now, plays: false)
        #expect(trace.count == 0)
        #expect(FloatingBarKind.paused(labeled: true).tracesOnHover)
        for kind in [FloatingBarKind.listening(labeled: true), .writing(labeled: false), .ready(labeled: true)] {
            #expect(!kind.tracesOnHover)
        }
    }

    @Test func aPausedMarkDrawsOnePassInInkAndAStateChangeEndsIt() throws {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.apply(FloatingBarModel(kind: .paused(labeled: true), fill: 0.4, frozenElapsed: 12))
        view.traceCount = 1
        let pass = try #require(view.trace.animation(forKey: "trace") as? CAAnimationGroup)
        #expect(pass.repeatCount == 0)
        let draw = try #require(pass.animations?.first as? CABasicAnimation)
        #expect(draw.keyPath == "strokeEnd" && draw.duration == 0.42)
        #expect(view.trace.opacity == 0)
        view.apply(FloatingBarModel(kind: .listening(labeled: true), fill: 0.4))
        #expect(view.trace.animation(forKey: "trace") == nil)
        view.traceCount = 2
        #expect(view.trace.animation(forKey: "trace") == nil)
    }

    @Test func reduceMotionKeepsTheMarkStill() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.apply(
            FloatingBarModel(kind: .paused(labeled: true), fill: 0.4, reduceMotion: true, frozenElapsed: 12))
        view.traceCount = 1
        #expect(view.trace.animation(forKey: "trace") == nil)
    }

    @Test func theMeterDropsTo60InLowPowerMode() {
        #expect(FloatingBarMotion.meterRate(lowPower: true).maximum == 60)
        #expect(FloatingBarMotion.meterRate(lowPower: true).preferred == 60)
        #expect(FloatingBarMotion.meterRate(lowPower: false) == .default)
    }
}
