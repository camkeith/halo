import AppKit
import HaloCore
import HaloUI
import QuartzCore

/// One scroll-wheel event as the strip reads it: the deltas in points (natural direction, as `NSEvent` reports
/// them), the phases, whether the device reports precise phased deltas (a trackpad), Shift, and the event's time.
nonisolated struct DayStripScrollSample: Equatable, Sendable {
    var dx: CGFloat
    var dy: CGFloat
    var phase: NSEvent.Phase = []
    var momentumPhase: NSEvent.Phase = []
    var precise = true
    var shift = false
    var time: TimeInterval = 0
}

/// The strip's gesture rules (add-calendar-views D27), apart from AppKit so they are tested directly. The axis is
/// fixed for a gesture by its first movement (Shift makes it horizontal); a horizontal gesture follows the finger
/// and, when the fingers lift, reports its velocity so the strip can snap; the system's momentum after a
/// horizontal gesture is ignored. A notched wheel (no precise deltas) moves one unit per notch, horizontally with
/// Shift or a horizontal wheel. Everything vertical goes to the scroll view, which scrolls the hours.
nonisolated struct DayStripGesture: Sendable {
    enum Axis: Sendable, Equatable { case undecided, horizontal, vertical }

    enum Output: Sendable, Equatable {
        /// The hours scroll; the event goes to `NSScrollView`.
        case vertical
        /// The strip moves by this many points (positive is later days).
        case move(CGFloat)
        /// The fingers lifted: snap, starting at this velocity in points per second.
        case release(velocity: CGFloat)
        /// One wheel notch: one unit later (+1) or earlier (-1).
        case notch(Int)
        /// Nothing to do (momentum after a horizontal gesture, an event with no movement).
        case none
    }

    /// The window the release velocity is measured over.
    static let velocityWindow: TimeInterval = 0.1

    private(set) var axis = Axis.undecided
    private var samples: [(time: TimeInterval, delta: CGFloat)] = []

    mutating func handle(_ sample: DayStripScrollSample) -> Output {
        if !sample.precise && sample.phase.isEmpty && sample.momentumPhase.isEmpty {
            let horizontal = sample.dx != 0 ? sample.dx : sample.shift ? sample.dy : 0
            guard horizontal != 0 else { return .vertical }
            return .notch(horizontal > 0 ? -1 : 1)
        }
        if !sample.momentumPhase.isEmpty {
            let wasHorizontal = axis == .horizontal
            if sample.momentumPhase.contains(.ended) || sample.momentumPhase.contains(.cancelled) { axis = .undecided }
            return wasHorizontal ? .none : .vertical
        }
        if sample.phase.contains(.began) || sample.phase.contains(.mayBegin) {
            axis = .undecided
            samples = []
        }
        if axis == .undecided {
            if sample.shift && (sample.dx != 0 || sample.dy != 0) {
                axis = .horizontal
            } else if sample.dx != 0 || sample.dy != 0 {
                axis = abs(sample.dx) > abs(sample.dy) ? .horizontal : .vertical
            }
        }
        if sample.phase.contains(.ended) || sample.phase.contains(.cancelled) {
            guard axis == .horizontal else {
                axis = .undecided
                return .vertical
            }
            return .release(velocity: velocity(at: sample.time))
        }
        switch axis {
        case .undecided:
            return sample.phase.contains(.mayBegin) ? .vertical : .none
        case .vertical:
            return .vertical
        case .horizontal:
            let delta = -(sample.dx != 0 ? sample.dx : sample.shift ? sample.dy : 0)
            samples.append((sample.time, delta))
            return delta == 0 ? .none : .move(delta)
        }
    }

    /// Points per second over the last `velocityWindow`, from the first sample in it to the last.
    private func velocity(at time: TimeInterval) -> CGFloat {
        let recent = samples.filter { time - $0.time <= Self.velocityWindow }
        guard let first = recent.first, let last = recent.last, last.time > first.time else { return 0 }
        let distance = recent.dropFirst().reduce(0) { $0 + $1.delta }
        return distance / CGFloat(last.time - first.time)
    }
}

