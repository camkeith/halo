import CoreGraphics
import Foundation

/// Hover / peek / open decisions for the notch (design.md 9.2). Pure; clock injected.
public struct HoverGate: Sendable {
    public enum Phase: Sendable, Equatable {
        case rest
        case peek
        case open
    }

    public struct Sample: Sendable, Equatable {
        public var time: TimeInterval
        public var location: CGPoint
        public var insideSensor: Bool
        public var insideKeepZone: Bool
        public var pressedButtons: Int
        public var menuOpen: Bool
        /// Distance below the menu bar strip (positive = below). Used by the menu guard.
        public var yBelowNotch: CGFloat

        public init(
            time: TimeInterval, location: CGPoint, insideSensor: Bool, insideKeepZone: Bool,
            pressedButtons: Int = 0, menuOpen: Bool = false, yBelowNotch: CGFloat = 0
        ) {
            self.time = time
            self.location = location
            self.insideSensor = insideSensor
            self.insideKeepZone = insideKeepZone
            self.pressedButtons = pressedButtons
            self.menuOpen = menuOpen
            self.yBelowNotch = yBelowNotch
        }
    }

    public var phase: Phase
    public var clickOnly: Bool
    public var cooldownUntil: TimeInterval
    public var menuGuardActive: Bool

    private var enterTime: TimeInterval?
    private var peekTime: TimeInterval?
    private var leftKeepAt: TimeInterval?
    private var topEdgeOutsideCount: Int
    private var recentMoves: [(t: TimeInterval, p: CGPoint)]
    private var restSlowSince: TimeInterval?

    public init(clickOnly: Bool = false) {
        phase = .rest
        self.clickOnly = clickOnly
        cooldownUntil = 0
        menuGuardActive = false
        enterTime = nil
        peekTime = nil
        leftKeepAt = nil
        topEdgeOutsideCount = 0
        recentMoves = []
        restSlowSince = nil
    }

    public mutating func setClickOnly(_ value: Bool) {
        clickOnly = value
    }

    /// Feeds one pointer sample. Returns the phase after applying gates.
    @discardableResult
    public mutating func handle(_ sample: Sample) -> Phase {
        recentMoves.append((sample.time, sample.location))
        recentMoves.removeAll { sample.time - $0.t > 0.050 }
        if recentMoves.count > 16 {
            recentMoves.removeFirst(recentMoves.count - 16)
        }

        let buttonDown = sample.pressedButtons != 0
        let menuHeld = menuGuardActive && sample.yBelowNotch < HaloTokens.Island.gateMenuGuardDropPts
        if sample.menuOpen || menuHeld {
            if sample.menuOpen { menuGuardActive = true }
        }
        if menuGuardActive && sample.yBelowNotch >= HaloTokens.Island.gateMenuGuardDropPts {
            menuGuardActive = false
        }

        switch phase {
        case .rest:
            if !sample.insideSensor {
                enterTime = nil
                return phase
            }
            if enterTime == nil { enterTime = sample.time }
            guard let entered = enterTime else { return phase }
            let dwell = sample.time - entered
            if buttonDown || menuGuardActive { return phase }
            if isSweep(at: sample.time) { return phase }
            let slow = speedEMA() < HaloTokens.Island.gatePeekSpeedEmaPts
            let peekByDwell =
                dwell * 1000 >= HaloTokens.Island.gatePeekDwellMs && slow
            let peekByPresence = dwell * 1000 >= HaloTokens.Island.gatePeekContinuousMs
            if peekByDwell || peekByPresence {
                phase = .peek
                peekTime = sample.time
            }
        case .peek:
            if !sample.insideKeepZone {
                if leftKeepAt == nil { leftKeepAt = sample.time }
                if let left = leftKeepAt,
                    sample.time - left >= HaloTokens.Island.peekExitGraceMs / 1000
                {
                    close(at: sample.time, cooldown: false)
                }
            } else {
                leftKeepAt = nil
            }
            if buttonDown { break }
            if menuGuardActive { break }
            if sample.time < cooldownUntil { break }
            // Click open is handled via `click(at:)`.
            if !clickOnly {
                if let entered = enterTime,
                    sample.insideSensor || sample.insideKeepZone,
                    sample.time - entered >= HaloTokens.Island.gateOpenDwellMs / 1000
                {
                    phase = .open
                    break
                }
                if let peeked = peekTime,
                    sample.time - peeked >= HaloTokens.Island.gateOpenRestAfterPeekMs / 1000
                {
                    let speed = instantaneousSpeed()
                    if speed < HaloTokens.Island.gateOpenRestSpeedPts {
                        if restSlowSince == nil { restSlowSince = sample.time }
                        if let slow = restSlowSince,
                            sample.time - slow >= HaloTokens.Island.gateOpenRestMs / 1000
                        {
                            phase = .open
                        }
                    } else {
                        restSlowSince = nil
                    }
                }
            }
        case .open:
            if sample.insideKeepZone {
                leftKeepAt = nil
                topEdgeOutsideCount = 0
            } else {
                if isTopEdgeRetained(sample) {
                    topEdgeOutsideCount = 0
                    break
                }
                if leftKeepAt == nil { leftKeepAt = sample.time }
                // Top-edge poll path increments outside count separately via `pollTopEdge`.
                if let left = leftKeepAt,
                    sample.time - left >= HaloTokens.Island.openExitGraceMs / 1000
                {
                    close(at: sample.time, cooldown: true)
                }
            }
        }
        return phase
    }

