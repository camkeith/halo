import AppKit
import HaloUI
import Testing

@testable import Halo

/// The continuous day strip (add-calendar-views D27): synthetic scroll events through `scrollWheel(with:)`, and the
/// gesture rules on samples with exact timestamps.
@Suite @MainActor struct DayStripScrollTests {
    private static let width: CGFloat = 100

    private func strip(reduceMotion: Bool = false, unit: DayStripSnap.Unit = .init(columns: 1, phase: 0))
        -> DayStripScrollView
    {
        let view = DayStripScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        view.configuration = DayStripScrollView.Configuration(
            columnWidth: Self.width, unit: unit, maxColumns: DayStripSnap.maxDays, periodColumns: 7,
            reduceMotion: reduceMotion)
        view.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 1200))
        return view
    }

    /// A scroll event as a trackpad (precise, phased) or a notched wheel sends it.
    private func event(
        dx: Double = 0, dy: Double = 0, phase: Int64 = 0, momentum: Int64 = 0, precise: Bool = true,
        shift: Bool = false
    ) throws -> NSEvent {
        let cg = try #require(
            CGEvent(
                scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2,
                wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        if precise {
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        if shift { cg.flags = .maskShift }
        return try #require(NSEvent(cgEvent: cg))
    }

    // CGScrollPhase and CGMomentumScrollPhase values.
    private let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4
    private let momentumBegin: Int64 = 1, momentumContinue: Int64 = 2, momentumEnd: Int64 = 3

    @Test func aHorizontalGestureFollowsTheFingerAndSettlesOnTheSnapTarget() throws {
        let view = strip()
        var moving: [Bool] = []
        view.onMoving = { moving.append($0) }
        view.scrollWheel(with: try event(dx: -10, phase: began))
        view.scrollWheel(with: try event(dx: -30, phase: changed))
        view.scrollWheel(with: try event(dx: -25, phase: changed))
        // The strip follows the finger: a swipe to the left moves to later days.
        #expect(view.offset == 65)
        #expect(moving == [true])
        view.scrollWheel(with: try event(phase: ended))
        let expected = DayStripSnap.target(
            origin: 0, offset: 65, velocity: view.releaseVelocity, columnWidth: Self.width,
            unit: .init(columns: 1, phase: 0),
            maxColumns: DayStripSnap.maxDays, reduceMotion: false)
        #expect(view.settleTarget == expected)
        // The system's momentum for that gesture is ignored.
        view.scrollWheel(with: try event(dx: -40, momentum: momentumBegin))
        view.scrollWheel(with: try event(dx: -40, momentum: momentumContinue))
        #expect(view.offset == 65)
        view.finishSpring()
        #expect(view.offset == expected)
        #expect(view.offset.truncatingRemainder(dividingBy: Self.width) == 0)
        #expect(view.settleTarget == nil)
        #expect(moving == [true, false])
        view.scrollWheel(with: try event(momentum: momentumEnd))
    }

    @Test func aMostlyVerticalGestureNeverMovesDays() throws {
        let view = strip()
        view.scrollWheel(with: try event(dx: -2, dy: -20, phase: began))
        view.scrollWheel(with: try event(dx: -30, dy: -5, phase: changed))
        view.scrollWheel(with: try event(dx: -30, dy: -1, phase: changed))
        view.scrollWheel(with: try event(phase: ended))
        view.scrollWheel(with: try event(dx: -40, dy: -10, momentum: momentumBegin))
        #expect(view.offset == 0)
        #expect(view.settleTarget == nil)
        #expect(!view.isMoving)
    }

    @Test func threeNotchesMoveThreeDays() throws {
        let view = strip()
        for _ in 0..<3 { view.scrollWheel(with: try event(dy: -1, precise: false, shift: true)) }
        #expect(view.settleTarget == 3 * Self.width)
        view.finishSpring()
        #expect(view.offset == 3 * Self.width)
        // A horizontal wheel moves the same way, one day per notch.
        view.scrollWheel(with: try event(dx: 1, precise: false))
        view.finishSpring()
        #expect(view.offset == 2 * Self.width)
        // A plain notched wheel scrolls the hours only.
        view.scrollWheel(with: try event(dy: -1, precise: false))
        #expect(view.offset == 2 * Self.width)
        #expect(view.settleTarget == nil)
    }

    @Test func shiftScrollMovesDays() throws {
        let view = strip()
        view.scrollWheel(with: try event(dy: -40, phase: began, shift: true))
        view.scrollWheel(with: try event(dy: -40, phase: changed, shift: true))
        #expect(view.offset == 80)
        view.scrollWheel(with: try event(phase: ended, shift: true))
        view.finishSpring()
        #expect(view.offset.truncatingRemainder(dividingBy: Self.width) == 0)
        #expect(view.offset > 0)
    }

    @Test func reduceMotionLeavesColumnsStillAndFadesOnce() throws {
        let view = strip(reduceMotion: true)
        var fades = 0
        view.onFade = { fades += 1 }
        view.scrollWheel(with: try event(dx: -10, phase: began))
        view.scrollWheel(with: try event(dx: -20, phase: changed))
        #expect(view.offset == 0)
        view.scrollWheel(with: try event(phase: ended))
        // At least one unit in the gesture's direction, at once, with one fade.
        #expect(view.offset == Self.width)
        #expect(fades == 1)
        #expect(view.fadeCount == 1)
        #expect(view.settleTarget == nil)
        view.move(byColumns: -1)
        #expect(view.offset == 0)
        #expect(fades == 2)
    }

    @Test func accessibilityScrollMovesOnePeriod() throws {
        let view = strip()
        let next = try #require(view.accessibilityCustomActions()?.first { $0.name == "Next Period" })
        #expect(next.handler?() == true)
        #expect(view.settleTarget == 7 * Self.width)
        view.finishSpring()
        #expect(view.offset == 7 * Self.width)
        view.accessibilityScroll(towardLaterDays: false)
        view.finishSpring()
        #expect(view.offset == 0)
    }

    @Test func swipeByWeekSnapsToTheWeek() throws {
        // A week unit starting at column 2 (the first weekday two columns into the strip).
        let view = strip(unit: .init(columns: 7, phase: 2))
        view.jump(to: 2 * Self.width)
        // Past half a week: the strip settles on the next week, never on a day inside it.
        view.scrollWheel(with: try event(dx: -200, phase: began))
        view.scrollWheel(with: try event(dx: -200, phase: changed))
        view.scrollWheel(with: try event(phase: ended))
        view.finishSpring()
        #expect(view.offset == 9 * Self.width)
    }

    // MARK: Gesture rules on exact samples

    @Test func aFlickCarriesSeveralDaysAndNeverPastThePrefetch() {
        var gesture = DayStripGesture()
        _ = gesture.handle(DayStripScrollSample(dx: -40, dy: 0, phase: .began, time: 0))
        var output = DayStripGesture.Output.none
        for step in 1...4 {
            output = gesture.handle(DayStripScrollSample(dx: -60, dy: 0, phase: .changed, time: Double(step) * 0.01))
        }
        #expect(output == .move(60))
        guard
            case .release(let velocity) = gesture.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended, time: 0.045))
        else {
            Issue.record("no release")
            return
        }
        #expect(velocity == 6000)
        let target = DayStripSnap.target(
            origin: 0, offset: 280, velocity: velocity, columnWidth: Self.width, unit: .init(columns: 1, phase: 0),
            maxColumns: DayStripSnap.maxDays, reduceMotion: false)
        #expect(target / Self.width > 3)
        #expect(target / Self.width <= CGFloat(DayStripSnap.maxDays))
        // The momentum that follows is ignored until it ends.
        #expect(gesture.handle(DayStripScrollSample(dx: -50, dy: 0, momentumPhase: .began, time: 0.05)) == .none)
        #expect(gesture.handle(DayStripScrollSample(dx: 0, dy: 0, momentumPhase: .ended, time: 0.5)) == .none)
        #expect(gesture.axis == .undecided)
    }

    @Test func theSpringNeverOvershoots() {
        // A fast finger toward a near target: the spring arrives without passing it.
        let spring = DayStripSpring(from: 250, velocity: 9000, to: 300, at: 0)
        var time = 0.0
        while time < 0.4 {
            #expect(spring.value(at: time) <= 300.0001)
            time += 1.0 / 120
        }
        #expect(spring.isSettled(at: 0.35))
    }
}
