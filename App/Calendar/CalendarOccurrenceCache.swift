import Foundation
import HaloCore

/// The occurrences fetched so far and the intervals they cover (add-calendar-views D9, review E5). Pure. Fetch results
/// are applied by generation: a result is dropped only when newer applied fetches cover its whole interval; otherwise
/// it is merged for the part no newer fetch covered, never over a key a newer fetch wrote. Removal is per fetched
/// interval: a key there that is missing from the result means only "not in this range or not visible" (D10).
nonisolated struct CalendarOccurrenceCache: Sendable {
    private(set) var occurrences: [OccurrenceKey: CalendarOccurrence] = [:]
    /// The intervals applied fetches covered, merged and sorted.
    private(set) var loaded: [DateInterval] = []
    private var applied: [(generation: Int, interval: DateInterval)] = []
    private var writtenBy: [OccurrenceKey: Int] = [:]

    var latestGeneration: Int? { applied.last?.generation }

    /// Applies one fetch; false when it was dropped as stale.
    @discardableResult mutating func apply(_ fetch: CalendarFetch) -> Bool {
        let newer = applied.filter { $0.generation > fetch.generation }.map(\.interval)
        let open = Self.subtract(newer, from: fetch.interval)
        guard !open.isEmpty else { return false }
        let inOpen = { (occurrence: CalendarOccurrence) in open.contains { Self.overlaps(occurrence, $0) } }
        let fetched = Set(fetch.occurrences.map(\.key))
        for (key, occurrence) in occurrences
        where !fetched.contains(key) && (writtenBy[key] ?? 0) < fetch.generation && inOpen(occurrence) {
            occurrences[key] = nil
            writtenBy[key] = nil
        }
        for occurrence in fetch.occurrences
        where (writtenBy[occurrence.key] ?? 0) <= fetch.generation && inOpen(occurrence) {
            occurrences[occurrence.key] = occurrence
            writtenBy[occurrence.key] = fetch.generation
        }
        applied.append((fetch.generation, fetch.interval))
        // Fetches run one at a time, so a result older than the last few applied never arrives.
        if applied.count > 16 { applied.removeFirst(applied.count - 16) }
        loaded = Self.union(loaded + [fetch.interval])
        return true
    }

    mutating func removeAll() {
        self = CalendarOccurrenceCache()
    }

    /// Evict payloads and their bookkeeping together. Events spanning an edge still belong to the window.
    mutating func retain(in window: DateInterval) {
        for (key, event) in occurrences where !Self.overlaps(event, window) {
            occurrences[key] = nil
            writtenBy[key] = nil
        }
        loaded = loaded.compactMap { Self.intersection($0, window) }
        applied = applied.compactMap { entry in
            Self.intersection(entry.interval, window).map { (entry.generation, $0) }
        }
    }

    /// Remove hidden events even outside the current fetch without discarding the other calendars' coverage.
    mutating func removeOccurrences(inCalendars ids: Set<String>) {
        for (key, event) in occurrences where ids.contains(event.calendarID) {
            occurrences[key] = nil
            writtenBy[key] = nil
        }
    }

    /// Whether every moment of `interval` was covered by an applied fetch.
    func covers(_ interval: DateInterval) -> Bool {
        loaded.contains { $0.start <= interval.start && $0.end >= interval.end }
    }

    /// The end of the loaded interval holding `date`: how far the day strip may snap (D27).
    func loadedEnd(from date: Date) -> Date? {
        loaded.first { $0.start <= date && $0.end > date }?.end
    }

    /// The start of the loaded interval holding `date`.
    func loadedStart(from date: Date) -> Date? {
        loaded.first { $0.start <= date && $0.end > date }?.start
    }

    /// The occurrences overlapping `interval`, sorted by start.
    func occurrences(in interval: DateInterval) -> [CalendarOccurrence] {
        occurrences.values.filter { Self.overlaps($0, interval) }.sorted { $0.start < $1.start }
    }

    static func overlaps(_ occurrence: CalendarOccurrence, _ interval: DateInterval) -> Bool {
        if occurrence.end <= occurrence.start {
            return occurrence.start >= interval.start && occurrence.start < interval.end
        }
        return occurrence.start < interval.end && occurrence.end > interval.start
    }

    static func intersection(_ first: DateInterval, _ second: DateInterval) -> DateInterval? {
        let start = max(first.start, second.start)
        let end = min(first.end, second.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    /// `interval` minus every interval in `cuts`.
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

    static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }
}
