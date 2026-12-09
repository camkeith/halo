import CoreGraphics
import Foundation

/// Hover intent for the notch (improve-notch-island D10, report 17 §3.5). Pure; the clock is injected.
///
/// The renderer feeds it pointer-motion events (`pointerMoved`), timer ticks while the pointer may be still
/// (`tick`), clicks, the shortcut and Esc, and every shape or state change the gate did not make
/// (`shapeChanged`). Aware, the dwell and the rest commit are armed only by a motion event in a target that
/// arrives after the latest change the pointer did not cause, so a parked pointer never opens anything.
public struct HoverGate: Sendable {
    public enum Phase: Sendable, Equatable {
        case rest
        /// The lean on a deliberate reach; over compact wings, the compact hover acknowledgement.
        case aware
        /// The dial (over a compact notice, the notice's expanded form; the renderer chooses).
        case open
        /// The hub. Only `recentClicked` reaches it; hover never does.
        case hub
    }

    /// Where a pointer event landed, computed by the caller from the current shape.
    public enum Region: Sendable, Equatable {
        /// The sensor, the housing or a Halo target (the free part of a wing, the shape of an open view).
        case target
        /// A covered band: drawn over another app's menu bar item and click-through, so never a target.
        case coveredBand
        /// Inside the keep zone (the shape's bounds plus 10 pt) but not a target.
        case keepZone
        case outside
    }

    /// What shows at the notch that the gate did not open.
    public enum Content: Sendable, Equatable {
        case none
        /// Compact capture wings or an unresolved notice preview at Aware; only a dwell or click opens.
        case compact
        /// An already-visible compact notice acknowledges fresh entry immediately.
        case compactNotice
        /// A notice that unfolded on its own (P0, P1): hover pauses its countdown but opens nothing over it.
        case expandedNotice
    }

    public struct Sample: Sendable, Equatable {
        public var time: TimeInterval
        /// Points from the screen's top-left; y grows downwards.
        public var location: CGPoint
        public var region: Region
        public var pressedButtons: Int
        /// A level-101 pop-up menu is on screen.
        public var menuOpen: Bool
        /// Points below the menu guard's line (H); positive is below.
        public var yBelowNotch: CGFloat

        public init(
            time: TimeInterval, location: CGPoint, region: Region, pressedButtons: Int = 0,
            menuOpen: Bool = false, yBelowNotch: CGFloat = 0
        ) {
            self.time = time
            self.location = location
            self.region = region
            self.pressedButtons = pressedButtons
            self.menuOpen = menuOpen
            self.yBelowNotch = yBelowNotch
        }
    }

    private typealias Island = HaloTokens.Island

    public private(set) var phase: Phase
    /// The dial or hub was opened by the shortcut; pointer exit does not close it.
    public private(set) var pinned: Bool
    /// Open on click only: full screen, full-screen state unknown, an auto-hiding menu bar, or "Open the
    /// notch: On click" (`IslandFullScreen.clickOnly`). Aware still shows.
    public private(set) var clickOnly: Bool
    public private(set) var content: Content
    public private(set) var cooldownUntil: TimeInterval
    public private(set) var menuGuardActive: Bool

    /// The motion event that armed the gate; nil while disarmed.
    private var armedAt: TimeInterval?
    private var awareAt: TimeInterval?
    private var leftKeepAt: TimeInterval?
    private var restSlowSince: TimeInterval?
    private var topEdgeOutsideCount: Int
    private var lastTopEdgeSample: TimeInterval?
    private var recentMoves: [(t: TimeInterval, p: CGPoint)]
    private var lastLocation: CGPoint
    private var buttonDown: Bool

    public init(clickOnly: Bool = false) {
        phase = .rest
        pinned = false
        self.clickOnly = clickOnly
        content = .none
        cooldownUntil = 0
        menuGuardActive = false
        armedAt = nil
        awareAt = nil
        leftKeepAt = nil
        restSlowSince = nil
        topEdgeOutsideCount = 0
        recentMoves = []
        lastLocation = .zero
        buttonDown = false
    }

