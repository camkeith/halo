import Foundation
import HaloCore
import Testing

@testable import Halo

/// Undo, Delete and the editor while a change is drawn and not written yet (add-calendar-editing L17, L20): Command-Z
/// takes back the last thing that was done, never the one before it.
@MainActor @Suite(.serialized) struct CalendarUndoOrderTests {
    @MainActor private final class Rig {
        let harness: CalendarSectionHarness
        let undo = UndoManager()
        var toasts: [String] = []
        /// The toast on screen offers Undo.
        var offersUndo = false
        var section: CalendarSection { harness.section }
        var writer: CalendarWriter { harness.section.writer }
        var backend: FakeCalendarBackend { harness.model.backend }

        init(_ events: [FakeCalendarDatabase.Event], ids: Set<String>) async throws {
            harness = CalendarSectionHarness(events: events, configure: { $0.editing = true })
            section.isEditingAvailable = { true }
            section.nudgeDelay = .seconds(3600)
            section.deleteDelay = { .seconds(3600) }
            section.undoManager = { [undo] in undo }
            section.postCalendarToast = { [weak self] in
                self?.toasts.append($0.title)
                self?.offersUndo = $0.undo != nil
            }
            section.retireCalendarToast = { [weak self] in self?.offersUndo = false }
            section.setVisible(true)
            section.setWindowVisible(true)
            try #require(await harness.model.drawn(ids))
        }

        func start(_ id: String) -> Date? {
            harness.model.database.state.withLock { $0.events.first { $0.fields.itemID == id }?.fields.start }
        }

        var titles: [String] {
            harness.model.database.state.withLock { $0.events.map(\.fields.title).sorted() }
        }

        func press(_ id: String, minutes: Int = 15) {
            section.model.selection = .event(CalendarModelHarness.key(id))
            section.nudgeSelection(minutes: minutes, fromKeyboard: false)
        }

        /// Holds the calendar until the returned semaphore is signalled.
        func hold() -> DispatchSemaphore {
            let release = DispatchSemaphore(value: 0)
            section.model.service.store.queue.async { release.wait() }
            return release
        }
    }

    private func a() -> FakeCalendarDatabase.Event { CalendarModelHarness.event("a", title: "A", day: 9, hour: 10) }
    private func b() -> FakeCalendarDatabase.Event { CalendarModelHarness.event("b", title: "B", day: 9, hour: 14) }

    private func series() -> [FakeCalendarDatabase.Event] {
        FakeCalendar.weekly("s", starts: [FakeCalendar.date(8, 9), FakeCalendar.date(9, 9)])
    }

    // MARK: Presses not saved yet

