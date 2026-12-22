import Foundation
import HaloCore

/// Every later occurrence of one series, from a date on: what "All Future Events" removes (add-calendar-editing D8).
nonisolated struct CalendarSeriesRemoval: Hashable, Sendable {
    var itemID: String
    var externalID: String?
    var calendarID: String
    var from: Date

    init(_ occurrence: CalendarOccurrence) {
        itemID = occurrence.key.itemID
        externalID = occurrence.externalID
        calendarID = occurrence.calendarID
        from = occurrence.occurrenceDate
    }

    func hides(_ occurrence: CalendarOccurrence) -> Bool {
        guard occurrence.calendarID == calendarID, occurrence.occurrenceDate >= from else { return false }
        return occurrence.key.itemID == itemID || (externalID != nil && occurrence.externalID == externalID)
    }
}

/// What the grid shows while a write is waiting or has not been read back yet (D8). Pure. Each entry stays until a
/// fetch that started after its write has read both where the event was and where it is, so a fetch already running
/// cannot make a moved block jump back.
nonisolated struct CalendarPendingOverlay: Sendable, Equatable {
    /// `after` before the write has returned: no fetch can settle the entry.
    static let writing = Int.max
    /// The key of the editor's new event, which is drawn on the grid only (D6).
    static let draftKey = OccurrenceKey(itemID: "halo.draft", instance: .single)

    struct Entry: Sendable, Equatable {
        /// The event before the change; nil for a new one.
        var original: CalendarOccurrence?
        /// The event after it; nil for a removal. Its key may differ from the entry's.
        var value: CalendarOccurrence?
        var after: Int
    }

    private(set) var entries: [OccurrenceKey: Entry] = [:]
    private(set) var series: [CalendarSeriesRemoval: Int] = [:]

    var isEmpty: Bool { entries.isEmpty && series.isEmpty }

    /// An earlier change that brought an event to `key` keeps hiding where it came from, but `entry` draws it now.
    mutating func set(_ entry: Entry, for key: OccurrenceKey) {
        for (other, earlier) in entries where other != key && earlier.value?.key == key {
            entries[other]?.value = nil
        }
        entries[key] = entry
    }

    mutating func remove(_ removal: CalendarSeriesRemoval, after: Int) {
        series[removal] = after
    }

    /// The write failed, was undone or was never made: the block returns.
    mutating func discard(_ key: OccurrenceKey) {
        entries[key] = nil
    }

    mutating func discard(_ removal: CalendarSeriesRemoval) {
        series[removal] = nil
    }

    func apply(to occurrences: [OccurrenceKey: CalendarOccurrence], in interval: DateInterval)
        -> [OccurrenceKey: CalendarOccurrence]
    {
        guard !isEmpty else { return occurrences }
        var result = occurrences
        for removal in series.keys {
            result = result.filter { !removal.hides($0.value) }
        }
        for key in entries.keys { result[key] = nil }
        for entry in entries.values {
            guard let value = entry.value, CalendarOccurrenceCache.overlaps(value, interval) else { continue }
            result[value.key] = value
        }
        return result
    }

    /// A fetch of `generation` covering `interval` was applied to a cache that now holds `loaded`. An entry goes
    /// when that fetch read every place the cache still holds for it.
    mutating func settle(generation: Int, interval: DateInterval, loaded: [DateInterval]) {
        entries = entries.filter { _, entry in
            guard generation > entry.after else { return true }
            return [entry.original, entry.value].compactMap { $0 }.contains { occurrence in
                !CalendarOccurrenceCache.overlaps(occurrence, interval)
                    && loaded.contains { CalendarOccurrenceCache.overlaps(occurrence, $0) }
            }
        }
        series = series.filter { _, after in generation <= after }
    }
}
