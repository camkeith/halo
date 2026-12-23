import AppKit
import HaloCore
import Testing

@testable import Halo

/// The ways into the editor and what it does with the grid (add-calendar-editing 1.11, 1.12, 5.4).
@MainActor @Suite(.serialized) struct CalendarSectionEditingTests {
    private struct Fixture {
        let harness: CalendarSectionHarness
        var section: CalendarSection { harness.section }
        var backend: FakeCalendarBackend { harness.model.backend }
    }

    private func makeFixture(
        available: Bool = true, guests: Bool = false, others: [FakeCalendarDatabase.Event] = [],
        displayZoneID: String? = nil
    ) async throws -> Fixture {
        var event = CalendarModelHarness.event("a", title: "Standup", day: 9, hour: 10)
        event.fields.hasAttendees = guests
        let harness = CalendarSectionHarness(
            events: [event] + others,
            configure: {
                $0.editing = true
                $0.timeZoneSupport = displayZoneID != nil
                $0.displayZoneID = displayZoneID
            })
        harness.section.isEditingAvailable = { available }
        harness.section.nudgeDelay = .seconds(3600)
        harness.section.deleteDelay = { .seconds(3600) }
        harness.section.setVisible(true)
        harness.section.setWindowVisible(true)
        try #require(await harness.model.drawn(Set(["a"] + others.map(\.fields.itemID))))
        return Fixture(harness: harness)
    }

    /// When the calendar itself says `id` starts.
    private func start(_ id: String, in fixture: Fixture) -> Date? {
        fixture.harness.model.database.state.withLock { $0.events.first { $0.fields.itemID == id }?.fields.start }
    }

    private func draftBlock(_ section: CalendarSection) -> CalendarOccurrence? {
        section.model.occurrences[CalendarPendingOverlay.draftKey]
    }

    @Test func nothingOpensInABuildThatCannotChangeCalendars() async throws {
        let fixture = try await makeFixture(available: false)
        fixture.section.newEvent()
        #expect(!fixture.section.canAddEvents)
        #expect(fixture.section.editor == nil)
        #expect(!fixture.section.showsSheet)
    }

    @Test func aNewEventFollowsTheSlotIsDrawnAndIsSavedOnce() async throws {
        let fixture = try await makeFixture()
        fixture.section.newEvent(at: FakeCalendar.date(10, 14))
        try #require(await eventually { fixture.section.editor != nil })
        let editor = try #require(fixture.section.editor)
        #expect(editor.draft.start == FakeCalendar.date(10, 14))
        #expect(editor.draft.end == FakeCalendar.date(10, 15))
        editor.draft.title = "Lunch"
        try #require(await eventually { draftBlock(fixture.section)?.title == "Lunch" })

        fixture.section.saveEditor()
        try #require(await eventually { fixture.section.editor == nil })
        #expect(fixture.backend.writes == ["create"])
        #expect(draftBlock(fixture.section) == nil)
    }