    @Test func undoAfterASavedPressAndAnotherTakesOnlyTheLastBack() async throws {
        let rig = try await Rig([a()], ids: ["a"])
        rig.press("a")
        await rig.section.saveNudge()
        #expect(rig.offersUndo)
        rig.press("a")
        // The toast's Undo would take the first move back and leave the second waiting.
        #expect(!rig.offersUndo)
        #expect(rig.undo.undoActionName == "Move Event")
        rig.undo.undo()
        #expect(!rig.section.hasNudge && !rig.undo.canRedo)
        await rig.section.saveNudge()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10, 15))
        #expect(rig.toasts == ["Event moved"])
        rig.undo.undo()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
    }

    @Test func undoAfterAPressOnANewEventKeepsTheEvent() async throws {
        let rig = try await Rig([a()], ids: ["a"])
        let draft = CalendarEventDraft(
            title: "Lunch", calendarID: "work", start: FakeCalendar.date(10, 12), end: FakeCalendar.date(10, 13),
            timeZone: .current)
        #expect(await rig.writer.create(draft) == .saved)
        try #require(await eventually { rig.section.model.occurrences.values.contains { $0.title == "Lunch" } })
        rig.section.model.selection = .event(
            try #require(rig.section.model.occurrences.values.first { $0.title == "Lunch" }?.key))
        rig.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(rig.section.hasNudge)
        rig.undo.undo()
        await rig.section.saveNudge()
        await rig.writer.flush()
        #expect(rig.titles == ["A", "Lunch"])
        #expect(rig.toasts == ["Event added"])
        #expect(rig.undo.undoActionName == "Add Event")
    }

    @Test func undoAfterAPressLeavesTheEventMovedBeforeAlone() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        rig.press("b")
        await rig.section.saveNudge()
        rig.press("a")
        rig.undo.undo()
        await rig.section.saveNudge()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
        #expect(rig.start("b") == FakeCalendar.date(9, 14, 15))
    }

    /// A press on a second event saves the first one, whose step stays below the second's.
    @Test func undoAfterPressesOnTwoEventsTakesTheSecondBackFirst() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        rig.press("a")
        rig.press("b")
        try #require(await eventually { rig.toasts == ["Event moved"] })
        rig.undo.undo()
        #expect(!rig.section.hasNudge)
        await rig.section.saveNudge()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10, 15))
        #expect(rig.start("b") == FakeCalendar.date(9, 14))
        rig.undo.undo()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
    }

    /// The second press waits for the slow save of the first: Undo still takes the second back.
    @Test func undoOfPressesThatWaitForAnEarlierSaveWritesNothing() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        let release = rig.hold()
        rig.press("a")
        rig.press("b")
        let saving = Task { await rig.section.saveNudge() }
        try #require(await eventually { !rig.section.hasNudge && rig.writer.hasUnfinishedWork })
        rig.undo.undo()
        release.signal()
        #expect(await saving.value == false)
        await rig.writer.flush()
        #expect(rig.backend.writes == ["apply this time"])
        #expect(rig.start("b") == FakeCalendar.date(9, 14))
        let key = CalendarModelHarness.key("b")
        #expect(await eventually { rig.section.model.occurrences[key]?.start == FakeCalendar.date(9, 14) })
        #expect(rig.undo.undoActionName == "Move Event")
        rig.undo.undo()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
    }

    @Test func aPressLeavesNothingToRedo() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        rig.press("a")
        await rig.section.saveNudge()
        rig.undo.undo()
        await rig.writer.flush()
        try #require(rig.undo.canRedo)
        rig.press("b")
        #expect(!rig.undo.canRedo)
    }

    /// Presses that end without a change take their step with them.
    @Test(arguments: ["escape", "cancelOut", "delete", "question"])
    func pressesThatChangeNothingLeaveNoStep(how: String) async throws {
        var event = a()
        event.fields.hasAttendees = how == "question"
        let rig = try await Rig([event], ids: ["a"])
        rig.press("a")
        #expect(rig.undo.canUndo)
        switch how {
        case "escape": #expect(rig.section.cancelNudge())
        case "cancelOut":
            rig.press("a", minutes: -15)
            await rig.section.saveNudge()
        case "delete":
            rig.section.deleteEvent(CalendarModelHarness.key("a"))
            try #require(await eventually { rig.writer.hasWaitingDeletes })
            #expect(rig.undo.undoActionName == "Delete Event")
            rig.undo.undo()
        default:
            let saving = Task { await rig.section.saveNudge() }
            try #require(await eventually { rig.writer.prompt != nil })
            rig.writer.answer(.cancel)
            #expect(await saving.value == false)
        }
        #expect(!rig.undo.canUndo)
        #expect(!rig.section.hasNudge)
        #expect(rig.backend.writes.isEmpty)
        #expect(rig.section.model.service.pending.isEmpty)
    }

    /// Up and Down do nothing on an all-day event, so they leave Undo and Redo alone (L14).
    @Test func aPressThatMovesNothingLeavesUndoAlone() async throws {
        var event = a()
        event.fields.isAllDay = true
        event.fields.start = FakeCalendar.date(9)
        event.fields.end = FakeCalendar.date(10)
        let rig = try await Rig([event], ids: ["a"])
        rig.press("a")
        #expect(!rig.undo.canUndo)
        await rig.section.saveNudge()
        #expect(rig.backend.writes.isEmpty)
    }

    // MARK: Changes being written

    @Test func undoWhileAMoveIsWrittenTakesTheMoveBack() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        rig.press("b")
        await rig.section.saveNudge()
        rig.press("a")
        let release = rig.hold()
        let saving = Task { await rig.section.saveNudge() }
        try #require(await eventually { rig.writer.hasUnfinishedWork })
        rig.undo.undo()
        release.signal()
        _ = await saving.value
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
        #expect(rig.start("b") == FakeCalendar.date(9, 14, 15))
        // Nothing says "Event moved" with an Undo that was already used.
        #expect(rig.toasts == ["Event moved"])
        rig.undo.redo()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10, 15))
        #expect(rig.toasts == ["Event moved"])
    }

    // MARK: Delete while a change is under way

    /// Two moves, the first save slow: the second event is deleted after its move and stays hidden.
    @Test func anEventDeletedWhileItsMoveWaitsForAnotherStaysHidden() async throws {
        let rig = try await Rig([a(), b()], ids: ["a", "b"])
        let key = CalendarModelHarness.key("b")
        let release = rig.hold()
        rig.press("a")
        rig.press("b")
        let saving = Task { await rig.section.saveNudge() }
        try #require(await eventually { !rig.section.hasNudge })
        rig.section.deleteEvent(key)
        for _ in 0..<20 { await Task.yield() }
        release.signal()
        _ = await saving.value
        try #require(await eventually { rig.writer.hasWaitingDeletes })
        #expect(rig.toasts == ["Event moved", "Event moved", "Event deleted"])
        #expect(await eventually { rig.section.model.occurrences[key] == nil })
        #expect(rig.undo.undoActionName == "Delete Event")
        await rig.writer.flush()
        #expect(rig.titles == ["A"])
    }

    @Test func deleteTwiceWhileAMoveIsWrittenDeletesOnce() async throws {
        let rig = try await Rig([a()], ids: ["a"])
        let key = CalendarModelHarness.key("a")
        rig.press("a")
        let release = rig.hold()
        let saving = Task { await rig.section.saveNudge() }
        try #require(await eventually { rig.writer.hasUnfinishedWork })
        rig.section.deleteEvent(key)
        rig.section.deleteEvent(key)
        for _ in 0..<20 { await Task.yield() }
        release.signal()
        _ = await saving.value
        try #require(await eventually { rig.writer.hasWaitingDeletes })
        for _ in 0..<20 { await Task.yield() }
        await rig.writer.flush()
        #expect(rig.toasts == ["Event moved", "Event deleted"])
        #expect(rig.titles.isEmpty)
        rig.undo.undo()
        await rig.writer.flush()
        #expect(rig.titles == ["A"])
    }

    /// Undo twice, then Redo twice before the first is written.
    @Test func redoOfAMoveAndADeleteKeepsTheEventHidden() async throws {
        let rig = try await Rig([a()], ids: ["a"])
        let key = CalendarModelHarness.key("a")
        rig.press("a")
        await rig.section.saveNudge()
        let moved = try #require(rig.section.model.occurrences[key])
        rig.section.deleteEvent(key)
        try #require(await eventually { rig.writer.hasWaitingDeletes })
        rig.undo.undo()
        rig.undo.undo()
        await rig.writer.flush()
        #expect(rig.start("a") == FakeCalendar.date(9, 10))
        rig.undo.redo()
        rig.undo.redo()
        // The move is written; the delete waits.
        #expect(await rig.writer.written(moved)?.start == FakeCalendar.date(9, 10, 15))
        #expect(rig.writer.hasWaitingDeletes)
        #expect(rig.section.model.service.applyingPending(to: [:], in: CalendarModelHarness.week).isEmpty)
        #expect(await eventually { rig.section.model.occurrences[key] == nil })
        await rig.writer.flush()
        #expect(rig.titles.isEmpty)
    }

    // MARK: The editor

    /// The question about the move comes first; it never covers the editor of another event.
    @Test(arguments: ["new", "edit", "duplicate"], [true, false])
    func openingTheEditorSavesWaitingPressesFirst(way: String, confirms: Bool) async throws {
        let rig = try await Rig(series() + [b()], ids: ["s", "b"])
        let key = try #require(
            rig.section.model.occurrences.values.first { $0.start == FakeCalendar.date(9, 9) }?.key)
        rig.section.model.selection = .event(key)
        rig.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        switch way {
        case "new": rig.section.newEvent(at: FakeCalendar.date(10, 14))
        case "edit": rig.section.editEvent(CalendarModelHarness.key("b"))
        default: rig.section.duplicateEvent(CalendarModelHarness.key("b"))
        }
        try #require(await eventually { rig.writer.prompt != nil })
        #expect(rig.section.editor == nil)
        // A press now would ask over the editor that is about to open.
        rig.press("b")
        #expect(!rig.section.hasNudge)
        rig.writer.answer(confirms ? .thisEvent : .cancel)
        try #require(await eventually { rig.section.editor != nil })
        await rig.section.saveNudge()
        #expect(rig.writer.prompt == nil)
        #expect(rig.section.editor != nil)
        #expect(rig.backend.writes == (confirms ? ["apply this time"] : []))
        rig.section.closeEditor()
    }
}
