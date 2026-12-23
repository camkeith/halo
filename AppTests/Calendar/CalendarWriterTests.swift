import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo

/// The delete wait, held until the test lets it pass.
final class CalendarWaitGate: Sendable {
    private struct State {
        var delays: [Duration] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var delays: [Duration] { state.withLock { $0.delays } }
    var waitingCount: Int { state.withLock { $0.waiting.count } }

    func sleep(_ delay: Duration) async {
        await withCheckedContinuation { continuation in
            state.withLock {
                $0.delays.append(delay)
                $0.waiting.append(continuation)
            }
        }
    }

    func fire() {
        let waiting = state.withLock { state in
            let waiting = state.waiting
            state.waiting = []
            return waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

@MainActor struct CalendarWriterFixture {
    final class Seen {
        var allowed = true
        var available = true
        var toasts: [CalendarToast] = []
        var retired = 0
        /// Toasts posted ("Event added") and retired ("retired"), in order.
        var events: [String] = []
        var forgotten: [OccurrenceKey] = []
        var delay = Duration.seconds(10)
    }

    let database: FakeCalendarDatabase
    let backend: FakeCalendarBackend
    let service: CalendarService
    let writer: CalendarWriter
    let undo = UndoManager()
    let gate = CalendarWaitGate()
    let seen = Seen()

    var week: DateInterval { DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14)) }

    /// `groupsByEvent`: as the window's own undo manager, where a step of its own must close its group.
    init(_ events: [FakeCalendarDatabase.Event] = [], allowed: Bool = true, groupsByEvent: Bool = false) {
        let database = FakeCalendarDatabase()
        database.add(events)
        self.database = database
        backend = FakeCalendarBackend(database: database)
        service = CalendarService(store: CalendarStore(backend: backend))
        undo.groupsByEvent = groupsByEvent
        let seen = seen
        let gate = gate
        let undo = undo
        seen.allowed = allowed
        writer = CalendarWriter(
            service: service,
            environment: CalendarWriterEnvironment(
                isAvailable: { seen.available }, isAllowed: { seen.allowed }, allow: { seen.allowed = true },
                undoManager: { undo }, deleteDelay: { seen.delay },
                forgetRecordIntent: { seen.forgotten.append($0) },
                postToast: {
                    seen.toasts.append($0)
                    seen.events.append($0.title)
                },
                retireToast: {
                    seen.retired += 1
                    seen.events.append("retired")
                }, sleep: { await gate.sleep($0) }))
    }

    func first() async throws -> CalendarOccurrence {
        let fetch = try await service.store.fetch(week, hidden: [], depth: .full)
        return try #require(fetch.occurrences.first)
    }

    func all() async throws -> [CalendarOccurrence] {
        try await service.store.fetch(week, hidden: [], depth: .full).occurrences
    }

    var titles: [String] {
        database.state.withLock { $0.events.sorted { $0.fields.start < $1.fields.start }.map(\.fields.title) }
    }

    func draft(_ title: String = "Lunch") -> CalendarEventDraft {
        CalendarEventDraft(
            title: title, calendarID: "work", start: FakeCalendar.date(8, 12), end: FakeCalendar.date(8, 13),
            timeZone: .current)
    }

    /// Lets every queued write finish.
    func settle() async { await writer.flush() }

    func waitForDelete() async throws {
        try #require(await eventually { gate.waitingCount > 0 })
    }
}

@MainActor @Suite struct CalendarWriterTests {
    private func single(_ id: String = "a", hour: Int = 9, guests: Bool = false) -> FakeCalendarDatabase.Event {
        FakeCalendar.event(FakeCalendar.fields(id, start: FakeCalendar.date(8, hour), hasAttendees: guests))
    }

    @Test func editingIsOffUntilSavedOn() throws {
        let suite = "io.github.camkeith.halo.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalendarSettingsStore(defaults: defaults)
        #expect(!store.load().editing)
        var settings = store.load()
        settings.editing = true
        store.save(settings)
        #expect(store.load().editing)
    }

