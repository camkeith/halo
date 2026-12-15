import AppKit
import Foundation
import HaloCore
import Observation
import Synchronization
import Testing

@testable import Halo

/// The fake backend, a visible service and a model on the week of December 7, 2026, shared by the model and motion
/// suites. Never the real calendar or the real defaults.
@MainActor final class CalendarModelHarness {
    /// The accessibility options the model reads, set by a test.
    final class Options {
        var value = CalendarAccessibility(reduceMotion: false, increaseContrast: false)
    }

    let database = FakeCalendarDatabase()
    let backend: FakeCalendarBackend
    let service: CalendarService
    let model: CalendarModel
    let workspace = NotificationCenter()
    let options = Options()
    static let week = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))

    init(events: [FakeCalendarDatabase.Event] = [], haloSources: [any CalendarHaloItemSource] = []) {
        database.add(events)
        backend = FakeCalendarBackend(database: database)
        service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let options = options
        model = CalendarModel(
            service: service, period: CalendarPeriod(view: .week, interval: Self.week), haloSources: haloSources,
            accessibility: { options.value }, workspaceCenter: workspace)
        service.updateVisibility(sectionShown: true, windowVisible: true)
    }

    static func event(_ id: String, title: String = "Event", day: Int, hour: Int, minutes: Int = 60)
        -> FakeCalendarDatabase.Event
    {
        FakeCalendar.event(FakeCalendar.fields(id, title: title, start: FakeCalendar.date(day, hour), minutes: minutes))
    }

    static func key(_ id: String) -> OccurrenceKey { OccurrenceKey(itemID: id, instance: .single) }

    /// Waits until the model draws exactly `ids`.
    func drawn(_ ids: Set<String>) async -> Bool {
        await eventually { Set(model.occurrences.keys.map(\.itemID)) == ids }
    }

    /// ⌘R: refetches at once, without the coalescing timer.
    func refetch() { service.refreshCommand() }

    /// ⌘R, then waits until the fetch ran and its result had time to reach the model.
    func refetchAndSettle() async {
        let before = backend.fetchCount
        refetch()
        #expect(await eventually { backend.fetchCount > before })
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    func setAccessibility(reduceMotion: Bool, increaseContrast: Bool = false) {
        options.value = CalendarAccessibility(reduceMotion: reduceMotion, increaseContrast: increaseContrast)
        workspace.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
}

/// The section's state across reloads (add-calendar-views D10, calendar-sync "Diff and calm reloads" and "Reloads keep
/// the user's place").
@MainActor @Suite struct CalendarModelTests {
    typealias Harness = CalendarModelHarness

    @Test func theDiffIsAppliedByKey() async throws {
        let harness = Harness(events: [
            Harness.event("crit", title: "Design crit", day: 8, hour: 10),
            Harness.event("lunch", title: "Lunch", day: 9, hour: 12),
        ])
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch"]))
        let lunch = try #require(model.occurrences[Harness.key("lunch")])

        harness.database.update(itemID: "crit") { $0.fields.title = "Crit" }
        harness.refetch()
        #expect(await eventually { model.occurrences[Harness.key("crit")]?.title == "Crit" })
        #expect(model.occurrences.count == 2)
        #expect(model.occurrences[Harness.key("lunch")] == lunch)
    }

    @Test func anUnchangedFetchChangesNothingObservable() async {
        let harness = Harness(events: [Harness.event("crit", day: 8, hour: 10)])
        let model = harness.model
        #expect(await harness.drawn(["crit"]))
        let changed = ObservationFlag()
        withObservationTracking {
            _ = model.occurrences
            _ = model.selection
        } onChange: {
            changed.fire()
        }
        await harness.refetchAndSettle()
        model.reload()
        #expect(!changed.fired)
    }

    @Test func theSelectionIsKeptByKey() async {
        let harness = Harness(events: [
            Harness.event("crit", day: 8, hour: 10), Harness.event("lunch", day: 9, hour: 12),
        ])
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch"]))
        model.selection = .event(Harness.key("crit"))

        harness.database.update(itemID: "lunch") { $0.fields.title = "Long lunch" }
        harness.database.update(itemID: "crit") {
            $0.fields.start = FakeCalendar.date(10, 15)
            $0.fields.end = FakeCalendar.date(10, 16)
        }
        harness.refetch()
        #expect(await eventually { model.occurrences[Harness.key("crit")]?.start == FakeCalendar.date(10, 15) })
        #expect(model.selection == .event(Harness.key("crit")))
    }

    @Test func aSelectionThatLeftTheRangeClearsUnlessItsPopoverIsOpen() async {
        let harness = Harness(events: [
            Harness.event("crit", day: 8, hour: 10), Harness.event("lunch", day: 9, hour: 12),
        ])
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch"]))

        model.selection = .event(Harness.key("crit"))
        harness.database.remove(itemID: "crit")
        harness.refetch()
        #expect(await harness.drawn(["lunch"]))
        #expect(model.selection == nil)
        #expect(model.openPopover == nil)

        model.selection = .event(Harness.key("lunch"))
        model.openPopover = .event(Harness.key("lunch"))
        harness.database.remove(itemID: "lunch")
        harness.refetch()
        #expect(await harness.drawn([]))
        #expect(model.selection == .event(Harness.key("lunch")))
        #expect(model.openPopover == .event(Harness.key("lunch")))
    }

    @Test func aReloadKeepsTheUsersPlace() async {
        let harness = Harness(events: [Harness.event("review", day: 8, hour: 15)])
        let model = harness.model
        #expect(await harness.drawn(["review"]))
        let anchor = CalendarScrollAnchor(periodStart: Harness.week.start, minute: 14 * 60)
        let strip = CalendarStripPosition(
            leadingDay: FakeCalendar.date(8), fraction: 0.4, settleTarget: FakeCalendar.date(9))
        model.scrollAnchor = anchor
        model.stripPosition = strip
        model.allDayExpanded = true
        model.slotCursor = FakeCalendar.date(9, 16)
        model.query = "review"

        // An event inserted above the anchor, while the strip settles.
        harness.database.add(Harness.event("standup", day: 8, hour: 9))
        harness.refetch()
        #expect(await harness.drawn(["review", "standup"]))
        #expect(model.scrollAnchor == anchor)
        #expect(model.stripPosition == strip)
        #expect(model.allDayExpanded)
        #expect(model.slotCursor == FakeCalendar.date(9, 16))
        #expect(model.query == "review")

        // The strip crossing a column while settling shows the next days and leaves the settle alone.
        let calendar = Calendar.current
        let next = DateInterval(
            start: calendar.date(byAdding: .day, value: 1, to: Harness.week.start)!,
            end: calendar.date(byAdding: .day, value: 1, to: Harness.week.end)!)
        model.show(CalendarPeriod(view: .week, interval: next))
        #expect(model.stripPosition == strip)
        #expect(model.scrollAnchor.minute == 14 * 60)
        #expect(model.allDayExpanded && model.query == "review")
        #expect(model.occurrences.count == 2)
    }

    @Test func haloItemsComeFromTheirSourcesAndAGoneOneClearsItsSelection() async {
        let source = ChangingHaloSource()
        source.set([
            CalendarHaloItem(
                id: "d1", kind: .dictation, start: FakeCalendar.date(8, 11), end: FakeCalendar.date(8, 11, 1),
                title: "Note to self")
        ])
        let harness = Harness(haloSources: [source])
        let model = harness.model
        #expect(await eventually { model.haloItems.map(\.id) == ["d1"] })
        model.selection = .halo(.dictation, "d1")

        source.set([])
        #expect(await eventually { model.haloItems.isEmpty })
        #expect(model.selection == nil)
    }

    @Test func accessibilityInputsFollowTheSystemNotification() async {
        let harness = Harness()
        #expect(!harness.model.reduceMotion && !harness.model.increaseContrast)
        harness.setAccessibility(reduceMotion: true, increaseContrast: true)
        #expect(harness.model.reduceMotion && harness.model.increaseContrast)
    }
}

/// Records that an observation fired.
final class ObservationFlag: Sendable {
    private let state = Mutex(false)
    var fired: Bool { state.withLock { $0 } }
    func fire() { state.withLock { $0 = true } }
}

/// A Halo item source whose items a test changes; each change is announced on its stream.
final class ChangingHaloSource: CalendarHaloItemSource {
    let kind = CalendarHaloKind.dictation
    private let state = Mutex<(items: [CalendarHaloItem], continuations: [AsyncStream<Void>.Continuation])>(([], []))

    func set(_ items: [CalendarHaloItem]) {
        let continuations = state.withLock {
            $0.items = items
            return $0.continuations
        }
        for continuation in continuations { continuation.yield() }
    }

    func items(in interval: DateInterval) async throws -> [CalendarHaloItem] {
        state.withLock { $0.items }.filter { interval.contains($0.start) }
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.continuations.append(continuation) }
        return stream
    }
}
