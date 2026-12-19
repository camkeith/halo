import Foundation
import HaloData
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Records whether each read ran on the main thread, then reads the real temporary store.
nonisolated final class ThreadProbeStore: DictationCalendarStore {
    let inner: LocalStore
    let onMain = Mutex<[Bool]>([])

    init(_ inner: LocalStore) { self.inner = inner }

    func dictationSummaries(in interval: DateInterval) async throws -> [DictationSummary] {
        let main = pthread_main_np() != 0
        onMain.withLock { $0.append(main) }
        return try await inner.dictationSummaries(in: interval)
    }
}

/// The dictation lane's source (add-calendar-views D7, D29): dictation history's rows through the library, off the
/// main actor, clustered within 15 minutes, and following the history's changes.
@MainActor @Suite struct DictationCalendarSourceTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func insert(_ store: LocalStore, _ text: String, at offset: TimeInterval) async throws -> String {
        try await store.insertDictation(
            rawText: text, cleanedText: nil, bundleID: nil, createdAt: base.addingTimeInterval(offset))
    }

    @Test func dictationsInRangeFromATemporaryStore() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        _ = try await insert(temporary.store, "before the range", at: -60)
        let first = try await insert(temporary.store, "first words of the morning", at: 0)
        let second = try await insert(temporary.store, "second", at: 600)
        _ = try await insert(temporary.store, "after the range", at: 3_600)
        let probe = ThreadProbeStore(temporary.store)
        let source = DictationCalendarSource(store: probe, history: nil)
        #expect(source.kind == .dictation)
        let items = try await source.items(in: DateInterval(start: base, duration: 3_600))
        #expect(items.map(\.id) == [first, second])
        #expect(items.map(\.title) == ["first words of the morning", "second"])
        #expect(items.allSatisfy { $0.kind == .dictation && $0.state == .ready && $0.linkedEvent == nil })
        // No audio length: the item is a moment.
        #expect(items[0].start == base && items[0].end == base)
        #expect(items[0].audioMilliseconds == nil)
        // Called from the main actor, the read ran elsewhere.
        #expect(probe.onMain.withLock { $0 } == [false])
    }

    @Test func lengthAndStateComeFromTheSummary() {
        let summary = DictationSummary(
            id: "d", createdAt: base, preview: "", appName: nil, audioMilliseconds: 12_500, state: .untranscribed,
            outcome: nil, recovered: true, shownEqualsRaw: true)
        let item = DictationCalendarSource.item(summary)
        #expect(item.end.timeIntervalSince(item.start) == 12.5)
        #expect(item.audioMilliseconds == 12_500)
        #expect(item.state == .untranscribed)
    }

    @Test(arguments: [0, 59_999])
    func knownLengthUsesTheDictationsClock(milliseconds: Int) {
        let summary = DictationSummary(
            id: "d", createdAt: base, preview: "Words", appName: nil, audioMilliseconds: milliseconds, state: .done,
            outcome: nil, recovered: false, shownEqualsRaw: true, hasCopyText: true)
        let item = DictationCalendarSource.item(summary)
        #expect(item.audioMilliseconds == milliseconds)
        #expect(item.end == item.start.addingTimeInterval(Double(milliseconds) / 1000))
        #expect(item.audioMilliseconds.map(DictationsViewState.duration) == (milliseconds == 0 ? "0:00" : "0:59"))
    }

    @Test func clustersWithinFifteenMinutesOnOneDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 2)))
        func item(_ id: String, _ minutes: Double) -> CalendarHaloItem {
            let start = day.addingTimeInterval(minutes * 60)
            return CalendarHaloItem(id: id, kind: .dictation, start: start, end: start, title: id)
        }
        let items = [
            item("c", 12), item("a", 0), item("b", 5), item("d", 14.99),
            // 15 minutes after the cluster's first: a new tick.
            item("e", 15), item("f", 40),
            // 11:55 PM and 12:05 AM: two days, so two ticks.
            item("g", 9 * 60 + 53), item("h", 10 * 60 + 3),
        ]
        let clusters = DictationCalendarSource.clusters(items, calendar: calendar)
        #expect(clusters.map { $0.map(\.id) } == [["a", "b", "c", "d"], ["e"], ["f"], ["g"], ["h"]])
    }

    @Test func aDeletedDictationLeavesTheStream() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let kept = try await insert(temporary.store, "kept", at: 0)
        let deleted = try await insert(temporary.store, "deleted", at: 60)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let source = DictationCalendarSource(store: temporary.store, history: history)
        let range = DateInterval(start: base, duration: 3_600)
        #expect(try await source.items(in: range).map(\.id) == [kept, deleted])

        let changes = Mutex(0)
        let stream = source.changes()
        let follower = Task {
            for await _ in stream { changes.withLock { $0 += 1 } }
        }
        defer { follower.cancel() }
        try await temporary.store.deleteDictation(id: deleted)
        // The subscription starts asynchronously: post until the source passes a change on.
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while changes.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            await history.post(.removed(id: deleted))
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(changes.withLock { $0 } > 0)
        #expect(try await source.items(in: range).map(\.id) == [kept])
        // Progress notices carry no change for the lane.
        let before = changes.withLock { $0 }
        await history.post(.transcribing(id: kept))
        try await Task.sleep(for: .milliseconds(50))
        #expect(changes.withLock { $0 } == before)
    }

    @Test func deleteAllDictationsEmptiesTheLane() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        _ = try await insert(temporary.store, "first", at: 0)
        _ = try await insert(temporary.store, "second", at: 60)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let source = DictationCalendarSource(store: temporary.store, history: history)
        let range = DateInterval(start: base, duration: 3_600)
        #expect(try await source.items(in: range).count == 2)

        let changes = Mutex(0)
        let stream = source.changes()
        let follower = Task {
            for await _ in stream { changes.withLock { $0 += 1 } }
        }
        defer { follower.cancel() }
        _ = try await temporary.store.deleteAllDictations()
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while changes.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            await history.post(.deletedAll)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(changes.withLock { $0 } > 0)
        #expect(try await source.items(in: range).isEmpty)
    }

    @Test func noHistoryEndsTheStream() async {
        let source = DictationCalendarSource(store: ThreadProbeStoreStub(), history: nil)
        var count = 0
        for await _ in source.changes() { count += 1 }
        #expect(count == 0)
    }
}

nonisolated final class ThreadProbeStoreStub: DictationCalendarStore {
    func dictationSummaries(in interval: DateInterval) async throws -> [DictationSummary] { [] }
}