    @Test func nothingIsWrittenBeforeAllowChangesAndNotNowWritesNothing() async throws {
        let fixture = CalendarWriterFixture(allowed: false)
        let refused = Task { await fixture.writer.create(fixture.draft()) }
        try #require(await eventually { fixture.writer.prompt == .consent })
        #expect(fixture.backend.writes.isEmpty)
        fixture.writer.answer(.cancel)
        #expect(await refused.value == .cancelled)
        #expect(fixture.backend.writes.isEmpty)
        #expect(!fixture.seen.allowed)

        let allowed = Task { await fixture.writer.create(fixture.draft()) }
        try #require(await eventually { fixture.writer.prompt == .consent })
        fixture.writer.answer(.confirm)
        #expect(await allowed.value == .saved)
        #expect(fixture.seen.allowed)
        #expect(fixture.backend.writes == ["create"])
    }

    @Test func anUnavailableBuildNeitherAsksNorWrites() async {
        let fixture = CalendarWriterFixture()
        fixture.seen.available = false
        #expect(await fixture.writer.create(fixture.draft()) == .cancelled)
        #expect(fixture.writer.prompt == nil)
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func addThenUndoThenRedo() async {
        let fixture = CalendarWriterFixture()
        #expect(await fixture.writer.create(fixture.draft()) == .saved)
        #expect(fixture.titles == ["Lunch"])
        #expect(fixture.seen.toasts.map(\.title) == ["Event added"])
        #expect(fixture.undo.undoActionName == "Add Event")
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
        #expect(fixture.undo.canRedo)
        fixture.undo.redo()
        await fixture.settle()
        #expect(fixture.titles == ["Lunch"])
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
    }

    @Test func theToastsUndoLeavesNoSecondUndoInTheMenu() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft())
        let undo = try #require(fixture.seen.toasts.first?.undo)
        undo()
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
        #expect(!fixture.undo.canUndo)
    }

