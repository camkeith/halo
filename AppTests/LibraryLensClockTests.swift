import AppKit
import HaloCore
import HaloData
import HaloUI
import Synchronization
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct LibraryLensClockTests {
    @Test func midnightRefreshesAnActiveRelativeSearch() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        calendar.locale = Locale(identifier: "en_US")
        func date(_ day: Int, hour: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)))
        }
        let dec1 = try date(1)
        let dec2 = try date(2)
        let dec8 = try date(8)
        let dec9 = try date(9)
        let previous = DateInterval(start: dec1, end: dec8)
        let expected = DateInterval(start: dec2, end: dec9)
        let stub = LensClockSearch()
        defer {
            Task {
                await stub.releaseOldReply()
                await stub.releaseReplacement()
            }
        }
        let defaults = try #require(UserDefaults(suiteName: "halo-lens-clock-\(UUID())"))
        let model = LibraryWindowModel(store: nil, search: stub.search, defaults: defaults, calendar: calendar)
        let center = NotificationCenter()
        let clock = LensClockInput(now: try date(7, hour: 23), calendar: calendar)
        model.observeCalendar(in: center, now: { clock.now }, calendar: { clock.calendar })
        model.state.snapshot.dictations = [
            HaloUI.LibraryItem(id: "first", title: "Older", createdAt: dec1, kind: .dictation, hasCopyText: true),
            HaloUI.LibraryItem(id: "stays", title: "Still in range", createdAt: dec2, kind: .dictation),
            HaloUI.LibraryItem(id: "enters", title: "New day", createdAt: dec8, kind: .dictation),
        ]
        model.state.lens.rangePreset = .last7Days
        model.state.lens.query = "first"
        try await waitFor { model.state.search?.query == "first" }
        #expect(model.state.listRows.map(\.itemID) == ["stays", "first"])
        model.state.lens.query = "active"
        try await waitFor { await stub.requests.count == 2 }
        #expect(await stub.requests.map(\.range) == [previous, previous])
        #expect(model.state.showsSearchResults)

        let priorRow = try #require(model.state.search?.groups.first?.rows.first)
        #expect(priorRow.excerpt != nil)
        model.state.selection = [priorRow.id]
        #expect(model.state.selectedDictationIDs == ["first"])
        let controller = MainWindowController(model: model)
        let window = controller.window
        defer { window.close() }
        window.orderFront(nil)
        try await waitFor {
            window.contentView?.layoutSubtreeIfNeeded()
            return (collectionTable(in: window)?.numberOfRows ?? 0) > 0
        }

        clock.now = dec8
        // A read can happen before macOS delivers its day-change notification.
        #expect(model.state.now == dec8)
        #expect(model.state.effectiveLens.range == expected)
        #expect(model.state.listRows.map(\.itemID) == ["enters", "stays"])
        #expect(await stub.requests.map(\.range) == [previous, previous])
        center.post(name: .NSCalendarDayChanged, object: nil)

        #expect(model.state.effectiveLens.range == expected)
        let option = LensRangeOption.option(for: model.state.lens, now: model.state.now, calendar: model.state.calendar)
        #expect(option.title == "Last 7 days")
        #expect(model.state.listRows.map(\.itemID) == ["enters", "stays"])
        try await waitFor { await stub.requests.count == 3 }
        #expect(model.state.search == nil)
        #expect(model.state.visibleRowIDs.isEmpty)
        #expect(model.state.selectedDictationIDs.isEmpty)
        // The old excerpt's row owns its Open and Copy controls. It must unmount while the new reply is held.
        try await waitFor {
            window.contentView?.layoutSubtreeIfNeeded()
            return collectionTable(in: window) == nil
        }
        await stub.releaseReplacement()
        try await waitFor { model.state.search?.groups.first?.rows.first?.createdAt == dec2 }
        try await waitFor {
            window.contentView?.layoutSubtreeIfNeeded()
            return (collectionTable(in: window)?.numberOfRows ?? 0) > 0
        }
        #expect(await stub.requests.map(\.range) == [previous, previous, expected])

        await stub.releaseOldReply()
        try await waitFor { await stub.finished == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.state.search?.groups.first?.rows.first?.createdAt == dec2)

        let sameDayState = model.state
        clock.now = try date(8, hour: 1)
        center.post(name: .NSSystemClockDidChange, object: nil)
        #expect(model.state.now == clock.now)
        #expect(model.state == sameDayState)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await stub.requests.count == 3)

        clock.now = dec8
        clock.calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let shifted = try #require(
            DateRangePreset.last7Days.interval(now: clock.now, calendar: clock.calendar))
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        #expect(model.state.calendar == clock.calendar)
        #expect(shifted != expected)
        try await waitFor { model.state.search?.groups.first?.rows.first?.createdAt == shifted.start }
        #expect(await stub.requests.map(\.range) == [previous, previous, expected, shifted])
        #expect(await stub.requests.last?.calendar == clock.calendar)
    }

    private func waitFor(
        sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: waitLimit(.seconds(2)))
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition(), sourceLocation: sourceLocation)
    }
}

private nonisolated final class LensClockInput: Sendable {
    private let instant: Mutex<Date>
    private let civilCalendar: Mutex<Calendar>

    var now: Date {
        get { instant.withLock { $0 } }
        set { instant.withLock { $0 = newValue } }
    }

    var calendar: Calendar {
        get { civilCalendar.withLock { $0 } }
        set { civilCalendar.withLock { $0 = newValue } }
    }

    init(now: Date, calendar: Calendar) {
        instant = Mutex(now)
        civilCalendar = Mutex(calendar)
    }
}

private actor LensClockSearch {
    struct Request: Sendable {
        let range: DateInterval?
        let calendar: Calendar
    }

    private(set) var requests: [Request] = []
    private(set) var finished = 0
    private var oldReply: CheckedContinuation<Void, Never>?
    private var replacement: CheckedContinuation<Void, Never>?
    private var replacementReleased = false
    private var released = false

    nonisolated var search: LibrarySearch {
        { [self] query, _, range, calendar in
            await answer(text: query.text, range: range, calendar: calendar)
        }
    }

    func releaseOldReply() {
        released = true
        oldReply?.resume()
        oldReply = nil
    }

    func releaseReplacement() {
        replacementReleased = true
        replacement?.resume()
        replacement = nil
    }

    private func answer(text: String, range: DateInterval?, calendar: Calendar) async -> SearchResults {
        requests.append(Request(range: range, calendar: calendar))
        if requests.count == 2 && !released {
            await withCheckedContinuation { oldReply = $0 }
        } else if requests.count == 3 && !replacementReleased {
            await withCheckedContinuation { replacement = $0 }
        }
        finished += 1
        guard let range else { return SearchResults(groups: [], problems: []) }
        let hit = SearchHit(id: text, kind: .dictation, title: text, createdAt: range.start, excerpt: text)
        return SearchResults(groups: [SearchGroup(kind: .dictation, hits: [hit], total: 1)], problems: [])
    }
}