/// A critically damped spring from the finger's position and velocity to a snap target (D27): about 250 ms, and
/// never past the target, because the starting velocity toward the target is capped at `omega` times the distance.
nonisolated struct DayStripSpring: Sendable, Equatable {
    static let omega: CGFloat = 30

    let target: CGFloat
    let startTime: TimeInterval
    private let distance: CGFloat
    private let velocity: CGFloat

    init(from start: CGFloat, velocity: CGFloat, to target: CGFloat, at time: TimeInterval) {
        self.target = target
        startTime = time
        distance = start - target
        // Moving toward the target faster than omega * distance would overshoot; moving away is allowed.
        let towards = -distance
        if towards > 0 {
            self.velocity = min(velocity, Self.omega * towards)
        } else if towards < 0 {
            self.velocity = max(velocity, Self.omega * towards)
        } else {
            self.velocity = 0
        }
    }

    func value(at time: TimeInterval) -> CGFloat {
        let t = CGFloat(max(0, time - startTime))
        return target + (distance + (velocity + Self.omega * distance) * t) * exp(-Self.omega * t)
    }

    func isSettled(at time: TimeInterval) -> Bool {
        abs(value(at: time) - target) < 0.25 || time - startTime > 1
    }
}

/// The continuous day strip's scroll view (add-calendar-views D27): an `NSScrollView` that scrolls the hours
/// vertically as usual and moves the day columns horizontally itself. The horizontal offset is in points from
/// column 0 of the strip's `DayStripWindow`; the container positions the columns, the day header and the all-day
/// strip from it. A trackpad's horizontal gesture follows the finger, ignores the momentum that follows and settles
/// on the `DayStripSnap` target with `DayStripSpring`, driven by the view's display link; a notched wheel moves one
/// unit per notch; Reduce Motion keeps the columns still and fades once to the snapped day.
final class DayStripScrollView: NSScrollView {
    struct Configuration: Equatable {
        var columnWidth: CGFloat = 100
        /// The snap unit (a day, or a week with Swipe moves by Week).
        var unit = DayStripSnap.Unit(columns: 1, phase: 0)
        /// How far a flick may carry from where it started, in columns (the prefetched days).
        var maxColumns = DayStripSnap.maxDays
        /// The visible period in columns: what `accessibilityScroll` and Previous or Next Period move.
        var periodColumns = 7
        var reduceMotion = false
    }

    var configuration = Configuration()
    /// The strip's horizontal offset in points.
    private(set) var offset: CGFloat = 0
    /// Where the current gesture started.
    private(set) var gestureOrigin: CGFloat = 0
    /// The target of the settle in flight.
    private(set) var settleTarget: CGFloat?
    /// The velocity the last release measured, in points per second.
    private(set) var releaseVelocity: CGFloat = 0
    /// Reduce Motion fades run so far (tests count them).
    private(set) var fadeCount = 0
    /// True from the first horizontal movement until the strip settles.
    private(set) var isMoving = false
    private(set) var isUserMoving = false

    /// Where a complete viewport is loaded. Explicit date jumps are not limited to the cache.
    var loadedOffsets: (() -> ClosedRange<CGFloat>?)?

    /// The offset changed (every frame while moving).
    var onOffset: ((CGFloat) -> Void)?
    /// The strip started (true) or stopped (false) moving sideways: popovers close, hover pauses.
    var onMoving: ((Bool) -> Void)?
    /// A content fade under Reduce Motion: the container fades the columns once.
    var onFade: (() -> Void)?
    /// The width a scroll bar that is always shown takes beside the hours, at each layout: a mouse plugged in, or the
    /// Appearance setting, changes it while the grid is open.
    var onScrollBarWidth: ((CGFloat) -> Void)?
    /// The clock the spring runs on; tests step it by hand.
    var clock: () -> TimeInterval = { CACurrentMediaTime() }
    var openSelection: (() -> Bool)?
    /// The grid's Tab, arrow and Esc keys (D20).
    var gridKeys: CalendarGridKeyboard?
    var goToToday: (() -> Void)?
    /// D, W, M and Y (D20); true when handled.
    var viewKey: ((String, Bool) -> Bool)?
    /// A completed pinch step: positive zooms in (D4, U11).
    var zoom: ((Int) -> Void)?
    private var pinch = CalendarZoom.Pinch()

    private var gesture = DayStripGesture()
    private var spring: DayStripSpring?
    private var springBounds: ClosedRange<CGFloat>?
    private var link: CADisplayLink?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        usesPredominantAxisScrolling = true
        hasVerticalScroller = true
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        drawsBackground = false
        installAccessibilityActions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func tile() {
        super.tile()
        guard bounds.width > 0 else { return }
        // The hours follow the grid's width here: SwiftUI sizes them before it resizes this view, so after a zoom of
        // the window they kept the old width.
        if let documentView, documentView.frame.width != contentSize.width {
            documentView.setFrameSize(NSSize(width: contentSize.width, height: documentView.frame.height))
        }
        onScrollBarWidth?(bounds.width - contentSize.width)
    }