    public mutating func setClickOnly(_ value: Bool) {
        clickOnly = value
    }

    /// True while a fresh pointer motion has armed Aware, the dwell and the rest commit.
    public var armed: Bool { armedAt != nil }

    /// The compact hover acknowledgement: Aware over compact capture or notice wings (D10).
    public var acknowledging: Bool { phase == .aware && (content == .compact || content == .compactNotice) }

    /// A notice's countdown pauses while an armed pointer is over the notch; a parked one does not pause it.
    public var pausesNoticeCountdown: Bool { armedAt != nil }

    /// The next timed decision, if any. A settled dial or hub relies on motion and clicks, not polling.
    public func nextDeadline(at time: TimeInterval) -> TimeInterval? {
        let motionExpires = (recentMoves.last?.t ?? time) + Island.gateSweepWindowMs / 1000 + 0.001
        switch phase {
        case .rest:
            guard let armedAt, content != .expandedNotice, !blocked else { return nil }
            let earliest = armedAt + Island.gatePeekDwellMs / 1000
            let continuous = armedAt + Island.gatePeekContinuousMs / 1000
            if isSweep(at: time) { return max(earliest, motionExpires) }
            if speedEMA() >= Island.gatePeekSpeedEmaPts { return min(continuous, max(earliest, motionExpires)) }
            return earliest
        case .aware:
            if let leftKeepAt { return leftKeepAt + Island.peekExitGraceMs / 1000 }
            guard !clickOnly, !blocked, let armedAt else { return nil }
            let dwell = max(cooldownUntil, armedAt + Island.gateOpenDwellMs / 1000)
            guard content == .none, let awareAt else { return dwell }
            guard let restSlowSince else { return min(dwell, motionExpires) }
            let rest = max(
                awareAt + Island.gateOpenRestAfterPeekMs / 1000, restSlowSince + Island.gateOpenRestMs / 1000)
            return min(dwell, max(cooldownUntil, rest))
        case .open, .hub:
            guard !pinned, !buttonDown, let leftKeepAt else { return nil }
            if lastLocation.y <= Island.gateTopEdgeRetentionPts {
                return (lastTopEdgeSample ?? leftKeepAt) + Island.gateTopEdgePollMs / 1000
            }
            return leftKeepAt + Island.openExitGraceMs / 1000
        }
    }

    /// A notice's countdown resumes with at least 1 s left after the pointer leaves (report 17 §3.5).
    public static func resumedNoticeRemaining(_ remaining: TimeInterval) -> TimeInterval { max(remaining, 1) }

    // MARK: - Inputs

    /// A fresh menu observation, which may arrive without pointer motion. Only motion can arm a reveal.
    public mutating func updateMenuGuard(
        menuOpen: Bool, yBelowNotch: CGFloat, sensorEntry: Bool = false, at time: TimeInterval
    ) {
        if menuOpen {
            menuGuardActive = true
            dismiss(at: time)
        } else if sensorEntry || yBelowNotch >= Island.gateMenuGuardDropPts {
            menuGuardActive = false
        }
    }

    /// One pointer-motion event. Returns the phase after it.
    @discardableResult
    public mutating func pointerMoved(_ sample: Sample) -> Phase {
        updateMenuGuard(menuOpen: sample.menuOpen, yBelowNotch: sample.yBelowNotch, at: sample.time)
        guard !menuGuardActive else { return phase }
        recentMoves.append((sample.time, sample.location))
        pruneMoves(at: sample.time)
        lastLocation = sample.location
        buttonDown = sample.pressedButtons != 0

        if sample.location.y > Island.gateTopEdgeRetentionPts || buttonDown {
            topEdgeOutsideCount = 0
            lastTopEdgeSample = nil
        }

        // The keep zone protects expanded controls, not a compact notice's hover affordance.
        if sample.region == .target || (sample.region == .keepZone && content != .compactNotice) {
            leftKeepAt = nil
            topEdgeOutsideCount = 0
            lastTopEdgeSample = nil
            if sample.region == .target, armedAt == nil { armedAt = sample.time }
        } else {
            armedAt = nil
            restSlowSince = nil
            if leftKeepAt == nil { leftKeepAt = sample.time }
        }
        // A pass along the menu bar is not a reach; the reach starts where it stops.
        if phase == .rest, armedAt != nil, isSweep(at: sample.time) { armedAt = sample.time }
        return evaluate(at: sample.time)
    }

