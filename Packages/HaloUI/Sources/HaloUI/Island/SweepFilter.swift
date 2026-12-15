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

    public private(set) var moves: [Move] = []

    public init() {}

    /// Records one pointer move and drops the ones older than the sweep window.
    public mutating func record(_ point: CGPoint, at time: TimeInterval) {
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

    /// D10's test between the oldest and newest move of the window.
    public static func isSweep(from first: Move, to last: Move) -> Bool {
        let dt = last.time - first.time
        guard dt > 1e-4 else { return false }
        let dx = last.point.x - first.point.x
        let dy = last.point.y - first.point.y
        return abs(dx) > Island.gateSweepVxOverVy * abs(dy) && hypot(dx, dy) / dt > Island.gateSweepSpeedPts
    }
}
