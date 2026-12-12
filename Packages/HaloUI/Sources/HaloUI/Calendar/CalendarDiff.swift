import Foundation
import SwiftUI

/// What a fetch changed in the drawn occurrences (D10). A key missing from a fetch only "left the range": it is not
/// in this range or not visible, never a deletion (D9); D14's deleted state comes from the store's re-resolve, not
/// from here.
public struct CalendarDiff<Key: Hashable & Sendable>: Equatable, Sendable {
    /// New keys: fade in over `quick`.
    public var inserted: Set<Key> = []
    /// Same key, new start or end: move or resize with `snap`, never a fade out and in.
    public var moved: Set<Key> = []
    /// Same key and times, other values changed: redrawn in place.
    public var updated: Set<Key> = []
    /// Drawn keys inside the fetched interval and missing from its result: fade out over `quick`.
    public var leftRange: Set<Key> = []

    public var isEmpty: Bool { inserted.isEmpty && moved.isEmpty && updated.isEmpty && leftRange.isEmpty }
}

/// The occurrences on screen and the fetches applied to them (D9, D10, review E5). Results arrive with a generation
/// number and the interval they cover: an older result is dropped only when newer applied fetches cover its whole
/// interval, and otherwise merged for the part they do not cover, so a late prefetch never starves the day strip.
public struct CalendarDrawnSet<Key: Hashable & Sendable, Item: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var items: [Key: Item] = [:]
    /// Applied fetches, newest last; only the last few are needed to judge a late result.
    private var applied: [Fetch] = []
    private let span: @Sendable (Item) -> DateInterval

    private struct Fetch: Equatable {
        var generation: Int
        var interval: DateInterval
    }

    /// `span` gives an item's start and end, which decide where it lies and whether it moved.
    public init(span: @escaping @Sendable (Item) -> DateInterval) {
        self.span = span
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.items == rhs.items && lhs.applied == rhs.applied }

    /// Applies a fetch result and returns what changed, or nil when newer applied fetches cover its whole interval.
    public mutating func apply(generation: Int, interval: DateInterval, items result: [Key: Item]) -> CalendarDiff<Key>?
    {
        let newer = applied.filter { $0.generation > generation }.map(\.interval)
        let open = Self.subtract(newer, from: interval)
        guard !open.isEmpty else { return nil }
        // The parts of the interval this result still governs: all of it when it is the newest, else what newer
        // fetches left uncovered, and then only items that lie wholly there.
        func governed(_ item: Item) -> Bool {
            let range = span(item)
            guard newer.isEmpty else { return open.contains { Self.contains($0, range) } }
            return Self.overlaps(range, interval)
        }
        var diff = CalendarDiff<Key>()
        for (key, item) in result where governed(item) {
            guard let old = items[key] else {
                diff.inserted.insert(key)
                items[key] = item
                continue
            }
            guard old != item else { continue }
            if span(old) != span(item) { diff.moved.insert(key) } else { diff.updated.insert(key) }
            items[key] = item
        }
        for (key, item) in items where result[key] == nil && governed(item) {
            diff.leftRange.insert(key)
        }
        for key in diff.leftRange { items[key] = nil }
        applied.append(Fetch(generation: generation, interval: interval))
        applied.sort { $0.generation < $1.generation }
        if applied.count > 16 { applied.removeFirst(applied.count - 16) }
        return diff
    }

    /// Whether `range` overlaps `interval`; an instant counts when it lies inside.
    static func overlaps(_ range: DateInterval, _ interval: DateInterval) -> Bool {
        if range.duration == 0 { return range.start >= interval.start && range.start < interval.end }
        return range.start < interval.end && range.end > interval.start
    }

    static func contains(_ outer: DateInterval, _ inner: DateInterval) -> Bool {
        inner.start >= outer.start && inner.end <= outer.end && overlaps(inner, outer)
    }

    /// `interval` minus every interval in `cuts`, as the remaining pieces.
    static func subtract(_ cuts: [DateInterval], from interval: DateInterval) -> [DateInterval] {
        var pieces = [interval]
        for cut in cuts {
            pieces = pieces.flatMap { piece -> [DateInterval] in
                guard cut.start < piece.end, cut.end > piece.start else { return [piece] }
                var rest: [DateInterval] = []
                if cut.start > piece.start { rest.append(DateInterval(start: piece.start, end: cut.start)) }
                if cut.end < piece.end { rest.append(DateInterval(start: cut.end, end: piece.end)) }
                return rest
            }
        }
        return pieces
    }
}

/// How one drawn block changes on screen after a reload (D10, D24): a move or resize slides with `snap` (220 ms, no
/// overshoot), an arrival or a block that left the range fades over `quick`, and under Reduce Motion every one is a
/// 120 ms opacity change. A block redrawn in place (same times, other values) has no motion.
public struct CalendarBlockMotion: Equatable, Sendable {
    public enum Change: Sendable, Equatable { case move, arrive, leave }
    public enum Curve: Sendable, Equatable { case snap, quick, reduceMotionFade }

    public var change: Change
    public var curve: Curve

    public init(change: Change, reduceMotion: Bool) {
        self.change = change
        curve = reduceMotion ? .reduceMotionFade : (change == .move ? .snap : .quick)
    }

    /// Seconds, from the motion tokens.
    public var duration: Double {
        switch curve {
        case .snap: HaloTokens.Motion.snap
        case .quick: HaloTokens.Motion.quick
        case .reduceMotionFade: HaloTokens.Motion.reduceMotionFade
        }
    }

    /// Opacity only: arrivals and removals always, and every change under Reduce Motion (a moved block fades out
    /// and in at its new place instead of sliding).
    public var fadesOnly: Bool { change != .move || curve == .reduceMotionFade }

    public var animation: Animation {
        switch curve {
        case .snap: .spring(duration: duration, bounce: 0)
        case .quick: .easeInOut(duration: duration)
        case .reduceMotionFade: .linear(duration: duration)
        }
    }
}

extension CalendarDiff {
    /// The motion of each changed key; empty for an unchanged fetch, so nothing animates.
    public func motions(reduceMotion: Bool) -> [Key: CalendarBlockMotion] {
        var motions: [Key: CalendarBlockMotion] = [:]
        for key in moved { motions[key] = CalendarBlockMotion(change: .move, reduceMotion: reduceMotion) }
        for key in inserted { motions[key] = CalendarBlockMotion(change: .arrive, reduceMotion: reduceMotion) }
        for key in leftRange { motions[key] = CalendarBlockMotion(change: .leave, reduceMotion: reduceMotion) }
        return motions
    }
}