    /// A timer tick with no pointer event (the renderer schedules one only while the pointer is over the
    /// notch or an exit grace runs). Returns the phase after it.
    @discardableResult
    public mutating func tick(at time: TimeInterval) -> Phase {
        pruneMoves(at: time)
        return evaluate(at: time)
    }

    /// A shape or state change the gate did not make: capture wings appearing, Ready landing, a notice
    /// arriving or timing out. One the pointer did not cause disarms the gate, and Aware gives way.
    public mutating func shapeChanged(to content: Content, byPointer: Bool, at time: TimeInterval) {
        self.content = content
        guard !byPointer else { return }
        armedAt = nil
        restSlowSince = nil
        if phase == .aware {
            phase = .rest
            awareAt = nil
        }
    }

    /// A click on the housing, the wings or a covered band: opens from rest or Aware (also during the
    /// cooldown), and closes an open dial or hub.
    public mutating func click(at time: TimeInterval) {
        switch phase {
        case .rest, .aware: open(pinned: false)
        case .open, .hub: close(at: time, byPointer: true)
        }
    }

    /// "Show Halo Controls": opens the dial pinned.
    public mutating func openPinned(at time: TimeInterval) {
        open(pinned: true)
    }

    /// A close the pointer did not cause (Esc, the shortcut, the hotkey): no cooldown, and the gate stays
    /// disarmed until the pointer moves again.
    public mutating func dismiss(at time: TimeInterval) {
        close(at: time, byPointer: false)
    }

    /// A click on Recent (or the shortcut while pinned): dial to hub and back. The hub never opens on hover.
    public mutating func recentClicked(at time: TimeInterval) {
        switch phase {
        case .open: phase = .hub
        case .hub: phase = .open
        case .rest, .aware: break
        }
    }

    /// Top-edge retention poll (80 ms): an unpinned view closes only after two consecutive outside samples.
    public mutating func pollTopEdge(outside: Bool, at time: TimeInterval) {
        guard phase == .open || phase == .hub, !pinned, !buttonDown, let leftKeepAt,
            lastLocation.y <= Island.gateTopEdgeRetentionPts,
            time >= (lastTopEdgeSample ?? leftKeepAt) + Island.gateTopEdgePollMs / 1000
        else { return }
        if outside {
            lastTopEdgeSample = time
            topEdgeOutsideCount += 1
            if topEdgeOutsideCount >= 2 { close(at: time, byPointer: true) }
        } else {
            self.leftKeepAt = nil
            topEdgeOutsideCount = 0
            lastTopEdgeSample = nil
        }
    }

    // MARK: - Rules

    private mutating func evaluate(at time: TimeInterval) -> Phase {
        switch phase {
        case .rest:
            guard let armed = armedAt, content != .expandedNotice, !blocked, !isSweep(at: time) else { break }
            let presence = (time - armed) * 1000
            let slow = speedEMA() < Island.gatePeekSpeedEmaPts
            if content == .compactNotice || (presence >= Island.gatePeekDwellMs && slow)
                || presence >= Island.gatePeekContinuousMs
            {
                phase = .aware
                awareAt = time
                trackRest(at: time)
                evaluateOpen(at: time)
            }
        case .aware:
            if let left = leftKeepAt {
                if (time - left) * 1000 >= Island.peekExitGraceMs { close(at: time, byPointer: true) }
                break
            }
            trackRest(at: time)
            evaluateOpen(at: time)
        case .open, .hub:
            // Never close while a button is pressed; the top edge holds a pointer (two polls close it).
            guard !pinned, !buttonDown, lastLocation.y > Island.gateTopEdgeRetentionPts else { break }
            if let left = leftKeepAt, (time - left) * 1000 >= Island.openExitGraceMs {
                close(at: time, byPointer: true)
            }
        }
        return phase
    }