    // MARK: Input

    override var acceptsFirstResponder: Bool { openSelection != nil || super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool { openSelection != nil || super.becomeFirstResponder() }

    override func keyDown(with event: NSEvent) {
        if handleGridKey(event) { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if event.charactersIgnoringModifiers?.lowercased() == "t", let goToToday {
                goToToday()
                return
            }
            if event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76, openSelection?() == true {
                return
            }
            if let key = event.charactersIgnoringModifiers, viewKey?(key, false) == true { return }
        } else if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
            let key = event.charactersIgnoringModifiers, viewKey?(key, true) == true
        {
            return
        }
        super.keyDown(with: event)
    }

    private func handleGridKey(_ event: NSEvent) -> Bool {
        guard let gridKeys else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 48, modifiers.isSubset(of: [.control, .shift]) {
            let backward = modifiers.contains(.shift)
            // Control-Tab leaves the grid at once; Tab leaves it after its last stop.
            if modifiers.contains(.control) || !gridKeys.tab(backward: backward) {
                if backward { window?.selectPreviousKeyView(self) } else { window?.selectNextKeyView(self) }
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        if let direction = CalendarGridDirection(event) {
            gridKeys.arrow(direction)
            return true
        }
        return event.keyCode == 53 && gridKeys.escape()
    }

    override func magnify(with event: NSEvent) {
        guard let zoom else { return super.magnify(with: event) }
        let steps = pinch.add(event.magnification)
        if steps != 0 { zoom(steps) }
        if event.phase == .ended || event.phase == .cancelled { pinch.end() }
    }

    override func scrollWheel(with event: NSEvent) {
        let sample = DayStripScrollSample(
            dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, phase: event.phase,
            momentumPhase: event.momentumPhase, precise: event.hasPreciseScrollingDeltas,
            shift: event.modifierFlags.contains(.shift), time: event.timestamp)
        if handle(sample) == .vertical { super.scrollWheel(with: event) }
    }

    /// Applies one sample; returns what the gesture made of it (vertical events are the caller's to forward).
    @discardableResult func handle(_ sample: DayStripScrollSample) -> DayStripGesture.Output {
        let output = gesture.handle(sample)
        switch output {
        case .vertical, .none:
            break
        case .move(let delta):
            // A new gesture, or fingers landing on a settle in flight, takes the strip from where it is.
            if sample.phase.contains(.began) || !isMoving || spring != nil { beginMoving(userInput: true) }
            if configuration.reduceMotion {
                // The columns stay still; the target is computed from the distance the finger asked for.
                pendingReduceMotion += delta
            } else {
                setOffset(Self.clamp(offset + delta, to: loadedOffsets?()))
            }
        case .release(let velocity):
            releaseVelocity = velocity
            let current = configuration.reduceMotion ? gestureOrigin + pendingReduceMotion : offset
            let target = snapTarget(from: current, velocity: velocity)
            pendingReduceMotion = 0
            settle(to: target, velocity: velocity, loaded: loadedOffsets?())
        case .notch(let units):
            if !isUserMoving { beginMoving(userInput: true) }
            let base = settleTarget ?? snapped(offset)
            let target = base + CGFloat(units * configuration.unit.columns) * configuration.columnWidth
            settle(to: target, velocity: 0, loaded: loadedOffsets?())
        }
        return output
    }

    private var pendingReduceMotion: CGFloat = 0

    // MARK: Moves

    /// Moves the strip by whole columns, animated along it (Today, Command-Left and Right, Option-Command-Left and
    /// Right, VoiceOver). Reduce Motion fades instead.
    func move(byColumns columns: Int) {
        guard columns != 0 else { return }
        let base = settleTarget ?? snapped(offset)
        move(to: base + CGFloat(columns) * configuration.columnWidth)
    }

    /// An explicit destination replaces any user flick, independently of its snap unit and loaded-range clamp.
    func move(to target: CGFloat) {
        if !isMoving || isUserMoving { beginMoving(userInput: false) }
        settle(to: target, velocity: 0)
    }

    /// Puts the strip at `newOffset` at once, with no motion (a rebase, a jump beyond the prefetch, a layout change).
    func jump(to newOffset: CGFloat) {
        stopSpring()
        settleTarget = nil
        isUserMoving = false
        setOffset(newOffset)
        if isMoving {
            isMoving = false
            onMoving?(false)
        }
    }

    /// VoiceOver's page scroll left or right (macOS's AXScrollLeftByPage and AXScrollRightByPage actions): one
    /// period, so VoiceOver users never need the two-finger gesture (D23).
    @discardableResult func accessibilityScroll(towardLaterDays later: Bool) -> Bool {
        move(byColumns: (later ? 1 : -1) * configuration.periodColumns)
        return true
    }

    /// VoiceOver reaches the same moves as custom actions on the strip (macOS has no `accessibilityScroll(_:)`;
    /// that is UIKit's).
    func installAccessibilityActions() {
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Previous Period") { [weak self] in
                self?.accessibilityScroll(towardLaterDays: false) ?? false
            },
            NSAccessibilityCustomAction(name: "Next Period") { [weak self] in
                self?.accessibilityScroll(towardLaterDays: true) ?? false
            },
        ])
    }