    @Test func anAddedEventThatGainedGuestsIsNotRemovedByUndo() async {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft())
        fixture.database.state.withLock { $0.events[0].fields.hasAttendees = true }
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles == ["Lunch"])
        #expect(fixture.seen.toasts.last?.title == "The event changed in another app. Nothing was undone.")
        #expect(!fixture.undo.canRedo)
    }

    @Test func deleteThenUndoWritesNothing() async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        #expect(await fixture.writer.delete(event) == .saved)
        try await fixture.waitForDelete()
        #expect(fixture.service.applyingPending(to: [event.key: event], in: fixture.week).isEmpty)
        fixture.undo.undo()
        #expect(fixture.service.applyingPending(to: [event.key: event], in: fixture.week).count == 1)
        fixture.gate.fire()
        await fixture.settle()
        #expect(fixture.backend.writes.isEmpty)
        #expect(fixture.titles == ["Event"])
        #expect(fixture.undo.canRedo)
    }

    @Test func deleteWritesOnceAfterTheWaitAndUndoMakesASimpleEventAgain() async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        await fixture.writer.delete(event)
        try await fixture.waitForDelete()
        #expect(fixture.gate.delays == [.seconds(10)])
        #expect(fixture.backend.writes.isEmpty)
        fixture.gate.fire()
        try #require(await eventually { fixture.titles.isEmpty })
        try #require(await eventually { fixture.seen.forgotten == [event.key] })
        await fixture.settle()
        #expect(fixture.backend.writes == ["remove this"])
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles == ["Event"])
        #expect(fixture.backend.writes == ["remove this", "create"])
    }

    @Test func undoMakesADeletedEventAgainWithItsNotesAndAlerts() async throws {
        let fixture = CalendarWriterFixture([
            FakeCalendar.event(
                FakeCalendar.fields("a", start: FakeCalendar.date(8, 9), hasNotes: true, hasAlarms: true),
                notes: "Bring the file", alarms: [.relative(-300)])
        ])
        await fixture.writer.delete(try await fixture.first())
        try await fixture.waitForDelete()
        fixture.gate.fire()
        await fixture.settle()
        try #require(await eventually { fixture.titles.isEmpty })
        fixture.undo.undo()
        await fixture.settle()
        let made = fixture.database.state.withLock { $0.events.first }
        #expect(made?.notes == "Bring the file")
        #expect(made?.alarms == [.relative(-300)])
    }

    @Test func losingAccessTakesTheWaitingDeleteAndItsUndo() async throws {
        let fixture = CalendarWriterFixture([single()])
        await fixture.service.checkAccess()
        await fixture.writer.delete(try await fixture.first())
        fixture.database.setAuthorization(.denied)
        await fixture.service.checkAccess()
        #expect(await eventually { !fixture.writer.hasWaitingDeletes })
        #expect(!fixture.undo.canUndo)
        #expect(fixture.backend.writes.isEmpty)
        fixture.gate.fire()
    }

    @Test func aWrittenDeleteWithGuestsOrARepeatHasNoUndo() async throws {
        let guests = CalendarWriterFixture([single(guests: true)])
        let event = try await guests.first()
        let deleting = Task { await guests.writer.delete(event) }
        try #require(await eventually { guests.writer.prompt == .guests(deleting: true) })
        guests.writer.answer(.confirm)
        #expect(await deleting.value == .saved)
        try #require(guests.undo.canUndo)
        await guests.settle()
        #expect(guests.titles.isEmpty)
        #expect(!guests.undo.canUndo)
        #expect(guests.seen.retired == 1)

        let series = CalendarWriterFixture(
            FakeCalendar.weekly("s", starts: [FakeCalendar.date(7, 9), FakeCalendar.date(9, 9)]))
        let second = try await series.all()[1]
        let asked = Task { await series.writer.delete(second) }
        try #require(await eventually { series.writer.prompt == .deleteRepeating(first: false, guests: false) })
        series.writer.answer(.thisEvent)
        _ = await asked.value
        await series.settle()
        #expect(series.titles == ["Standup"])
        #expect(!series.undo.canUndo)
    }

    @Test func writingOneDeleteKeepsTheOthersUndo() async throws {
        let fixture = CalendarWriterFixture([single("a", guests: true), single("b", hour: 11)])
        let events = try await fixture.all()
        let first = Task { await fixture.writer.delete(events[0]) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.confirm)
        _ = await first.value
        await fixture.writer.delete(events[1])
        try #require(await eventually { fixture.gate.waitingCount == 2 })
        fixture.gate.fire()
        try #require(await eventually { fixture.titles.isEmpty })
        await fixture.settle()
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles.count == 1)
        #expect(!fixture.undo.canUndo)
    }

    @Test func aLongerNoticeSettingWaitsTwentySeconds() async throws {
        let fixture = CalendarWriterFixture([single()])
        fixture.seen.delay = .seconds(20)
        await fixture.writer.delete(try await fixture.first())
        try await fixture.waitForDelete()
        #expect(fixture.gate.delays == [.seconds(20)])
        fixture.gate.fire()
        await fixture.settle()
    }

    @Test func undoAfterAChangeElsewhereWritesNothing() async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.start = from.start.addingTimeInterval(3600)
        to.end = from.end.addingTimeInterval(3600)
        #expect(await fixture.writer.save(event, from: from, to: to, moved: true) == .saved)
        #expect(fixture.undo.undoActionName == "Move Event")
        #expect(fixture.seen.toasts.last?.title == "Event moved")
        fixture.database.update(itemID: "a") { $0.fields.start = FakeCalendar.date(8, 15) }
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.backend.writes == ["apply this time"])
        #expect(fixture.seen.toasts.last?.title == "The event changed in another app. Nothing was undone.")
    }

    /// EventKit gives alerts back in its own order, which is not a change made in another app.
    @Test func anAlertChangeOnAnEventWithTwoAlertsCanBeUndone() async throws {
        let fixture = CalendarWriterFixture([
            FakeCalendar.event(
                FakeCalendar.fields("a", start: FakeCalendar.date(8, 9), hasAlarms: true),
                alarms: [.relative(-300), .relative(-3600)])
        ])
        let event = try await fixture.first()
        var from = CalendarEventDraft(occurrence: event)
        from.alerts = [.relative(-300), .relative(-3600)]
        var to = from
        to.alerts[0] = .relative(-900)
        #expect(await fixture.writer.save(event, from: from, to: to) == .saved)
        func alarms() -> Set<CalendarAlert> { Set(fixture.database.state.withLock { $0.events[0].alarms }) }
        #expect(alarms() == [.relative(-900), .relative(-3600)])
        fixture.undo.undo()
        await fixture.settle()
        #expect(alarms() == [.relative(-300), .relative(-3600)])
        fixture.undo.redo()
        await fixture.settle()
        #expect(alarms() == [.relative(-900), .relative(-3600)])
        #expect(fixture.seen.toasts.map(\.title) == ["Event changed"])
    }

    /// The window's undo manager groups by event, and nothing may happen on the Mac between a delete and its write.
    @Test func aWrittenSeriesDeleteLeavesNoEmptyUndoStep() async throws {
        let fixture = CalendarWriterFixture(
            FakeCalendar.weekly("s", starts: [FakeCalendar.date(9, 9)]), groupsByEvent: true)
        let event = try await fixture.first()
        await fixture.writer.create(fixture.draft("First"))
        await fixture.writer.create(fixture.draft("Second"))
        let deleting = Task { await fixture.writer.delete(event) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.thisEvent)
        _ = await deleting.value
        await fixture.settle()
        #expect(fixture.undo.undoActionName == "Add Event")
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles == ["First"])
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
        #expect(!fixture.undo.canUndo)
        fixture.gate.fire()
    }

    /// An event with guests cannot be made again, so its earlier steps have nothing left to act on.
    @Test func aWrittenDeleteWithGuestsTakesTheUndoOfItsEarlierMove() async throws {
        let fixture = CalendarWriterFixture([single(guests: true), single("b", hour: 11)])
        let events = try await fixture.all()
        for event in events {
            let from = CalendarEventDraft(occurrence: event)
            var to = from
            to.title = "Moved"
            let saving = Task { await fixture.writer.save(event, from: from, to: to) }
            if event.hasInvitees {
                try #require(await eventually { fixture.writer.prompt != nil })
                fixture.writer.answer(.confirm)
            }
            #expect(await saving.value == .saved)
        }
        let guests = try #require(try await fixture.all().first { $0.hasInvitees })
        let deleting = Task { await fixture.writer.delete(guests) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.confirm)
        _ = await deleting.value
        await fixture.settle()
        #expect(fixture.titles == ["Moved"])
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles == ["Event"])
        #expect(!fixture.undo.canUndo)
        #expect(!fixture.seen.toasts.map(\.title).contains("The event was deleted in another app."))
        fixture.gate.fire()
    }

    @Test func anEventDeletedWhileAnUndoIsWrittenStaysHidden() async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.start = from.start.addingTimeInterval(3600)
        to.end = from.end.addingTimeInterval(3600)
        await fixture.writer.save(event, from: from, to: to, moved: true)
        let moved = try await fixture.first()
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        fixture.undo.undo()
        let deleting = Task { await fixture.writer.delete(moved) }
        for _ in 0..<20 { await Task.yield() }
        release.signal()
        #expect(await deleting.value == .saved)
        #expect(fixture.service.applyingPending(to: [event.key: event], in: fixture.week).isEmpty)
        await fixture.settle()
        #expect(fixture.backend.writes == ["apply this time", "apply this time", "remove this"])
        #expect(fixture.titles.isEmpty)
        fixture.gate.fire()
    }

    @Test func moveUndoRedo() async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.start = from.start.addingTimeInterval(3600)
        to.end = from.end.addingTimeInterval(3600)
        await fixture.writer.save(event, from: from, to: to, moved: true)
        func start() -> Date { fixture.database.state.withLock { $0.events[0].fields.start } }
        #expect(start() == to.start)
        fixture.undo.undo()
        await fixture.settle()
        #expect(start() == from.start)
        fixture.undo.redo()
        await fixture.settle()
        #expect(start() == to.start)
    }

    @Test func theQuestionsNameNoEventAndOfferTheRightChoices() {
        let delete = CalendarEditQuestion(.deleteRepeating(first: true, guests: true))
        #expect(delete.choices.map(\.title) == ["Cancel", "Delete All Events", "Delete Only This Event"])
        #expect(delete.message == CalendarEditQuestion.invited)
        let split = CalendarEditQuestion(.changeRepeating(first: false, guests: false, seriesOnly: false))
        #expect(split.choices.map(\.title) == ["Cancel", "All Future Events", "Only This Event"])
        #expect(split.message == CalendarEditQuestion.cannotUndo)
        let series = CalendarEditQuestion(.changeRepeating(first: true, guests: false, seriesOnly: true))
        #expect(series.choices.map(\.answer) == [.cancel, .futureEvents])
        #expect(series.message == nil)
        #expect(CalendarEditQuestion(.consent).choices.map(\.title) == ["Not Now", "Allow Changes"])
    }

    @Test func allFutureFromALaterOccurrenceAddsNoUndoAndCancelWritesNothing() async throws {
        let fixture = CalendarWriterFixture(
            FakeCalendar.weekly(
                "s", starts: [FakeCalendar.date(7, 9), FakeCalendar.date(9, 9), FakeCalendar.date(11, 9)]))
        let second = try await fixture.all()[1]
        let from = CalendarEventDraft(occurrence: second)
        var to = from
        to.title = "Retro"
        let cancelled = Task { await fixture.writer.save(second, from: from, to: to) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.cancel)
        #expect(await cancelled.value == .cancelled)
        #expect(fixture.backend.writes.isEmpty)

        let saved = Task { await fixture.writer.save(second, from: from, to: to) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.futureEvents)
        #expect(await saved.value == .saved)
        #expect(fixture.titles == ["Standup", "Retro", "Retro"])
        #expect(!fixture.undo.canUndo)
    }

    @Test func allEventsFromTheFirstOccurrenceCanBeUndoneTogether() async throws {
        let fixture = CalendarWriterFixture(
            FakeCalendar.weekly("s", starts: [FakeCalendar.date(7, 9), FakeCalendar.date(9, 9)]))
        let first = try await fixture.first()
        let from = CalendarEventDraft(occurrence: first)
        var to = from
        to.title = "Retro"
        let saving = Task { await fixture.writer.save(first, from: from, to: to) }
        try #require(
            await eventually {
                fixture.writer.prompt == .changeRepeating(first: true, guests: false, seriesOnly: false)
            })
        fixture.writer.answer(.futureEvents)
        #expect(await saving.value == .saved)
        #expect(fixture.titles == ["Retro", "Retro"])
        #expect(fixture.undo.undoActionName == "Change Event")
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles == ["Standup", "Standup"])
    }

    /// One question, also for a repeating event with guests, and Cancel writes nothing.
    @Test(arguments: [false, true]) func anEventWithGuestsAsksOnceBeforeAChange(repeats: Bool) async throws {
        var events = FakeCalendar.weekly("s", starts: [FakeCalendar.date(7, 9), FakeCalendar.date(9, 9)])
        for index in events.indices { events[index].fields.hasAttendees = true }
        let fixture = CalendarWriterFixture(repeats ? events : [single(guests: true)])
        let event = try await fixture.first()
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.title = "Retro"
        let question: CalendarEditPrompt =
            repeats ? .changeRepeating(first: true, guests: true, seriesOnly: false) : .guests(deleting: false)
        let cancelled = Task { await fixture.writer.save(event, from: from, to: to) }
        try #require(await eventually { fixture.writer.prompt == question })
        fixture.writer.answer(.cancel)
        #expect(await cancelled.value == .cancelled)
        #expect(fixture.backend.writes.isEmpty)

        let saved = Task { await fixture.writer.save(event, from: from, to: to) }
        try #require(await eventually { fixture.writer.prompt == question })
        fixture.writer.answer(repeats ? .thisEvent : .confirm)
        #expect(await saved.value == .saved)
        #expect(fixture.writer.prompt == nil)
        #expect(fixture.titles.first == "Retro")
        #expect(fixture.backend.writes.count == 1)
    }

    @Test func turningEditingOffAndLosingAccessClearUndo() async throws {
        let fixture = CalendarWriterFixture([single("b", hour: 11)])
        await fixture.writer.create(fixture.draft())
        await fixture.writer.flush()
        fixture.writer.clearUndo()
        #expect(!fixture.undo.canUndo)

        let events = try await fixture.all()
        await fixture.writer.delete(events[0])
        fixture.writer.accessLost()
        #expect(!fixture.undo.canUndo)
        #expect(!fixture.writer.hasWaitingDeletes)
        fixture.gate.fire()
        await fixture.settle()
        #expect(fixture.backend.writes == ["create"])
    }

    @Test func aFailedSaveDropsTheOptimisticBlockAndSaysSo() async throws {
        let fixture = CalendarWriterFixture()
        fixture.backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        #expect(await fixture.writer.create(fixture.draft()) == .failed(.refused(code: 5)))
        #expect(fixture.service.pending.isEmpty)
        #expect(fixture.seen.toasts.map(\.title) == ["Your calendar account didn't accept the change."])
        #expect(!fixture.undo.canUndo)
    }

    @Test func theToastsUndoStillWorksAfterTheDeleteIsWritten() async throws {
        let fixture = CalendarWriterFixture([single()])
        await fixture.writer.delete(try await fixture.first())
        try await fixture.waitForDelete()
        fixture.gate.fire()
        try #require(await eventually { fixture.titles.isEmpty })
        await fixture.settle()
        let undo = try #require(fixture.seen.toasts.last?.undo)
        undo()
        await fixture.settle()
        #expect(fixture.titles == ["Event"])
        #expect(!fixture.undo.canUndo)
    }

    @Test func undoWhileAFailingDeleteIsWrittenMakesNoSecondEvent() async throws {
        let fixture = CalendarWriterFixture([single()])
        await fixture.writer.delete(try await fixture.first())
        try await fixture.waitForDelete()
        fixture.backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let flushing = Task { await fixture.writer.flush() }
        try #require(await eventually { !fixture.writer.hasWaitingDeletes })
        fixture.undo.undo()
        release.signal()
        await flushing.value
        await fixture.settle()
        #expect(fixture.titles == ["Event"])
        #expect(!fixture.undo.canRedo)
        fixture.gate.fire()
    }

    @Test func aDeleteEventKitCannotUndoLosesItsUndoAsItsWriteStarts() async throws {
        let fixture = CalendarWriterFixture([single(guests: true)])
        let event = try await fixture.first()
        let deleting = Task { await fixture.writer.delete(event) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.confirm)
        _ = await deleting.value
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let flushing = Task { await fixture.writer.flush() }
        try #require(await eventually { !fixture.writer.hasWaitingDeletes })
        #expect(!fixture.undo.canUndo)
        release.signal()
        await flushing.value
        fixture.gate.fire()
    }

    /// Undo during the write of an add takes that event back, not the one added before.
    @Test func undoWhileAnEventIsAddedTakesItBack() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft("First"))
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let adding = Task { await fixture.writer.create(fixture.draft("Second")) }
        try #require(await eventually { fixture.writer.hasUnfinishedWork })
        fixture.undo.undo()
        release.signal()
        #expect(await adding.value == .saved)
        await fixture.settle()
        #expect(fixture.titles == ["First"])
        #expect(fixture.seen.toasts.map(\.title) == ["Event added"])
        fixture.undo.redo()
        await fixture.settle()
        #expect(Set(fixture.titles) == ["First", "Second"])
    }

    /// The account refuses the change after Undo, and Redo, were pressed: neither may try it again.
    @Test(arguments: ["add", "move"], [false, true])
    func undoOfAChangeThatIsRefusedWritesNothing(change: String, redoes: Bool) async throws {
        let fixture = CalendarWriterFixture([single()])
        let event = try await fixture.first()
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.start = from.start.addingTimeInterval(3600)
        to.end = from.end.addingTimeInterval(3600)
        fixture.backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let saving = Task {
            if change == "add" {
                await fixture.writer.create(fixture.draft())
            } else {
                await fixture.writer.save(event, from: from, to: to, moved: true)
            }
        }
        try #require(await eventually { fixture.writer.hasUnfinishedWork })
        fixture.undo.undo()
        if redoes { fixture.undo.redo() }
        release.signal()
        #expect(await saving.value == .failed(.refused(code: 5)))
        await fixture.settle()
        #expect(fixture.backend.writes.isEmpty)
        #expect(fixture.titles == ["Event"])
        #expect(fixture.seen.toasts.map(\.title) == ["Your calendar account didn't accept the change."])
        #expect(!fixture.undo.canUndo && !fixture.undo.canRedo)
        #expect(fixture.service.pending.isEmpty)
    }

    /// The block of an event still being added is deleted once the calendar has the event.
    @Test func anEventDeletedWhileItIsAddedIsDeleted() async throws {
        let fixture = CalendarWriterFixture()
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let adding = Task { await fixture.writer.create(fixture.draft()) }
        try #require(await eventually { fixture.writer.hasUnfinishedWork })
        let drawn = try #require(fixture.service.applyingPending(to: [:], in: fixture.week).values.first)
        let deleting = Task { await fixture.writer.delete(drawn) }
        for _ in 0..<20 { await Task.yield() }
        release.signal()
        #expect(await adding.value == .saved)
        #expect(await deleting.value == .saved)
        #expect(fixture.service.applyingPending(to: [:], in: fixture.week).isEmpty)
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
        #expect(fixture.seen.toasts.map(\.title) == ["Event added", "Event deleted"])
        fixture.gate.fire()
    }

    /// "Daily, after 4 times" from 8 December, added through the writer.
    private func addDaily(_ fixture: CalendarWriterFixture) async throws -> [CalendarOccurrence] {
        var draft = fixture.draft("Standup")
        draft.recurrence = CalendarRepeatChoice.daily.recurrence(end: .afterCount(4))
        await fixture.writer.create(draft)
        let days = try await fixture.all()
        try #require(days.count == 4)
        return days
    }

    /// Halo itself ended the series sooner, which is no change made in another app.
    @Test func anAddedSeriesCanBeUndoneAfterItsLaterEventsWereDeleted() async throws {
        let fixture = CalendarWriterFixture()
        let days = try await addDaily(fixture)
        let deleting = Task { await fixture.writer.delete(days[2]) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.futureEvents)
        _ = await deleting.value
        await fixture.settle()
        #expect(fixture.titles.count == 2)
        #expect(fixture.undo.undoActionName == "Add Event")
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.titles.isEmpty)
        #expect(fixture.seen.toasts.map(\.title) == ["Event added", "Event deleted"])
        fixture.gate.fire()
    }

    @Test func aDeleteThatWaitsWhileItsSeriesIsSplitIsWritten() async throws {
        let fixture = CalendarWriterFixture()
        let days = try await addDaily(fixture)
        let deleting = Task { await fixture.writer.delete(days[0]) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.thisEvent)
        _ = await deleting.value
        let from = CalendarEventDraft(occurrence: days[2])
        var to = from
        to.title = "Retro"
        let saving = Task { await fixture.writer.save(days[2], from: from, to: to) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.futureEvents)
        #expect(await saving.value == .saved)
        await fixture.settle()
        #expect(fixture.titles == ["Standup", "Retro", "Retro"])
        #expect(fixture.seen.toasts.map(\.title) == ["Event added", "Event deleted", "Event changed"])
        fixture.gate.fire()
    }

    /// The later part of a series that was split is a new item: a second change finds it under its new key.
    @Test func theLaterPartOfASplitSeriesCanBeChangedAgain() async throws {
        let fixture = CalendarWriterFixture()
        let days = try await addDaily(fixture)
        var event = days[1]
        for title in ["Retro", "Review"] {
            let from = CalendarEventDraft(occurrence: event)
            var to = from
            to.title = title
            let saving = Task { await fixture.writer.save(event, from: from, to: to) }
            try #require(await eventually { fixture.writer.prompt != nil })
            fixture.writer.answer(.futureEvents)
            #expect(await saving.value == .saved)
            event = try #require(fixture.service.pending.entries[event.key]?.value)
        }
        #expect(event.key.itemID != days[1].key.itemID)
        #expect(fixture.titles == ["Standup", "Review", "Review", "Review"])
    }

    @Test func editUndoTakesTheToastWithItSoItsUndoCannotRunAgain() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft())
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.seen.retired == 1)
        fixture.undo.redo()
        await fixture.settle()
        #expect(fixture.seen.retired == 1)
        #expect(fixture.titles == ["Lunch"])
    }

    @Test func aWrittenDeleteLeavesTheToastOfALaterChangeUp() async throws {
        let fixture = CalendarWriterFixture([single(guests: true)])
        let event = try await fixture.first()
        let deleting = Task { await fixture.writer.delete(event) }
        try #require(await eventually { fixture.writer.prompt != nil })
        fixture.writer.answer(.confirm)
        _ = await deleting.value
        await fixture.writer.create(fixture.draft())
        await fixture.settle()
        #expect(fixture.titles == ["Lunch"])
        #expect(fixture.seen.toasts.last?.title == "Event added")
        #expect(fixture.seen.retired == 0)
    }

    @Test func theToastThatSaysAccessIsLostStays() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft("First"))
        fixture.backend.counters.withLock { $0.failNextWrite = .accessLost }
        #expect(await fixture.writer.create(fixture.draft()) == .failed(.accessLost))
        #expect(fixture.seen.events.last == "Halo can't change your calendar anymore.")
        #expect(!fixture.undo.canUndo)
    }

    @Test func anUndoneAddLeavesTheGridAtOnce() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft())
        #expect(fixture.service.applyingPending(to: [:], in: fixture.week).count == 1)
        fixture.undo.undo()
        await fixture.settle()
        #expect(fixture.service.applyingPending(to: [:], in: fixture.week).isEmpty)
    }

    @Test func noToastCarriesEventText() async throws {
        let fixture = CalendarWriterFixture()
        await fixture.writer.create(fixture.draft("Secret lunch with Jon"))
        fixture.backend.counters.withLock { $0.failNextWrite = .readOnly }
        await fixture.writer.create(fixture.draft("Secret lunch with Jon"))
        await fixture.settle()
        let words = fixture.seen.toasts.flatMap { [$0.title, $0.detail ?? ""] }.joined(separator: " ")
        #expect(!words.contains("Secret"))
        #expect(!words.contains("Jon"))
    }
}