    /// The dial opens on an armed 300 ms dwell, or (not over compact wings) on a rest commit: under 30 pt/s
    /// for 100 ms, at least 80 ms after Aware. Never in click-only mode, during the cooldown or the menu
    /// guard, or with a button down.
    private mutating func evaluateOpen(at time: TimeInterval) {
        guard !clickOnly, !blocked, time >= cooldownUntil, let armed = armedAt else { return }
        if (time - armed) * 1000 >= Island.gateOpenDwellMs {
            open(pinned: false)
            return
        }
        guard content == .none, let aware = awareAt, let slow = restSlowSince else { return }
        if (time - aware) * 1000 >= Island.gateOpenRestAfterPeekMs, (time - slow) * 1000 >= Island.gateOpenRestMs {
            open(pinned: false)
        }
    }

    private mutating func trackRest(at time: TimeInterval) {
        if instantaneousSpeed() < Island.gateOpenRestSpeedPts {
            if restSlowSince == nil { restSlowSince = time }
        } else {
            restSlowSince = nil
        }
    }

    private var blocked: Bool { buttonDown || menuGuardActive }

    private mutating func open(pinned: Bool) {
        phase = .open
        self.pinned = pinned
        leftKeepAt = nil
        topEdgeOutsideCount = 0
        lastTopEdgeSample = nil
    }

    /// Closes to rest. A pointer-driven close of the dial or hub starts the 400 ms hover cooldown; every
    /// close disarms, so only a fresh motion event re-arms.
    private mutating func close(at time: TimeInterval, byPointer: Bool) {
        if byPointer, phase == .open || phase == .hub { cooldownUntil = time + Island.cooldownMs / 1000 }
        phase = .rest
        pinned = false
        armedAt = nil
        awareAt = nil
        leftKeepAt = nil
        restSlowSince = nil
        topEdgeOutsideCount = 0
        lastTopEdgeSample = nil
    }

    private mutating func pruneMoves(at time: TimeInterval) {
        recentMoves.removeAll { (time - $0.t) * 1000 > Island.gateSweepWindowMs }
        if recentMoves.count > 16 { recentMoves.removeFirst(recentMoves.count - 16) }
    }

    /// Within 50 ms, |vx| > 2|vy| and speed > 150 pt/s.
    private func isSweep(at time: TimeInterval) -> Bool {
        guard recentMoves.count >= 2, let first = recentMoves.first, let last = recentMoves.last else {
            return false
        }
        let dt = last.t - first.t
        guard dt > 1e-4 else { return false }
        let dx = last.p.x - first.p.x
        let dy = last.p.y - first.p.y
        return abs(dx) > Island.gateSweepVxOverVy * abs(dy) && hypot(dx, dy) / dt > Island.gateSweepSpeedPts
    }

    private func speedEMA() -> CGFloat {
        let last = Array(recentMoves.suffix(3))
        guard last.count >= 2 else { return 0 }
        var sum: CGFloat = 0
        var n = 0
        for i in 1..<last.count {
            let dt = last[i].t - last[i - 1].t
            guard dt > 1e-4 else { continue }
            sum += CGFloat(hypot(last[i].p.x - last[i - 1].p.x, last[i].p.y - last[i - 1].p.y) / dt)
            n += 1
        }
        return n == 0 ? 0 : sum / CGFloat(n)
    }

    private func instantaneousSpeed() -> CGFloat {
        guard recentMoves.count >= 2 else { return 0 }
        let a = recentMoves[recentMoves.count - 2]
        let b = recentMoves[recentMoves.count - 1]
        let dt = b.t - a.t
        guard dt > 1e-4 else { return 0 }
        return CGFloat(hypot(b.p.x - a.p.x, b.p.y - a.p.y) / dt)
    }
}