    // MARK: Spring

    /// Steps the settle in flight to `time`; the display link calls it each frame, tests call it directly.
    func advanceSpring(to time: TimeInterval) {
        guard let spring else { return }
        let interval = HaloLog.signposter.beginInterval("calendarStrip", id: HaloLog.signposter.makeSignpostID())
        defer { HaloLog.signposter.endInterval("calendarStrip", interval) }
        if spring.isSettled(at: time) {
            setOffset(spring.target)
            finishSettle()
        } else {
            setOffset(Self.clamp(spring.value(at: time), to: springBounds))
        }
    }

    /// Runs the settle in flight to its end at once (tests, and a layout change mid-settle).
    func finishSpring() {
        guard let spring else { return }
        advanceSpring(to: spring.startTime + 2)
    }

    private func settle(to requested: CGFloat, velocity: CGFloat, loaded: ClosedRange<CGFloat>? = nil) {
        let target = snapWithinLoadedOffsets(requested, bounds: loaded)
        settleTarget = target
        if configuration.reduceMotion {
            stopSpring()
            setOffset(target)
            fadeCount += 1
            onFade?()
            finishSettle()
            return
        }
        springBounds = loaded
        spring = DayStripSpring(from: offset, velocity: velocity, to: target, at: clock())
        startLink()
    }

    private func finishSettle() {
        stopSpring()
        settleTarget = nil
        gestureOrigin = offset
        isUserMoving = false
        if isMoving {
            isMoving = false
            onMoving?(false)
        }
    }

    private func beginMoving(userInput: Bool) {
        stopSpring()
        settleTarget = nil
        gestureOrigin = offset
        pendingReduceMotion = 0
        isUserMoving = userInput
        guard !isMoving else { return }
        isMoving = true
        onMoving?(true)
    }

    private func stopSpring() {
        spring = nil
        springBounds = nil
        link?.invalidate()
        link = nil
    }

    private func startLink() {
        guard link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        advanceSpring(to: link.targetTimestamp)
    }

    // MARK: Geometry

    private func setOffset(_ newOffset: CGFloat) {
        guard newOffset != offset else { return }
        offset = newOffset
        onOffset?(newOffset)
    }

    private func snapped(_ value: CGFloat) -> CGFloat {
        let unit = CGFloat(configuration.unit.columns) * configuration.columnWidth
        let phase = CGFloat(configuration.unit.phase) * configuration.columnWidth
        return phase + ((value - phase) / unit).rounded() * unit
    }

    private static func clamp(_ offset: CGFloat, to bounds: ClosedRange<CGFloat>?) -> CGFloat {
        guard let bounds else { return offset }
        return min(bounds.upperBound, max(bounds.lowerBound, offset))
    }

    private func snapWithinLoadedOffsets(_ offset: CGFloat, bounds: ClosedRange<CGFloat>?) -> CGFloat {
        guard let bounds else { return offset }
        let width = configuration.columnWidth
        let unit = CGFloat(configuration.unit.columns)
        let phase = CGFloat(configuration.unit.phase)
        let first = (bounds.lowerBound / width).rounded()
        let last = (bounds.upperBound / width).rounded()
        let lower = (phase + ((first - phase) / unit).rounded(.up) * unit) * width
        let upper = (phase + ((last - phase) / unit).rounded(.down) * unit) * width
        return Self.clamp(offset, to: lower <= upper ? lower...upper : bounds)
    }

    private func snapTarget(from current: CGFloat, velocity: CGFloat) -> CGFloat {
        DayStripSnap.target(
            origin: gestureOrigin, offset: current, velocity: velocity, columnWidth: configuration.columnWidth,
            unit: configuration.unit, maxColumns: configuration.maxColumns,
            reduceMotion: configuration.reduceMotion)
    }
}
