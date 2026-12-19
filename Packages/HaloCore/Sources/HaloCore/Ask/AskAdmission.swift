import Foundation

/// How many Ask replies stream at once, and the queue behind them (add-ask D5, D7). The cap follows the hardware
/// tier; the rest wait in arrival order and start as running replies end.
public struct AskAdmission<ID: Hashable & Sendable>: Sendable {
    public static func cap(for tier: HardwareTier) -> Int {
        switch tier {
        case .essentials: 1
        case .gigabytes16: 2
        case .gigabytes24, .gigabytes32: 3
        case .gigabytes48: 4
        }
    }

    public let cap: Int
    /// In start order.
    public private(set) var running: [ID] = []
    /// In arrival order.
    public private(set) var queued: [ID] = []

    public init(cap: Int) {
        self.cap = max(1, cap)
    }

    public init(tier: HardwareTier) {
        self.init(cap: Self.cap(for: tier))
    }

    public mutating func enqueue(_ id: ID) {
        guard !running.contains(id), !queued.contains(id) else { return }
        queued.append(id)
    }

    /// Moves queued replies into the free places and returns the ones that start now.
    public mutating func start(while canStart: (ID, [ID]) -> Bool = { _, _ in true }) -> [ID] {
        var started: [ID] = []
        while running.count < cap, let next = queued.first, canStart(next, running) {
            queued.removeFirst()
            running.append(next)
            started.append(next)
        }
        return started
    }

    /// A running reply ended (done, stopped or failed).
    public mutating func finish(_ id: ID) {
        running.removeAll { $0 == id }
    }

    /// A queued reply was cancelled; a running one is finished.
    public mutating func cancel(_ id: ID) {
        queued.removeAll { $0 == id }
        running.removeAll { $0 == id }
    }

    /// 1 for the next to start; nil when not queued.
    public func position(of id: ID) -> Int? {
        queued.firstIndex(of: id).map { $0 + 1 }
    }

    /// The reply a queued one starts after, for "Waiting · starts after {title}": with running replies then the
    /// queue in one line, the item `cap` places ahead of it.
    public func startsAfter(of id: ID) -> ID? {
        guard let index = queued.firstIndex(of: id) else { return nil }
        let line = running + queued
        let ahead = running.count + index - cap
        return ahead >= 0 ? line[ahead] : nil
    }
}
