import Foundation

/// The rail's motion schedule as pure values (improve-timeline D8), so tests check timing without a view. Every
/// duration comes from `HaloTokens.Motion`; nothing repeats and nothing runs when idle.
enum RailMotion {
    /// One timed part of an animation, in seconds from its start.
    struct Step: Equatable, Sendable {
        enum Phase: Equatable, Sendable {
            /// The rail extends from the previous mark to the new one.
            case extend
            /// The mark appears (opacity and scale).
            case mark
            /// The row's time, title, caption and ledger column fade in.
            case text
            /// Reduce Motion: the whole row fades in at once.
            case fade
        }

        let phase: Phase
        let start: TimeInterval
        let duration: TimeInterval

        var end: TimeInterval { start + duration }
    }

    /// The latest any rail animation may end (D8).
    static let bound: TimeInterval = 0.4
    /// The draw-in stagger between neighbouring rows.
    static let stagger: TimeInterval = 0.02

    /// Rank the visible items by distance from Now. In a past range, start at the newest visible item instead.
    static func visitRows(in entries: ArraySlice<RailEntry>, now: Date?) -> [TimelineRow] {
        let newestFirst = entries.reversed().compactMap { entry -> TimelineRow? in
            guard case .row(let row, _) = entry.kind else { return nil }
            return row
        }
        guard let now else { return newestFirst }
        return newestFirst.sorted {
            abs($0.createdAt.timeIntervalSince(now)) < abs($1.createdAt.timeIntervalSince(now))
        }
    }

    /// A live arrival: extend, then mark, then text (370 ms); with Reduce Motion one 120 ms fade.
    static func arrival(reduceMotion: Bool) -> [Step] {
        if reduceMotion {
            return [Step(phase: .fade, start: 0, duration: HaloTokens.Motion.reduceMotionFade)]
        }
        let quick = HaloTokens.Motion.quick
        let stamp = HaloTokens.Motion.stamp
        return [
            Step(phase: .extend, start: 0, duration: quick),
            Step(phase: .mark, start: quick, duration: stamp),
            Step(phase: .text, start: quick + stamp, duration: quick),
        ]
    }

    /// Per-row delays for a draw-in, index 0 nearest to now: 20 ms apart, capped so each row's `quick` fade ends by
    /// 400 ms (rows past the cap start with the last staggered one). All zeros with Reduce Motion, which shows the
    /// rows at once.
    static func drawInDelays(visibleCount: Int, reduceMotion: Bool) -> [TimeInterval] {
        let count = max(0, visibleCount)
        if reduceMotion { return Array(repeating: 0, count: count) }
        let cap = bound - HaloTokens.Motion.quick
        return (0..<count).map { min(Double($0) * stagger, cap) }
    }

    /// Whether a row draws in on a visit: every row on the first visit since launch, afterwards only rows newer than
    /// the newest one the user has already seen drawn.
    static func drawsIn(createdAt: Date, seenThrough: Date?) -> Bool {
        guard let seenThrough else { return true }
        return createdAt > seenThrough
    }
}

/// Which dictations arrived live between two loads of the library (improve-timeline D13).
public enum RailArrivals {
    /// The ids of dictations in `current` that `previous` lacked, except recovered ones. Empty for a first load
    /// (`previous` nil), so opening the window or Try Again never animates. There is no age bound: `createdAt` is
    /// the recording start, so a long hands-free dictation still arrives.
    public static func detect(previous: Set<String>?, current: [LibraryItem]) -> Set<String> {
        guard let previous else { return [] }
        return Set(
            current.lazy
                .filter { $0.kind == .dictation && !$0.recovered && !previous.contains($0.id) }
                .map(\.id))
    }
}