    /// The next time a sample at the same place could change the phase, or nil when none can. Gates are judged
    /// only when a sample arrives, so the host samples again at this time: a pointer that comes to rest still peeks,
    /// opens after its dwell, or closes after it left (design.md 9.2).
    public func nextDeadline(after now: TimeInterval) -> TimeInterval? {
        var candidates: [TimeInterval] = []
        switch phase {
        case .rest:
            if let enterTime {
                candidates.append(enterTime + HaloTokens.Island.gatePeekDwellMs / 1000)
                candidates.append(enterTime + HaloTokens.Island.gatePeekContinuousMs / 1000)
            }
        case .peek:
            if let leftKeepAt { candidates.append(leftKeepAt + HaloTokens.Island.peekExitGraceMs / 1000) }
            if !clickOnly {
                if let enterTime { candidates.append(enterTime + HaloTokens.Island.gateOpenDwellMs / 1000) }
                if let peekTime { candidates.append(peekTime + HaloTokens.Island.gateOpenRestAfterPeekMs / 1000) }
                if let restSlowSince { candidates.append(restSlowSince + HaloTokens.Island.gateOpenRestMs / 1000) }
                candidates.append(cooldownUntil)
            }
        case .open:
            if let leftKeepAt { candidates.append(leftKeepAt + HaloTokens.Island.openExitGraceMs / 1000) }
        }
        return candidates.filter { $0 > now }.min()
    }

    /// Click in the sensor / wings: open from rest/peek, or toggle closed when open.
    public mutating func click(at time: TimeInterval) {
        switch phase {
        case .rest, .peek:
            phase = .open
            peekTime = peekTime ?? time
            leftKeepAt = nil
        case .open:
            close(at: time, cooldown: true)
        }
    }

    /// Top-edge retention poll (80 ms). Close only after two consecutive outside samples.
    public mutating func pollTopEdge(outside: Bool, at time: TimeInterval) {
        guard phase == .open else { return }
        if outside {
            topEdgeOutsideCount += 1
            if topEdgeOutsideCount >= 2 {
                close(at: time, cooldown: true)
            }
        } else {
            topEdgeOutsideCount = 0
        }
    }

    private mutating func close(at time: TimeInterval, cooldown: Bool) {
        phase = .rest
        enterTime = nil
        peekTime = nil
        leftKeepAt = nil
        restSlowSince = nil
        topEdgeOutsideCount = 0
        if cooldown {
            cooldownUntil = time + HaloTokens.Island.cooldownMs / 1000
        }
    }

    private func isSweep(at time: TimeInterval) -> Bool {
        let window = recentMoves.filter { time - $0.t <= HaloTokens.Island.gateSweepWindowMs / 1000 }
        guard window.count >= 2 else { return false }
        let first = window.first!
        let last = window.last!
        let dt = last.t - first.t
        guard dt > 1e-4 else { return false }
        let dx = last.p.x - first.p.x
        let dy = last.p.y - first.p.y
        let speed = hypot(dx, dy) / dt
        let vx = abs(dx / dt)
        let vy = abs(dy / dt)
        return vx > HaloTokens.Island.gateSweepVxOverVy * vy
            && speed > HaloTokens.Island.gateSweepSpeedPts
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

    private func isTopEdgeRetained(_ sample: Sample) -> Bool {
        sample.location.y <= HaloTokens.Island.gateTopEdgeRetentionPts
    }
}