    /// The grid can show another zone than the Mac's. An all-day event has no zone, so the day picked as its last is
    /// stored as that day in the Mac's zone, and the editor shows the same day again.
    @Test(arguments: ["Pacific/Kiritimati", "Pacific/Pago_Pago"])
    func anAllDayRepeatEndsOnThePickedDayInAnotherDisplayZone(zone: String) async throws {
        let fixture = try await makeFixture(displayZoneID: zone)
        let shown = fixture.section.calendar
        #expect(shown.timeZone.identifier == zone)
        func day(_ day: Int) throws -> Date {
            try #require(shown.date(from: DateComponents(year: 2026, month: 12, day: day)))
        }
        fixture.section.newEvent(at: try day(10), allDay: true)
        try #require(await eventually { fixture.section.editor != nil })
        let editor = try #require(fixture.section.editor)
        editor.setRepeat(.daily)
        editor.setRepeatEnd(.onDate(try day(12)))
        fixture.section.saveEditor()
        try #require(await eventually { fixture.section.editor == nil })
        let saved = try #require(
            fixture.harness.model.database.state.withLock { $0.events.first { $0.fields.isAllDay }?.fields })
        #expect(saved.start == FakeCalendar.date(10))
        #expect(
            CalendarRepeatEnd(of: saved.recurrence) == .onDate(FakeCalendar.date(12, 23, 59).addingTimeInterval(59)))

        func key() -> OccurrenceKey? { fixture.section.model.occurrences.keys.first { $0.itemID == saved.itemID } }
        try #require(await eventually { key() != nil })
        fixture.section.editEvent(try #require(key()))
        try #require(await eventually { fixture.section.editor?.isLoadingDetail == false })
        let reopened = try #require(fixture.section.editor)
        #expect(reopened.draft.recurrence == editor.draft.recurrence)
        #expect(!reopened.isDirty)
        fixture.section.closeEditor()
    }

    @Test func cancelWritesNothingAndTakesTheBlockAway() async throws {
        let fixture = try await makeFixture()
        fixture.section.newEvent()
        try #require(await eventually { fixture.section.editor != nil })
        try #require(await eventually { draftBlock(fixture.section) != nil })
        fixture.section.closeEditor()
        #expect(fixture.backend.writes.isEmpty)
        try #require(await eventually { draftBlock(fixture.section) == nil })
    }

    @Test func nudgesThatCancelOutWriteNothing() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        let start = try #require(fixture.section.model.occurrences[key]?.start)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(
            await eventually { fixture.section.model.occurrences[key]?.start == start.addingTimeInterval(900) })
        fixture.section.nudgeSelection(minutes: -15, fromKeyboard: false)
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.isEmpty)
        try #require(await eventually { fixture.section.model.occurrences[key]?.start == start })
    }

    @Test func fourPressesMakeOneWrite() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.model.selection = .event(key)
        for _ in 0..<4 { fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false) }
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.count == 1)
    }

    @Test func deletingAnEventTakesAWaitingPressOnItAway() async throws {
        let fixture = try await makeFixture()
        var toasts: [String] = []
        fixture.section.postCalendarToast = { toasts.append($0.title) }
        let key = CalendarModelHarness.key("a")
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(
            await eventually { fixture.section.model.occurrences[key]?.start == FakeCalendar.date(9, 10, 15) })
        fixture.section.deleteEvent(key)
        try #require(
            await eventually {
                fixture.section.writer.hasWaitingDeletes && fixture.section.model.occurrences[key] == nil
            })
        #expect(!fixture.section.hasNudge)
        // What the 600 ms timer runs.
        await fixture.section.saveNudge()
        #expect(fixture.section.model.service.applyingPending(to: [:], in: CalendarModelHarness.week).isEmpty)
        #expect(toasts == ["Event deleted"])
        #expect(fixture.backend.writes.isEmpty)
        await fixture.section.writer.flush()
        // The event is deleted where the calendar has it, not where the presses drew it.
        #expect(fixture.backend.writes == ["remove this"])
        #expect(toasts == ["Event deleted"])
    }

    @Test func anEventDeletedWhileItsMoveIsWrittenStaysDeleted() async throws {
        let fixture = try await makeFixture()
        var toasts: [String] = []
        fixture.section.postCalendarToast = { toasts.append($0.title) }
        let key = CalendarModelHarness.key("a")
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        let release = DispatchSemaphore(value: 0)
        fixture.section.model.service.store.queue.async { release.wait() }
        let saving = Task { await fixture.section.saveNudge() }
        try #require(await eventually { fixture.section.writer.hasUnfinishedWork })
        fixture.section.deleteEvent(key)
        for _ in 0..<20 { await Task.yield() }
        release.signal()
        _ = await saving.value
        try #require(await eventually { fixture.section.writer.hasWaitingDeletes })
        #expect(toasts == ["Event moved", "Event deleted"])
        #expect(fixture.section.model.service.applyingPending(to: [:], in: CalendarModelHarness.week).isEmpty)
        await fixture.section.writer.flush()
        #expect(fixture.backend.writes == ["apply this time", "remove this"])
    }

    @Test func aPressMovesTheSelectedEventAndSavesTheOneBefore() async throws {
        let fixture = try await makeFixture(
            others: [CalendarModelHarness.event("b", title: "Review", day: 9, hour: 14)])
        fixture.section.model.selection = .event(CalendarModelHarness.key("a"))
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        fixture.section.model.selection = .event(CalendarModelHarness.key("b"))
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        await fixture.section.saveNudge()
        await fixture.section.writer.flush()
        #expect(start("a", in: fixture) == FakeCalendar.date(9, 10, 15))
        #expect(start("b", in: fixture) == FakeCalendar.date(9, 14, 15))
        #expect(fixture.backend.writes == ["apply this time", "apply this time"])
    }

    /// VoiceOver moves the block it is on, also while the details of another event are open.
    @Test func voiceOverMovesTheEventItIsOnWithOtherDetailsOpen() async throws {
        let fixture = try await makeFixture(
            others: [CalendarModelHarness.event("b", title: "Review", day: 9, hour: 14)])
        fixture.section.model.selection = .event(CalendarModelHarness.key("a"))
        fixture.section.model.openPopover = .event(CalendarModelHarness.key("a"))
        fixture.section.popovers.moveEvent(CalendarModelHarness.key("b"), 15, 0)
        await fixture.section.saveNudge()
        #expect(start("a", in: fixture) == FakeCalendar.date(9, 10))
        #expect(start("b", in: fixture) == FakeCalendar.date(9, 14, 15))
        #expect(fixture.section.model.openPopover == nil)
    }

    /// Each of the two moves asks its own question; the second waits for the answer to the first.
    @Test func twoMovesThatAskAreAskedOneAfterTheOther() async throws {
        var other = CalendarModelHarness.event("b", title: "Review", day: 9, hour: 14)
        other.fields.hasAttendees = true
        let fixture = try await makeFixture(guests: true, others: [other])
        fixture.section.model.selection = .event(CalendarModelHarness.key("a"))
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        fixture.section.model.selection = .event(CalendarModelHarness.key("b"))
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        let second = Task { await fixture.section.saveNudge() }
        try #require(await eventually { fixture.section.writer.prompt == .guests(deleting: false) })
        fixture.section.writer.answer(.confirm)
        try #require(await eventually { start("a", in: fixture) == FakeCalendar.date(9, 10, 15) })
        try #require(await eventually { fixture.section.writer.prompt == .guests(deleting: false) })
        #expect(start("b", in: fixture) == FakeCalendar.date(9, 14))
        fixture.section.writer.answer(.confirm)
        _ = await second.value
        #expect(start("b", in: fixture) == FakeCalendar.date(9, 14, 15))
    }

    @Test func aPressWithNothingSelectedMovesNothingMore() async throws {
        let fixture = try await makeFixture()
        fixture.section.model.selection = .event(CalendarModelHarness.key("a"))
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        fixture.section.model.selection = nil
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        await fixture.section.saveNudge()
        #expect(start("a", in: fixture) == FakeCalendar.date(9, 10, 15))
    }

    /// The editor compares with what the calendar holds, so a waiting move is saved before it opens. Cancel puts the
    /// move back and opens nothing.
    @Test(arguments: [true, false]) func editingAnEventSavesAWaitingPressFirst(confirms: Bool) async throws {
        let fixture = try await makeFixture(guests: true)
        let key = CalendarModelHarness.key("a")
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(
            await eventually { fixture.section.model.occurrences[key]?.start == FakeCalendar.date(9, 10, 15) })
        fixture.section.editEvent(key)
        try #require(await eventually { fixture.section.writer.prompt == .guests(deleting: false) })
        #expect(fixture.section.editor == nil)
        guard confirms else {
            fixture.section.writer.answer(.cancel)
            try #require(
                await eventually { fixture.section.model.occurrences[key]?.start == FakeCalendar.date(9, 10) })
            #expect(fixture.section.editor == nil)
            #expect(fixture.backend.writes.isEmpty)
            // Edit works again.
            fixture.section.editEvent(key)
            try #require(await eventually { fixture.section.editor?.draft.start == FakeCalendar.date(9, 10) })
            fixture.section.closeEditor()
            return
        }
        fixture.section.writer.answer(.confirm)
        try #require(await eventually { fixture.section.editor?.isLoadingDetail == false })
        #expect(fixture.section.editor?.draft.start == FakeCalendar.date(9, 10, 15))
        #expect(start("a", in: fixture) == FakeCalendar.date(9, 10, 15))
        #expect(!fixture.section.hasNudge)
        fixture.section.closeEditor()
    }

    /// The toast that says why is on the window behind the sheet.
    @Test func aRefusedSaveSaysWhyInTheEditor() async throws {
        let fixture = try await makeFixture()
        fixture.section.newEvent(at: FakeCalendar.date(10, 14))
        try #require(await eventually { fixture.section.editor != nil })
        let editor = try #require(fixture.section.editor)
        editor.draft.title = "Lunch"
        fixture.backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        fixture.section.saveEditor()
        try #require(await eventually { editor.refusal != nil })
        #expect(editor.refusal == "Your calendar account didn't accept the change.")
        #expect(fixture.section.editor === editor)
        #expect(editor.canSave)
        editor.draft.title = "Lunch with Jon"
        #expect(editor.refusal == nil)
        fixture.section.saveEditor()
        try #require(await eventually { fixture.section.editor == nil })
        #expect(fixture.backend.writes == ["create"])
    }

    @Test func deletingTheOpenEventClosesItsDetails() async throws {
        let fixture = try await makeFixture()
        let section = fixture.section
        let key = CalendarModelHarness.key("a")
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 480, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        window.contentView?.addSubview(anchor)
        window.orderFront(nil)
        section.model.selection = .event(key)
        section.popovers.openWeekEvent(
            try #require(section.model.occurrences[key]), in: section.model, calendar: section.calendar, at: anchor)
        try #require(await eventually { section.model.openPopover == .event(key) })
        section.deleteEvent(key)
        try #require(await eventually { section.writer.hasWaitingDeletes })
        #expect(await eventually { section.model.openPopover == nil })
        section.popovers.dismissGridPopovers()
        await section.writer.flush()
    }

    @Test func closingTheWindowSavesAWaitingMoveAndTakesItsUndoAway() async throws {
        let fixture = try await makeFixture()
        let undo = UndoManager()
        undo.groupsByEvent = false
        fixture.section.undoManager = { undo }
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        #expect(fixture.section.hasNudge)
        fixture.section.finishChanges()
        try #require(await eventually { fixture.backend.writes.count == 1 })
        try #require(await eventually { !undo.canUndo && !fixture.section.writer.hasUnfinishedWork })
        #expect(!fixture.section.hasNudge)
    }

    @Test func closingTheWindowPutsAMoveThatWouldAskBack() async throws {
        let fixture = try await makeFixture(guests: true)
        let key = try #require(fixture.section.model.occurrences.keys.first)
        let start = try #require(fixture.section.model.occurrences[key]?.start)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(
            await eventually { fixture.section.model.occurrences[key]?.start == start.addingTimeInterval(900) })
        fixture.section.finishChanges()
        try #require(await eventually { fixture.section.model.occurrences[key]?.start == start })
        #expect(fixture.section.writer.prompt == nil)
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func closingTheWindowAnswersAnOpenQuestionWithCancel() async throws {
        let fixture = try await makeFixture(guests: true)
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.deleteEvent(key)
        try #require(await eventually { fixture.section.writer.prompt == .guests(deleting: true) })
        fixture.section.finishChanges()
        #expect(fixture.section.writer.prompt == nil)
        try #require(await eventually { !fixture.section.writer.hasUnfinishedWork })
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func turningEditingOffWritesTheWaitingDelete() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.deleteEvent(key)
        try #require(await eventually { fixture.section.writer.hasWaitingDeletes })
        #expect(fixture.backend.writes.isEmpty)
        fixture.section.update { $0.editing = false }
        try #require(await eventually { fixture.backend.writes == ["remove this"] })
    }

    @Test func losingAccessWhileAnEventOpensClosesTheEditorAndSaysWhy() async throws {
        let fixture = try await makeFixture()
        var toasts: [String] = []
        fixture.section.postCalendarToast = { toasts.append($0.title) }
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.harness.model.database.setAuthorization(.denied)
        fixture.section.editEvent(key)
        try #require(await eventually { !toasts.isEmpty })
        #expect(toasts == ["Halo can't change your calendar anymore."])
        #expect(fixture.section.editor == nil)
    }

    @Test func anEventDeletedElsewhereIsNotMadeAgainAndLeavesOnlyClose() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.editEvent(key)
        try #require(await eventually { fixture.section.editor?.isLoadingDetail == false })
        let editor = try #require(fixture.section.editor)
        editor.draft.title = "Mine"
        fixture.harness.model.database.remove(itemID: "a")
        fixture.section.saveEditor()
        try #require(await eventually { editor.isGone })
        #expect(fixture.section.editor === editor)
        #expect(!editor.canSave)
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func aDuplicateIsAnUnsavedEventWithoutTheRepeat() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.harness.model.database.update(itemID: "a") {
            $0.notes = "Bring the file"
            $0.fields.hasNotes = true
        }
        fixture.section.duplicateEvent(key)
        try #require(await eventually { fixture.section.editor != nil })
        let draft = try #require(fixture.section.editor).draft
        #expect(fixture.section.editor?.isNew == true)
        #expect(draft.title == "Standup")
        #expect(draft.notes == "Bring the file")
        #expect(draft.recurrence == nil)
        #expect(fixture.backend.writes.isEmpty)
        fixture.section.closeEditor()
    }

    @Test func theKeyboardNudgeDoesNothingWhileVoiceOverRuns() async throws {
        let fixture = try await makeFixture()
        fixture.section.isVoiceOverRunning = { true }
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15)
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func aChangeMadeElsewhereKeepsTheEditorAndKeepMineSaves() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.editEvent(key)
        try #require(await eventually { fixture.section.editor?.isLoadingDetail == false })
        let editor = try #require(fixture.section.editor)
        editor.draft.title = "Mine"
        fixture.harness.model.database.update(itemID: "a") { $0.fields.title = "Theirs" }

        fixture.section.saveEditor()
        try #require(await eventually { editor.conflict != nil })
        #expect(fixture.backend.writes.isEmpty)
        #expect(fixture.section.editor === editor)

        fixture.section.resolveConflict(keepingMine: true)
        try #require(await eventually { fixture.section.editor == nil })
        #expect(fixture.backend.writes.count == 1)
    }
}
