import Foundation
import Testing

@testable import HaloUI

@Suite struct CalendarDiffTests {
    private struct Event: Equatable, Sendable {
        var title: String
        var start: Date
        var end: Date
    }

    private let la = CalendarTestSupport.losAngeles

    private func at(_ day: Int, _ hour: Int = 9) -> Date { CalendarTestSupport.at(la, 2026, 12, day, hour) }

    private func event(_ title: String, day: Int, hour: Int = 9) -> Event {
        Event(title: title, start: at(day, hour), end: at(day, hour + 1))
    }

    private func interval(_ from: Int, _ to: Int) -> DateInterval {
        DateInterval(start: at(from, 0), end: at(to, 0))
    }

    private func drawn() -> CalendarDrawnSet<String, Event> {
        CalendarDrawnSet { DateInterval(start: $0.start, end: $0.end) }
    }

    @Test func identityByKeyAndNoOpFetch() throws {
        var set = drawn()
        let items = ["a": event("Design review", day: 8), "b": event("Lunch", day: 9)]
        let firstResult = set.apply(generation: 1, interval: interval(7, 14), items: items)
        let first = try #require(firstResult)
        #expect(first.inserted == ["a", "b"] && first.moved.isEmpty && first.leftRange.isEmpty)
        let againResult = set.apply(generation: 2, interval: interval(7, 14), items: items)
        let again = try #require(againResult)
        #expect(again.isEmpty)
        #expect(set.items == items)
    }

    @Test func aMovedEventIsAMoveNotARemoveAndInsert() throws {
        var set = drawn()
        _ = set.apply(generation: 1, interval: interval(7, 14), items: ["a": event("Design review", day: 8)])
        let movedResult = set.apply(
            generation: 2, interval: interval(7, 14), items: ["a": event("Design review", day: 10, hour: 15)])
        let moved = try #require(movedResult)
        #expect(moved.moved == ["a"])
        #expect(moved.inserted.isEmpty && moved.leftRange.isEmpty && moved.updated.isEmpty)
        let renamedResult = set.apply(
            generation: 3, interval: interval(7, 14), items: ["a": event("Crit", day: 10, hour: 15)])
        let renamed = try #require(renamedResult)
        #expect(renamed.updated == ["a"] && renamed.moved.isEmpty)
    }

    @Test func absenceOnlyLeavesTheRangeAndOnlyInsideTheFetch() throws {
        var set = drawn()
        _ = set.apply(
            generation: 1, interval: interval(1, 31),
            items: ["a": event("Design review", day: 8), "far": event("Dentist", day: 20)])
        let diffResult = set.apply(generation: 2, interval: interval(7, 14), items: [:])
        let diff = try #require(diffResult)
        // "a" left the fetched week; "far" lies outside it and stays drawn.
        #expect(diff.leftRange == ["a"])
        #expect(diff.inserted.isEmpty && diff.moved.isEmpty && diff.updated.isEmpty)
        #expect(set.items.keys.sorted() == ["far"])
    }

    @Test func olderResultCoveredByNewerFetchesIsDropped() {
        var set = drawn()
        _ = set.apply(generation: 2, interval: interval(1, 16), items: ["a": event("New", day: 8)])
        _ = set.apply(generation: 3, interval: interval(16, 31), items: [:])
        let stale = set.apply(generation: 1, interval: interval(7, 21), items: ["a": event("Old", day: 8)])
        #expect(stale == nil)
        #expect(set.items["a"]?.title == "New")
    }

    @Test func olderResultIsMergedForTheDaysItCovers() throws {
        var set = drawn()
        _ = set.apply(
            generation: 1, interval: interval(1, 31), items: ["early": event("Standup", day: 3)])
        _ = set.apply(generation: 3, interval: interval(7, 14), items: ["a": event("New", day: 8)])
        // A late prefetch (generation 2) over December 1 to 21 still lands for the days the newer week left open.
        let mergedResult = set.apply(
            generation: 2, interval: interval(1, 21),
            items: ["a": event("Old", day: 8), "later": event("Dentist", day: 18)])
        let merged = try #require(mergedResult)
        #expect(merged.inserted == ["later"])
        #expect(merged.leftRange == ["early"])
        #expect(merged.moved.isEmpty && merged.updated.isEmpty)
        #expect(set.items["a"]?.title == "New")
    }
}
