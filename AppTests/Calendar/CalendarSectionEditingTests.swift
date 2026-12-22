import Foundation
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

    private func makeFixture(available: Bool = true, guests: Bool = false) async throws -> Fixture {
        var event = CalendarModelHarness.event("a", title: "Standup", day: 9, hour: 10)
        event.fields.hasAttendees = guests
        let harness = CalendarSectionHarness(
            events: [event],
            configure: { $0.editing = true })
        harness.section.isEditingAvailable = { available }
        harness.section.nudgeDelay = .seconds(3600)
        harness.section.setVisible(true)
        harness.section.setWindowVisible(true)
        try #require(await harness.model.drawn(["a"]))
        return Fixture(harness: harness)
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
        fixture.section.deleteDelay = { .seconds(3600) }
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
