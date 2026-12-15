import CoreGraphics
import Foundation

/// The sweep test of improve-notch-island D10, shared by `HoverGate` and the notch membrane (add-notch-membrane
/// M5): within the last 50 ms, |vx| > 2 |vy| and speed > 150 pt/s. A fast horizontal pass along the menu bar is not
/// a reach, so it neither arms the gate nor grows the swell. Pure; times are the caller's clock in seconds.
public struct SweepFilter: Sendable, Equatable {
    public struct Move: Sendable, Equatable {
        public var time: TimeInterval
        public var point: CGPoint

        public init(time: TimeInterval, point: CGPoint) {
            self.time = time
            self.point = point
        }
    }

    private typealias Island = HaloTokens.Island

    /// The most moves kept, as `HoverGate` keeps.
    public static let capacity = 16

    /// The shortest span of moves within the window that the sweep test may judge (add-notch-membrane M9).
    public static let judgeSpan: TimeInterval = 0.005

    /// The longest gap between two moves of one motion: two event intervals at 60 Hz, three at 120 Hz. A longer gap
    /// is a pause, and the move after it starts a new motion, so a pass that stops briefly is never judged across the
    /// stop (add-notch-membrane M9, review round 7 F2).
    public static let motionGap: TimeInterval = 0.025

    public private(set) var moves: [Move] = []

    public init() {}

    /// Records one pointer move and drops the ones older than the sweep window, or every earlier one when the move
    /// comes after a pause longer than `motionGap`.
    public mutating func record(_ point: CGPoint, at time: TimeInterval) {
        if let last = moves.last, time - last.time > Self.motionGap { moves.removeAll() }
        moves.append(Move(time: time, point: point))
        prune(at: time)
    }

    public mutating func prune(at time: TimeInterval) {
        moves.removeAll { (time - $0.time) * 1000 > Island.gateSweepWindowMs }
        if moves.count > Self.capacity { moves.removeFirst(moves.count - Self.capacity) }
    }

    public mutating func reset() { moves = [] }

    /// True while the moves recorded within the window are a sweep.
    public var isSweep: Bool {
        guard let first = moves.first, let last = moves.last, moves.count >= 2 else { return false }
        return Self.isSweep(from: first, to: last)
    }

    /// True once the window holds the history the sweep test needs: at least two moves of the current motion spanning
    /// `judgeSpan`. The first move of a motion, at band entry or after a pause longer than `motionGap`, has no move of
    /// its own to be judged against, so `isSweep` is false for it whatever the motion is (add-notch-membrane M9,
    /// review round 6 F2, round 7 F2).
    public var judgeable: Bool {
        guard let first = moves.first, let last = moves.last, moves.count >= 2 else { return false }
        return last.time - first.time >= Self.judgeSpan
    }

    /// D10's test between the oldest and newest move of the window.
    public static func isSweep(from first: Move, to last: Move) -> Bool {
        let dt = last.time - first.time
        guard dt > 1e-4 else { return false }
        let dx = last.point.x - first.point.x
        let dy = last.point.y - first.point.y
        return abs(dx) > Island.gateSweepVxOverVy * abs(dy) && hypot(dx, dy) / dt > Island.gateSweepSpeedPts
    }
}
